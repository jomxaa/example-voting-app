#!/usr/bin/env bash
# Repeatable permission check for the demo-a-reader Vault policy.
#
# What it does, end to end, on a FRESH disposable dev server:
#   0. Starts `vault server -dev` on 127.0.0.1:8200 (refuses to run if one is
#      already listening, because the absent-path phase needs a fresh server).
#   1. Root (setup only): checks secret/ is KV v2, installs demo-a-reader,
#      creates the restricted token and checks it carries only demo-a-reader.
#   2. Restricted token: creating demo-a and demo-b must be denied while both
#      paths are absent.
#   3. Root (setup only): seeds both secrets with dummy values and creates the
#      disposable ACL policy assessment-existing.
#   4. Restricted token: read demo-a must succeed; read demo-b, and writing a
#      new value to either path, must be denied.
#   5. Restricted token: listing ACL policies, reading assessment-existing,
#      creating assessment-new, updating and deleting assessment-existing must
#      all be denied.
#   6. Root (verification only): confirms nothing was changed by the denied
#      requests.
#
# A required denial counts only if it is an authorization failure: HTTP 403
# with "permission denied" (API) or CLI output with "Code: 403" and
# "permission denied". Any other status (200/204 success, 400, 404,
# connection error...) is reported as a FAIL. The script exits non-zero if any
# check fails.
#
# Output never contains tokens; secret values are shown only as key names.
# Usage: ./check-permissions.sh            (needs: vault, curl, jq)
#        ./check-permissions.sh inherited-broad.hcl   (negative control, expected to FAIL)
#        ./check-permissions.sh | tee evidence/check-output.txt

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# Optional argument: a different policy file to install as demo-a-reader, used
# only as a negative control (e.g. inherited-broad.hcl must make checks FAIL).
POLICY_FILE="${1:-$SCRIPT_DIR/demo-a-reader.hcl}"
export VAULT_ADDR="http://127.0.0.1:8200"
unset VAULT_TOKEN  # never inherit a cached/root token from the caller's shell

PASS=0
FAIL=0

for tool in vault curl jq; do
  command -v "$tool" >/dev/null || { echo "Missing required tool: $tool" >&2; exit 2; }
done

if curl -s -o /dev/null --max-time 2 "$VAULT_ADDR/v1/sys/health"; then
  echo "Something is already listening on $VAULT_ADDR." >&2
  echo "Stop it first: this check needs a fresh dev server with demo-a/demo-b absent." >&2
  exit 2
fi

WORKDIR="$(mktemp -d)"
chmod 700 "$WORKDIR"
SERVER_PID=""
cleanup() {
  [[ -n "$SERVER_PID" ]] && kill "$SERVER_PID" 2>/dev/null && wait "$SERVER_PID" 2>/dev/null
  rm -rf "$WORKDIR"
}
trap cleanup EXIT

section() { printf '\n=== %s ===\n' "$*"; }
pass()    { PASS=$((PASS + 1)); printf '  PASS  %s\n' "$*"; }
fail()    { FAIL=$((FAIL + 1)); printf '  FAIL  %s\n' "$*"; }

# --- HTTP helper -------------------------------------------------------------
# api TOKEN METHOD PATH [JSON_BODY] -> sets HTTP_CODE and HTTP_BODY
api() {
  local token="$1" method="$2" path="$3" body="${4:-}"
  local args=(-s -o "$WORKDIR/body" -w '%{http_code}' --max-time 10
              -X "$method" -H "X-Vault-Token: $token" "$VAULT_ADDR/v1/$path")
  [[ -n "$body" ]] && args+=(-H 'Content-Type: application/json' --data "$body")
  HTTP_CODE="$(curl "${args[@]}")" || HTTP_CODE="000"
  HTTP_BODY="$(cat "$WORKDIR/body" 2>/dev/null)"
}

# expect_api_denied LABEL METHOD PATH [BODY]   (always uses the restricted token)
expect_api_denied() {
  local label="$1"; shift
  api "$RESTRICTED_TOKEN" "$@"
  if [[ "$HTTP_CODE" == "403" && "$HTTP_BODY" == *"permission denied"* ]]; then
    pass "$label -> HTTP 403 permission denied (expected denial)"
  elif [[ "$HTTP_CODE" =~ ^2 ]]; then
    fail "$label -> HTTP $HTTP_CODE: UNEXPECTED SUCCESS"
  else
    fail "$label -> HTTP $HTTP_CODE (not an authorization denial): $HTTP_BODY"
  fi
}

# expect_cli_denied LABEL vault-args...         (always uses the restricted token)
expect_cli_denied() {
  local label="$1"; shift
  local out rc
  out="$(VAULT_TOKEN="$RESTRICTED_TOKEN" vault "$@" 2>&1)"; rc=$?
  if [[ $rc -ne 0 && "$out" == *"Code: 403"* && "$out" == *"permission denied"* ]]; then
    pass "$label -> CLI exit $rc, Code: 403 permission denied (expected denial)"
  elif [[ $rc -eq 0 ]]; then
    fail "$label -> CLI exit 0: UNEXPECTED SUCCESS"
  else
    fail "$label -> CLI exit $rc (not an authorization denial): $(echo "$out" | tr '\n' ' ')"
  fi
}

# root_status METHOD PATH -> prints HTTP code using the root token (setup/verification only)
root_status() { api "$ROOT_TOKEN" "$@"; echo "$HTTP_CODE"; }

# --- 0. Fresh dev server -----------------------------------------------------
section "0. Start fresh Vault dev server"
vault server -dev >"$WORKDIR/server.log" 2>&1 &
SERVER_PID=$!
for _ in $(seq 1 30); do
  curl -s -o /dev/null "$VAULT_ADDR/v1/sys/health" && break
  sleep 1
done
ROOT_TOKEN="$(awk '/^Root Token:/ {print $3; exit}' "$WORKDIR/server.log")"
[[ -n "$ROOT_TOKEN" ]] || { echo "Dev server did not start; see its log." >&2; exit 2; }
echo "  VAULT_ADDR=$VAULT_ADDR"
echo "  $(vault version)"
echo "  Root token: <redacted, used for setup only>"

# --- 1. Root setup: mount check, policy, restricted token --------------------
section "1. Root setup: verify KV v2 mount, install policy, create restricted token"
export VAULT_TOKEN="$ROOT_TOKEN"
vault secrets list -detailed | awk 'NR<=2 || $1=="secret/"' | sed 's/^/  /'
kv_version="$(vault secrets list -detailed -format=json | jq -r '."secret/".options.version')"
kv_type="$(vault secrets list -detailed -format=json | jq -r '."secret/".type')"
if [[ "$kv_type" == "kv" && "$kv_version" == "2" ]]; then
  pass "secret/ is a KV version 2 mount"
else
  fail "secret/ is type=$kv_type version=$kv_version, expected kv v2"
fi

vault policy write demo-a-reader "$POLICY_FILE" | sed 's/^/  /'
echo "  Installed policy demo-a-reader:"
vault policy read demo-a-reader | sed 's/^/    /'

vault token create -policy=demo-a-reader -no-default-policy -format=json >"$WORKDIR/token.json"
RESTRICTED_TOKEN="$(jq -r '.auth.client_token' "$WORKDIR/token.json")"
echo "  Restricted token: <redacted>. Policies from the creation response:"
jq '{policies: .auth.policies, token_policies: .auth.token_policies,
     identity_policies: .auth.identity_policies}' "$WORKDIR/token.json" | sed 's/^/    /'
if jq -e '.auth.policies == ["demo-a-reader"] and .auth.token_policies == ["demo-a-reader"]
          and ((.auth.identity_policies // []) | length == 0)' "$WORKDIR/token.json" >/dev/null; then
  pass "restricted token carries only demo-a-reader (no default, root or identity policy)"
else
  fail "restricted token policies are not exactly [demo-a-reader]"
fi
rm -f "$WORKDIR/token.json"
unset VAULT_TOKEN

for s in demo-a demo-b; do
  [[ "$(root_status GET "secret/metadata/$s")" == "404" ]] \
    && pass "root check: $s is absent before the creation-denial phase" \
    || fail "root check: $s already exists; restart with a fresh dev server"
done

# --- 2. Restricted: create while absent --------------------------------------
section "2. Restricted token: create while demo-a and demo-b are absent (tests 'create')"
for s in demo-a demo-b; do
  expect_cli_denied "kv put -mount=secret $s (absent)" kv put -mount=secret "$s" value=dummy
  expect_api_denied "POST /v1/secret/data/$s (absent)" POST "secret/data/$s" '{"data":{"value":"dummy"}}'
done
for s in demo-a demo-b; do
  [[ "$(root_status GET "secret/metadata/$s")" == "404" ]] \
    && pass "root check: $s still absent after denied creates" \
    || fail "root check: $s was created by the restricted token"
done

# --- 3. Root setup: seed dummy secrets and a disposable policy ---------------
section "3. Root setup: seed dummy secrets, create assessment-existing"
export VAULT_TOKEN="$ROOT_TOKEN"
vault kv put -mount=secret demo-a value=dummy-a >/dev/null && echo "  seeded secret/demo-a (dummy value)"
vault kv put -mount=secret demo-b value=dummy-b >/dev/null && echo "  seeded secret/demo-b (dummy value)"
printf 'path "secret/data/assessment-placeholder" {\n  capabilities = ["read"]\n}\n' \
  | vault policy write assessment-existing - >/dev/null && echo "  created policy assessment-existing"
[[ "$(root_status GET sys/policies/acl/assessment-new)" == "404" ]] && echo "  assessment-new is absent"
EXISTING_BEFORE="$(vault policy read assessment-existing)"
unset VAULT_TOKEN

# --- 4. Restricted: read and update existing secrets -------------------------
section "4. Restricted token: read and update existing secrets"
out="$(VAULT_TOKEN="$RESTRICTED_TOKEN" vault kv get -mount=secret -format=json demo-a 2>&1)"; rc=$?
if [[ $rc -eq 0 ]] && echo "$out" | jq -e '.data.data.value == "dummy-a"' >/dev/null 2>&1; then
  pass "kv get -mount=secret demo-a -> allowed, keys=$(echo "$out" | jq -c '.data.data | keys'), value=<redacted dummy>"
else
  fail "kv get -mount=secret demo-a -> expected success, got exit $rc: $(echo "$out" | tr '\n' ' ')"
fi
api "$RESTRICTED_TOKEN" GET secret/data/demo-a
if [[ "$HTTP_CODE" == "200" ]] && echo "$HTTP_BODY" | jq -e '.data.data.value == "dummy-a"' >/dev/null 2>&1; then
  pass "GET /v1/secret/data/demo-a -> HTTP 200, value=<redacted dummy>"
else
  fail "GET /v1/secret/data/demo-a -> HTTP $HTTP_CODE, expected 200"
fi

expect_cli_denied "kv get -mount=secret demo-b" kv get -mount=secret demo-b
expect_api_denied "GET /v1/secret/data/demo-b" GET secret/data/demo-b
for s in demo-a demo-b; do
  expect_cli_denied "kv put -mount=secret $s (existing)" kv put -mount=secret "$s" value=dummy
  expect_api_denied "POST /v1/secret/data/$s (existing)" POST "secret/data/$s" '{"data":{"value":"dummy"}}'
done
export VAULT_TOKEN="$ROOT_TOKEN"
for s in demo-a demo-b; do
  v="$(vault kv get -mount=secret -format=json "$s" | jq -r '.data.metadata.version')"
  [[ "$v" == "1" ]] && pass "root check: $s still at version 1 (no write got through)" \
                    || fail "root check: $s is at version $v"
done
unset VAULT_TOKEN

# --- 5. Restricted: ACL policy administration --------------------------------
section "5. Restricted token: ACL policy administration"
NEW_POLICY_BODY='{"policy":"path \"secret/data/*\" {\n  capabilities = [\"read\", \"update\"]\n}\n"}'
expect_api_denied "LIST /v1/sys/policies/acl" LIST sys/policies/acl
expect_api_denied "GET /v1/sys/policies/acl/assessment-existing" GET sys/policies/acl/assessment-existing
expect_api_denied "POST /v1/sys/policies/acl/assessment-new (create)" POST sys/policies/acl/assessment-new "$NEW_POLICY_BODY"
expect_api_denied "POST /v1/sys/policies/acl/assessment-existing (update)" POST sys/policies/acl/assessment-existing "$NEW_POLICY_BODY"
expect_api_denied "DELETE /v1/sys/policies/acl/assessment-existing" DELETE sys/policies/acl/assessment-existing

export VAULT_TOKEN="$ROOT_TOKEN"
[[ "$(root_status GET sys/policies/acl/assessment-new)" == "404" ]] \
  && pass "root check: assessment-new still absent" || fail "root check: assessment-new was created"
[[ "$(vault policy read assessment-existing 2>/dev/null)" == "$EXISTING_BEFORE" ]] \
  && pass "root check: assessment-existing unchanged" || fail "root check: assessment-existing changed or deleted"
unset VAULT_TOKEN

# --- Summary -----------------------------------------------------------------
section "Summary"
echo "  $PASS passed, $FAIL failed"
[[ $FAIL -eq 0 ]] && echo "  RESULT: PASS" || echo "  RESULT: FAIL"
[[ $FAIL -eq 0 ]]

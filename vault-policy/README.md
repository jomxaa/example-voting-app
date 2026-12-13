# Vault: least-privilege policy for the demo-a deployment job

| File | What it is |
|---|---|
| [`demo-a-reader.hcl`](demo-a-reader.hcl) | The corrected policy (deliverable 1) |
| [`check-permissions.sh`](check-permissions.sh) | Repeatable permission check (deliverable 2) |
| [`evidence/check-output.txt`](evidence/check-output.txt) | Redacted output of a full passing run (deliverable 3) |
| [`evidence/negative-control-inherited-policy.txt`](evidence/negative-control-inherited-policy.txt) | Same check run against the inherited policy, which fails as expected |
| [`inherited-broad.hcl`](inherited-broad.hcl) | The inherited policy, kept only for that negative control |

## The policy decision

Inherited policy:

```hcl
path "secret/data/*" {
  capabilities = ["read", "update"]
}
```

Corrected policy `demo-a-reader`:

```hcl
path "secret/data/demo-a" {
  capabilities = ["read"]
}
```

**What the inherited policy actually allows.** The wildcard matches every
secret's data path in the `secret/` KV v2 mount, not just demo-a.

- **Existing secrets:** `read` lets the token read any secret in the mount
  (demo-b and anything else stored there), and `update` lets it write a new
  version of any of them. A deployment job that only consumes one credential
  could overwrite every other application's credentials.
- **Absent secrets:** creating a secret that does not exist yet needs the
  `create` capability, which this policy does not grant. A first-time write
  is denied. That is why the check tests creation separately while both paths
  are absent: a write to an existing path only tests `update`.

The negative-control run confirms this: with the inherited policy, the
creation attempts are still denied, but reading demo-b and overwriting both
demo-a and demo-b succeed (8 failed checks, both secrets end at version 3).

**Why the new policy is sufficient.** The job only reads the current demo-a
credentials. `vault kv get -mount=secret demo-a` issues `GET
/v1/secret/data/demo-a`, which needs only `read` on `secret/data/demo-a`. The
policy grants that one capability on that one exact path: no wildcard, no
`create`/`update`/`patch`/`delete`/`list`, nothing under `secret/metadata/`,
and nothing under `sys/`. Reading older versions of demo-a goes through the same
data path, which is acceptable for this assessment.

**CLI path vs API/policy path.** With KV v2, the `vault kv` CLI takes the
short name (`-mount=secret demo-a`), but the requests go to a different API
path: data lives under `secret/data/<name>` and version metadata under
`secret/metadata/<name>`. Policies match the API path, so a policy written as
`path "secret/demo-a"` would match nothing for a KV v2 read and the job would be
denied. The policy must name `secret/data/demo-a`.

## Setup

Needs `vault`, `curl` and `jq` (the script was run with bash 5.2 on Linux).

| Tool | Version used |
|---|---|
| Vault | v2.2.2 (c56e7e670bd8c79104c27b6c10138226538a6db2), built 2026-11-11 |
| KV secrets engine | v0.27.0+builtin, `secret/` mount, `map[version:2]` |
| curl | 8.5.0 |
| jq | 1.7 |

Install Vault from [HashiCorp's releases](https://developer.hashicorp.com/vault/install)
and check it with `vault version`.

The script handles the whole environment itself:

- It starts `vault server -dev` on the default `127.0.0.1:8200` and sets
  `VAULT_ADDR=http://127.0.0.1:8200`. It refuses to run if a server is already
  listening there, because the absent-path phase needs a fresh server. The dev
  server is in-memory and is stopped at the end of the run, so every run starts
  clean.
- It checks with `vault secrets list -detailed` that `secret/` is a KV v2 mount
  (KV v1 is never enabled).
- It runs `vault token create -policy=demo-a-reader -no-default-policy`
  and checks the creation response: `policies` and `token_policies` are exactly
  `["demo-a-reader"]`, and `identity_policies` is empty. Only the policy names
  are printed.

**Root vs restricted token.** `VAULT_TOKEN` is unset at the start and set
explicitly for each phase. The root token is used only to inspect the mount,
install policies, create the restricted token, seed the dummy secrets, create
`assessment-existing`, and verify afterwards that nothing changed. Every
evaluated check uses the restricted token, both as `VAULT_TOKEN` for the CLI and
as the `X-Vault-Token` header for the API.

## Verification procedure

```bash
cd vault-policy
./check-permissions.sh | tee evidence/check-output.txt
```

It exits 0 only if all checks pass. In order:

1. **Before either secret exists**, creating `demo-a` and `demo-b` is denied
   (CLI `kv put` and `POST /v1/secret/data/<name>`). Root then confirms both
   are still absent.
2. **Root seeds** both secrets with dummy values and creates the disposable
   policy `assessment-existing`. `assessment-new` stays absent.
3. **After both exist**: reading `demo-a` succeeds (CLI and `GET`); reading
   `demo-b` is denied; writing a new value to either path is denied. Root then
   confirms both are still at version 1.
4. **ACL policy administration** is denied: `LIST /v1/sys/policies/acl`,
   `GET` on `assessment-existing`, `POST` to create `assessment-new`, `POST` to
   update `assessment-existing` (valid HCL in the JSON body), and `DELETE` on
   `assessment-existing`. Root then confirms `assessment-new` is absent and
   `assessment-existing` is unchanged. The restricted token's own policy is
   never touched.

**What counts as a denial.** Only an authorization failure: HTTP `403` with
`permission denied` from the API, or a non-zero CLI exit with `Code: 403` and
`permission denied`. A `2xx` is reported as `UNEXPECTED SUCCESS`, and any other
result (400 malformed request, 404 missing object, `000` connection failure)
is reported as a failure, not a denial.

**Negative control.** `./check-permissions.sh inherited-broad.hcl` installs the
inherited policy under the same name and must end with `RESULT: FAIL`. This
shows the script can detect overreach, not just print PASS.

**Redaction.** The output never contains the root or restricted token, and
secret values are shown only as key names (`keys=["value"]`). The dev server
log, which contains the root token, and the token creation response are kept
in a private temporary directory that is deleted when the script exits. All
secret values are dummies.

## Limitations of the disposable environment

- Dev mode runs in memory, unsealed, over plain HTTP with a root token. It is
  fine for checking an access-control decision but nothing about it is
  production-like (no TLS, storage, audit device, or auth method).
- The restricted token is created directly by root with
  `-no-default-policy`, so it carries no `default` policy and no identity
  policies. A real deployment job would log in through an auth method (for
  example AppRole or JWT), and policies attached to that role, the `default`
  policy, or the job's identity entity/groups would add to what is tested here.
- Without `default`, the token cannot look itself up (`vault token lookup`),
  which is expected and the policy was not widened to allow it.
- Only the paths and requests listed in the assessment are tested. Other
  `sys/` endpoints, Enterprise policy types (Sentinel, EGP/RGP) and namespaces
  are out of scope.

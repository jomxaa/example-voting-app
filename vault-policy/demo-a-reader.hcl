# demo-a-reader: least-privilege policy for the demo-a deployment job.
#
# The job only needs to read the current demo-a credentials from the KV v2
# engine mounted at secret/. With KV v2, `vault kv get -mount=secret demo-a`
# reads the API path secret/data/demo-a, so that exact path is granted, with
# the single "read" capability. No wildcard, no create/update/delete/list, no
# access to secret/metadata/*, to other secrets, or to sys/*.
path "secret/data/demo-a" {
  capabilities = ["read"]
}

# The inherited policy, kept ONLY as a negative control for check-permissions.sh.
# Do not install it for the deployment job: it grants read and update on every
# KV v2 secret under secret/.
path "secret/data/*" {
  capabilities = ["read", "update"]
}

# External Secrets Operator: read-only access to the platform's secrets.
# Paths follow the convention shared with AWS Secrets Manager (plan §8):
#   platform/<namespace>/<name>   (KV v2 mounted at secret/)
path "secret/data/platform/*" {
  capabilities = ["read"]
}

path "secret/metadata/platform/*" {
  capabilities = ["read", "list"]
}

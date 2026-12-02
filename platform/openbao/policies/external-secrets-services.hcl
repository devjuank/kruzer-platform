# External Secrets Operator, store "service-secrets": read-only access to the services'
# secrets, and nothing else (plan D7). Paths follow the convention shared with AWS
# Secrets Manager: services/<service>/<name> (KV v2 mounted at secret/).
path "secret/data/services/*" {
  capabilities = ["read"]
}

path "secret/metadata/services/*" {
  capabilities = ["read", "list"]
}

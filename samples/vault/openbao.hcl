# Configuration of OpenBao for samples/vault/openbao.yml: copy it to /etc/mkit/openbao/openbao.hcl on the host.
ui            = true
disable_mlock = true

storage "raft" {
  path    = "/openbao/file"
  node_id = "mkit"
}

listener "tcp" {
  address     = "0.0.0.0:8200"
  tls_disable = true # plain http inside the mkit network: see docs/vault.md before using it elsewhere
}

api_addr     = "http://127.0.0.1:8200"
cluster_addr = "http://127.0.0.1:8201"

# Auto-unseal: the server unseals itself when it starts (see "Unseal by itself" in docs/vault.md). Create the key first:
#   sudo sh -c 'openssl rand -hex 32 | tr -d "\n" > /etc/mkit/openbao/unseal.key'
# seal "static" {
#   current_key_id = "k1"
#   current_key    = "file:///openbao/config/unseal.key"
# }

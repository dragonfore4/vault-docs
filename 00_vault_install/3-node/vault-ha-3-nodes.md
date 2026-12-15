# Vault HA – 3 Nodes (Raft, HTTPS with internal CA)

Each node has its own copy of this folder, created on that server:

```
vault/
├── compose.yaml
├── config/
│   ├── vault.hcl                                  # Vault config (loaded by Vault)
│   ├── wildcard.kgov.gtbnonprd.vayuktbcs.cer      # TLS certificate (full chain)
│   ├── wildcard.kgov.gtbnonprd.vayuktbcs.key      # TLS private key
│   └── ca.crt                                     # internal CA (for clients and ESO)
└── data/              # owner must be 100:1000
```

Vault terminates TLS itself. If an ingress or load balancer terminates TLS instead, skip Step 0 and keep `http://` and `tls_disable = 1`.

## Step 0: TLS files (every node)

Put the certificate, key and CA in `config/` (the folder is already mounted into the container):

```bash
cd /app/vault/config
ls -l
# expect: vault.hcl, wildcard.kgov.gtbnonprd.vayuktbcs.cer, wildcard.kgov.gtbnonprd.vayuktbcs.key, ca.crt
```

## Step 1: Create the folder and files (every node)

```bash
# Folders
mkdir -p /app/vault/config /app/vault/data
cd /app/vault

# compose.yaml
cat > compose.yaml <<'YAML'
services:
  vault:
    image: kcshbr83.kcs/kgov-nonprod/vault/vault:2.2.2 # YOU MIGHT NEED TO CHANGE THIS
    container_name: vault
    user: "40001:4000"
    ports:
      - "8200:8200"
      - "8201:8201"
    environment:
      VAULT_ADDR: "https://127.0.0.1:8200"
      VAULT_CACERT: "/vault/config/ca.crt"
      HOME: "/tmp"
    volumes:
      - ./config:/vault/config:ro
      - ./data:/vault/data:rw
    command: vault server -config=/vault/config/vault.hcl
YAML

# config/vault.hcl (edit the 3 per-node values, see the table below)
cat > config/vault.hcl <<'HCL'
ui            = true
disable_mlock = true

storage "raft" {
  path    = "/vault/data"
  node_id = "vault-1"                        # CHANGE per node

  retry_join {
    leader_api_addr     = "https://<NODE1_IP>:8200"
    leader_ca_cert_file = "/vault/config/ca.crt"
  }
  retry_join {
    leader_api_addr     = "https://<NODE2_IP>:8200"
    leader_ca_cert_file = "/vault/config/ca.crt"
  }
  retry_join {
    leader_api_addr     = "https://<NODE3_IP>:8200"
    leader_ca_cert_file = "/vault/config/ca.crt"
  }
}

listener "tcp" {
  address         = "0.0.0.0:8200"
  cluster_address = "0.0.0.0:8201"
  tls_cert_file   = "/vault/config/wildcard.kgov.gtbnonprd.vayuktbcs.cer"
  tls_key_file    = "/vault/config/wildcard.kgov.gtbnonprd.vayuktbcs.key"
}

api_addr     = "https://<THIS_NODE_IP>:8200" # CHANGE per node
cluster_addr = "https://<THIS_NODE_IP>:8201" # CHANGE per node
HCL

```

## Per-node values

Only these differ in `vault.hcl`:

| Node | `node_id` | `api_addr` | `cluster_addr` |
|------|-----------|------------|----------------|
| 1 | `vault-1` | `https://<NODE1_IP>:8200` | `https://<NODE1_IP>:8201` |
| 2 | `vault-2` | `https://<NODE2_IP>:8200` | `https://<NODE2_IP>:8201` |
| 3 | `vault-3` | `https://<NODE3_IP>:8200` | `https://<NODE3_IP>:8201` |

- The 3 `retry_join` blocks are identical on all nodes. See `config-template/` for per-node examples.
- Use an IP or name that is in the certificate SAN, otherwise nodes cannot verify each other (`x509: ... doesn't contain any IP SANs`).
- Vault ignores the scheme of `cluster_addr` (port 8201 always uses its own TLS), so `http://` also works there.

## Step 2: Start and set up

```bash
# 1. On every node
docker compose up -d

# 2. Node 1 only: init (SAVE the unseal keys and root token)
docker exec vault vault operator init

# 3. Every node: unseal, run 3 times with different keys
docker exec -it vault vault operator unseal

# 4. Node 2 and 3 only, if not auto-joined via retry_join
docker exec vault vault operator raft join -leader-ca-cert="$(cat /app/vault/config/ca.crt)" https://<NODE1_IP>:8200

# 5. Verify: expect 1 leader + 2 followers
docker exec -e VAULT_TOKEN=<root_token> vault vault operator raft list-peers
```

Check TLS from any machine that has `ca.crt` (expect `200`, or `429` on a standby, `503` if sealed):

```bash
curl -sS --cacert ca.crt -o /dev/null -w '%{http_code}\n' https://<VAULT_DNS_NAME>:8200/v1/sys/health
```

## Common mistakes

- Duplicate `node_id`.
- `api_addr` / `cluster_addr` not the node's own IP.
- Extra `.hcl` files in `config/`. Vault loads every `.hcl` file in that folder.
- Ports `8200` / `8201` blocked between nodes.
- `.cer` without the intermediate CA, or a SAN that misses the IP or name you use.
- `.key` not readable by user `40001:4000` (Vault fails to start with a permission error).
- `tls_disable = 1` left in the listener while clients use `https://`.

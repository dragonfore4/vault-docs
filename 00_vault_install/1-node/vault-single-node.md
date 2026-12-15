# Vault – 1 Node (Raft, HTTPS with internal CA)

For learning/testing only (no HA).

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

## Step 0: TLS files

Put the certificate, key and CA in `config/`:

```bash
cd /app/vault/config
ls -l
# expect: vault.hcl, wildcard.kgov.gtbnonprd.vayuktbcs.cer, wildcard.kgov.gtbnonprd.vayuktbcs.key, ca.crt
```

## Step 1: Create the folder and files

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

# config/vault.hcl
cat > config/vault.hcl <<'HCL'
ui            = true
disable_mlock = true

storage "raft" {
  path    = "/vault/data"
  node_id = "vault-1"
}

listener "tcp" {
  address         = "0.0.0.0:8200"
  cluster_address = "0.0.0.0:8201"
  tls_cert_file   = "/vault/config/wildcard.kgov.gtbnonprd.vayuktbcs.cer"
  tls_key_file    = "/vault/config/wildcard.kgov.gtbnonprd.vayuktbcs.key"
}

api_addr     = "https://<HOST_IP>:8200" # CHANGE (an IP or name in the certificate SAN)
cluster_addr = "https://<HOST_IP>:8201" # CHANGE
HCL
```

## Step 2: Start and set up

```bash
docker compose up -d

docker exec vault vault operator init       # SAVE the unseal keys and root token
docker exec -it vault vault operator unseal # run 3 times with different keys
docker exec vault vault status
```

Check TLS from any machine that has `ca.crt` (expect `200`, or `503` if sealed):

```bash
curl -sS --cacert ca.crt -o /dev/null -w '%{http_code}\n' https://<VAULT_DNS_NAME>:8200/v1/sys/health
```

## Difference from 3-node

No `retry_join`, no failover.

## Common mistakes

- Extra `.hcl` files in `config/`. Vault loads every `.hcl` file in that folder.
- `.cer` without the intermediate CA, or a SAN that misses the IP or name you use.
- `.key` not readable by user `40001:4000` (Vault fails to start with a permission error).
- `tls_disable = 1` left in the listener while clients use `https://`.

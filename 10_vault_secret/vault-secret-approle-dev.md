# Vault Secrets, Policy and AppRole

## What is this and why do we need it

Apps in another Kubernetes cluster need passwords (Kafka, Redis, ...). Putting them in Git or YAML is unsafe. Instead we store them in Vault and let the app fetch them at runtime. This guide sets up three pieces:

| Piece | What it is | Why we need it |
|-------|------------|----------------|
| **KV v2 secrets** | Key/value store in Vault, with versioning | One safe place for passwords, not in Git |
| **Policy** (`kgov-read`) | Rules saying who can read which path | Least privilege: the app reads only `kgov/*`, nothing else |
| **AppRole** (`kgov-read-role`) | A login method for machines (`role-id` + `secret-id`) | Apps cannot type a password or use the root token. They log in with AppRole and get a short-lived token limited by the policy |

Flow: the app (or External Secrets Operator in cluster B) logs in with AppRole, gets a token, then reads `secret/kgov/*` over HTTPS.

Prerequisite: Vault is initialized and unsealed (see `../00_vault_install/3-node/vault-ha-3-nodes.md`). Run everything on the **leader**.

Reference scripts: `00_secret-dev.sh` (Part 1), `10_app-role.sh` (Part 2). Type the commands yourself; do not pipe the scripts in.

## Step 0: Log in

Every command needs a token, otherwise you get `permission denied`. Use the root token for setup only.

```bash
docker exec vault vault status          # Sealed: false, HA Mode: active
docker exec -it vault vault login       # paste the root token (hidden)
docker exec -it vault sh                # then run the commands below as `vault ...`
```

Re-running a command is safe (`path is already in use` just means it was done before).

## Part 1: Secrets and policy

**Goal:** store the secrets and define who may read them.

### 1.1 - 1.2 Enable KV v2 and write secrets

A standalone Vault has no KV engine by default. Values below are fake, replace them with real ones.

```bash
vault secrets enable -path=secret kv-v2

vault kv put secret/kgov/dev/kafka \
  KGOV_KAFKA_HOST="kafka.example.local:9092" \
  KGOV_KAFKA_USERNAME="demo-user" \
  KGOV_KAFKA_PASSWORD="demo-password"

vault kv put secret/kgov/dev/redis \
  KGOV_REDIS_HOST="redis.example.local:6379" \
  KGOV_REDIS_USERNAME="demo-user" \
  KGOV_REDIS_PASSWORD="demo-password"
```

### 1.3 Policy `kgov-read`

Gives read-only access to `kgov/`. KV v2 splits storage into `data/` (the values) and `metadata/` (versions, list), so the policy needs both paths.

```bash
vault policy write kgov-read - <<'POLICY'
path "secret/data/kgov/*" {
  capabilities = ["read"]
}
path "secret/metadata/kgov/*" {
  capabilities = ["read", "list"]
}
POLICY
```

### 1.4 Check

```bash
vault kv get secret/kgov/dev/kafka
vault policy read kgov-read
```

## Part 2: AppRole

**Goal:** give the app its own login that is tied to the `kgov-read` policy.

Run these **inside the container shell** (after `docker exec -it vault sh`). Do not add `docker exec`.

```sh
# Check the login first (if this fails, run `vault login` with the root token)
vault token lookup

# 2.1 Enable the AppRole login method (if it exists, "path is already in use" is fine)
vault auth enable approle

# 2.2 Create the role: tokens get the kgov-read policy, live 1h (max 4h)
vault write auth/approle/role/kgov-read-role \
  token_policies=kgov-read \
  token_ttl=1h \
  token_max_ttl=4h

# 2.3 Get the role-id (kept in $ROLE_ID for 2.5)
ROLE_ID=$(vault read -field=role_id auth/approle/role/kgov-read-role/role-id)
echo "role-id=$ROLE_ID"

# 2.4 Create a secret-id (kept in $SECRET_ID for 2.5)
#     !!! SAVE IT IMMEDIATELY !!!
#     It is shown ONLY ONCE. Vault cannot show it again.
#     Each run creates a NEW secret-id. Run this only when you need one.
SECRET_ID=$(vault write -f -field=secret_id auth/approle/role/kgov-read-role/secret-id)
echo "secret_id=$SECRET_ID"
```

> **MUST SAVE both lines now, in one place** (a password manager or a safe note). The variables exist only in this shell: if you type `exit`, the secret-id is lost and you must create a new one. Do not put them in Git or YAML.

**Shortcut:** `./20_approle-get.sh` runs 2.3 and 2.4 and prints both values (`--role-id-only` skips the new secret-id). Run it on the Vault VM after `vault login`.

Think of it as username + password. `secret_id_ttl` is unset (lab), so the secret-id never expires. In production, set it and rotate.

| Value | Secret? | Where it goes |
|-------|---------|---------------|
| `role-id` | No (username) | `roleId` in `../20_ESO/30_clustersecretstore-vault-approle-kgov.yaml` (ESO 4.3) |
| `secret-id` | **Yes** (password) | Secret `vault-approle` in cluster B (ESO 4.1). Never in Git. |

### 2.5 Test the login

Still inside the container. Confirms the role works and the policy limits it, before you hand the secret-id to cluster B.

```sh
# Log in with AppRole and keep only the token
APP_TOKEN=$(vault write -field=token auth/approle/login role_id="$ROLE_ID" secret_id="$SECRET_ID")

VAULT_TOKEN="$APP_TOKEN" vault kv get secret/kgov/dev/redis    # works
VAULT_TOKEN="$APP_TOKEN" vault kv get secret/other/path        # permission denied
```

If login fails, check the role (`vault read auth/approle/role/kgov-read-role`) and make sure `$SECRET_ID` is the newest one.

### 2.6 Store the secret-id in cluster B

On the **kubectl machine** (not the Vault VM), run `../20_ESO/25_vault-approle-secret.sh` and paste the `secret_id`. Or follow `../20_ESO/eso-install.md` (Step 4.1). Then run `exit` to leave the container.

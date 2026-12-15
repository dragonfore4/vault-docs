# External Secrets Operator (ESO) with Vault AppRole

Install ESO in the cluster that **uses** the secrets (cluster B) and connect it to Vault with AppRole.

**Prerequisites**
- Vault is running and unsealed (`00_vault_install/vault-ha-3-nodes.md`).
- Policy `kgov-read`, AppRole `kgov-read-role` and its `role-id` / `secret-id` exist (`10_vault_secret/vault-secret-approle-dev.md` or `-uat.md`).
- `kubectl` points at cluster B (`kubectl config current-context`).

## Files

| Order | File | Purpose |
|-------|------|---------|
| 1 | `00_eso-namespace.yaml` | Namespace `external-secrets` |
| 2 | `10_eso-crds.yaml` | 25 ESO CRDs, v2.14.0 |
| 3 | `20_eso-operator-kcshbr83.yaml` | ESO from Helm chart 2.14.0 (controller, webhook, cert-controller, RBAC). Image: `kcshbr83.kcs/docker-dhi/external-secrets:2.14.0` |
| 4 | `30_clustersecretstore-vault-approle-kgov.yaml` | `ClusterSecretStore/vault-backend` (AppRole login) |
| 5 | `40_clusterexternalsecret-kafka-{dev,uat}.yaml` | Example: copies `kgov/<env>/kafka` from Vault into Secret `kafka` in `demo2` |

## Step 1: Namespace

```bash
kubectl apply -f 00_eso-namespace.yaml
```

## Step 2: CRDs

The file is ~2 MB, so use **server-side apply**. A normal apply fails with `metadata.annotations: Too long`.

```bash
kubectl apply --server-side -f 10_eso-crds.yaml
```

<details>
<summary>Regenerate the file (only for first creation or an upgrade)</summary>

Use the same version as the operator. The tag has a `v` prefix.

```bash
curl -sSL -o 10_eso-crds.yaml \
  https://raw.githubusercontent.com/external-secrets/external-secrets/v2.14.0/deploy/crds/bundle.yaml
```
</details>

## Step 3: Operator

```bash
kubectl apply --server-side -f 20_eso-operator-kcshbr83.yaml
kubectl -n external-secrets get pods    # expect 3 pods Running
```

Wait for the webhook pod before Step 4. Otherwise you get `failed calling webhook "validate.clustersecretstore.external-secrets.io"`.

<details>
<summary>Regenerate the file (only if needed)</summary>

```bash
helm repo add external-secrets https://charts.external-secrets.io
helm repo update
helm template external-secrets external-secrets/external-secrets \
  --version 2.14.0 --namespace external-secrets \
  --set installCRDs=false > 20_eso-operator-kcshbr83.yaml

# use the internal registry image
sed -i '' 's#ghcr.io/external-secrets/external-secrets:v2.14.0#kcshbr83.kcs/docker-dhi/external-secrets:2.14.0#g' 20_eso-operator-kcshbr83.yaml
```
</details>

## Step 4: ClusterSecretStore

`30_clustersecretstore-vault-approle-kgov.yaml` needs these inputs:

| Input | Source | Destination | Secret? |
|-------|--------|-------------|---------|
| secret-id | AppRole doc 2.4 | Secret `external-secrets/vault-approle`, key `secret-id` (4.1) | **Yes** |
| Vault URL | Your Vault endpoint | `server` in the YAML (4.2) | No |
| role-id | AppRole doc 2.3 | `roleId` in the YAML (4.3) | No |
| CA certificate (HTTPS only) | Ingress/PKI team, or the Vault HTTPS endpoint | ConfigMap `external-secrets/vault-ca`, key `ca.crt`, and `caProvider` in the YAML (4.4) | No |

The IDs are created once in `10_vault_secret/vault-secret-approle-dev.md` or `-uat.md` (Part 2), whichever matches your environment. Do not run the Vault commands again here. Run `kubectl` commands against cluster B.

### 4.1 Create Secret `vault-approle` (secret-id)

Copy `secret_id` from AppRole doc 2.4. Vault shows it **only once**. If you lost it, create a new one there.

The name and key must match `secretRef` in the YAML:

```bash
kubectl -n external-secrets create secret generic vault-approle \
  --from-literal=secret-id='<secret_id>'
kubectl -n external-secrets get secret vault-approle    # check
```

Never put the secret-id in YAML or Git. To rotate, delete the Secret and create it again with the new value.

### 4.2 Vault URL

In `30_clustersecretstore-vault-approle-kgov.yaml`, set `server` to your Vault HTTPS URL (reachable from cluster B). Example below is `dev-vault`; change the host for other environments:

```yaml
    vault:
      server: "https://dev-vault.kgov.gtbnonprd.vayuktbcs:8200"    # your Vault URL: scheme, host and port only, no /ui/... path
      path: "secret"           # KV mount, leave as is
      version: "v2"            # KV v2, leave as is
```

### 4.3 role-id

Copy `role_id` from AppRole doc 2.3 into the same YAML:

```yaml
      auth:
        appRole:
          path: "approle"
          roleId: "<role_id>"
```

It does not change unless the role is recreated, and it is safe to commit.

### 4.4 CA certificate (needed when `server` is HTTPS)

ESO must trust the certificate of the `server` URL. Skip this step only if `server` is `http://`.

**Best:** get the root and intermediate CA (PEM) from the ingress or PKI team.

**Or** extract it with `openssl` (host and port, no `https://`, no path):

```bash
# Save all CA certificates (every block except the server certificate)
openssl s_client -connect dev-vault.kgov.gtbnonprd.vayuktbcs:8200 -servername dev-vault.kgov.gtbnonprd.vayuktbcs -showcerts </dev/null 2>/dev/null \
  | awk '/BEGIN CERTIFICATE/{n++} n>1 && /BEGIN CERTIFICATE/,/END CERTIFICATE/' > ca.crt

# Verify: expect "Verify return code: 0 (ok)"
openssl s_client -connect dev-vault.kgov.gtbnonprd.vayuktbcs:8200 -servername dev-vault.kgov.gtbnonprd.vayuktbcs -CAfile ca.crt </dev/null 2>/dev/null \
  | grep "Verify return code"
```

If `ca.crt` is empty, the server sends only its own certificate. Ask the PKI team.

Create the ConfigMap (the key must be `ca.crt`):

```bash
kubectl -n external-secrets create configmap vault-ca --from-file=ca.crt=ca.crt
kubectl -n external-secrets get configmap vault-ca -o jsonpath='{.data.ca\.crt}' | openssl x509 -noout -subject -enddate   # check
```

Then enable `caProvider` in `30_clustersecretstore-vault-approle-kgov.yaml` (uncomment it). The name and key must match the ConfigMap. `namespace` is required for a ClusterSecretStore:

```yaml
    vault:
      server: "https://dev-vault.kgov.gtbnonprd.vayuktbcs:8200"
      caProvider:
        type: ConfigMap
        name: vault-ca
        key: ca.crt
        namespace: external-secrets
```

If you renew the CA later, update the ConfigMap, then reload the store (see Force reload).

> If Vault runs with `tls_disable = 1`, an ingress or load balancer terminates HTTPS. Use the CA of **that** endpoint.

### 4.5 Apply

```bash
kubectl apply -f 30_clustersecretstore-vault-approle-kgov.yaml
kubectl get clustersecretstore vault-backend    # STATUS Valid, READY True
```

## Step 5: ClusterExternalSecret (example: kafka)

Reads the Vault secret `kgov/<env>/kafka` and creates Secret `kafka` in every namespace that matches the selector.

| Field | Value | Meaning |
|-------|-------|---------|
| `namespaceSelectors` | `demo2` | Target namespaces. Add more under `values`. |
| `secretStoreRef` | `vault-backend` | Store from Step 4 |
| `refreshInterval` | `15s` | Re-read interval. Use about `1h` in production. |
| `target.name` | `kafka` | Kubernetes Secret name |
| `dataFrom.extract.key` | `kgov/dev/kafka` | Path under the `secret` mount, **without `data/`**. Each key becomes a Secret key. |

Paths outside `kgov/` give `permission denied` (policy `kgov-read`).

### 5.1 Apply (pick one)

```bash
kubectl create namespace demo2

kubectl apply -f 40_clusterexternalsecret-kafka-dev.yaml   # Dev
kubectl apply -f 40_clusterexternalsecret-kafka-uat.yaml   # UAT
```

### 5.2 Check

```bash
kubectl -n demo2 get externalsecret kafka      # expect SecretSynced, READY True
kubectl -n demo2 get secret kafka -o jsonpath='{.data.KGOV_KAFKA_HOST}' | base64 -d; echo
kubectl -n demo2 describe externalsecret kafka # events if not synced
```

### 5.3 Test that it follows Vault

```bash
# On the Vault leader
docker exec vault vault kv put secret/kgov/dev/kafka \
  KGOV_KAFKA_HOST="kafka.example.local:9092" \
  KGOV_KAFKA_USERNAME="demo-user" \
  KGOV_KAFKA_PASSWORD="new-password"

# After one refreshInterval (15s)
kubectl -n demo2 get secret kafka -o jsonpath='{.data.KGOV_KAFKA_PASSWORD}' | base64 -d; echo
```

Pods that read the Secret as environment variables must restart. Mounted files update by themselves.

### 5.4 Clean up

```bash
kubectl delete -f 40_clusterexternalsecret-kafka-dev.yaml   # or -uat
```

This also deletes the `ExternalSecret` and Secret `kafka`. Stop pods that use it first.

---
#### Force reload

<details>
<summary>Force reload the css and ces (click to expand) you can skip this</summary>

Use these when you don't want to wait for `refreshInterval`, or after you change something the controller only reads at startup.

### Reload the store (css)

The store has no refresh interval. Use this after you change the YAML, the `vault-approle` Secret or the CA.

```bash
# Note the Valid event count and age
kubectl describe css vault-backend | grep Valid

# Force a reconcile. The ESO docs list force-sync only for ExternalSecret and ClusterExternalSecret,
# so confirm with the event count below. If it does not change, use the restart further down.
kubectl annotate clustersecretstore vault-backend force-sync=$(date +%s) --overwrite
sleep 3

# Check: the event count goes up by 1 and the age drops to a few seconds
kubectl describe css vault-backend | grep Valid
kubectl get css vault-backend    # STATUS Valid, READY True
```

If you replaced the `vault-approle` Secret or the CA and the store keeps the old result, restart the controller. It is safe: existing Secrets stay, and syncing pauses for a few seconds.

```bash
kubectl -n external-secrets rollout restart deployment external-secrets
```

A `Valid` status only proves ESO could log in. For a full proof, see 5.3.

### Reload the secret (ces)

Annotating the ces refreshes **all** the `ExternalSecret`s it created:

```bash
kubectl annotate clusterexternalsecret kafka-uat external-secrets.io/force-sync=$(date +%s) --overwrite

# Check: refreshTime should be a few seconds ago
kubectl -n demo2 get externalsecret kafka -o jsonpath='{.status.refreshTime}{"\n"}'
kubectl -n demo2 get secret kafka -o jsonpath='{.data.KGOV_KAFKA_PASSWORD}' | base64 -d; echo
```

To refresh one namespace only, annotate its `ExternalSecret` instead:

```bash
kubectl -n demo2 annotate externalsecret kafka force-sync=$(date +%s) --overwrite
```

</details>

## Troubleshooting

| Symptom | Likely cause |
|---------|--------------|
| `metadata.annotations: Too long` | CRDs applied without `--server-side` |
| `failed calling webhook ...` | Webhook pod not ready. Wait and re-apply. |
| `x509: certificate signed by unknown authority` | `caProvider` not enabled in the store YAML, or wrong or missing `vault-ca` ConfigMap (name, key or namespace) |
| `invalid role or secret ID` | Wrong `roleId`, or `vault-approle` holds an old secret-id |
| ExternalSecret `permission denied` | Path outside `kgov/`, or `key` includes `data/` |
| `ClusterExternalSecret` provisions nothing | Namespace missing, or not in `namespaceSelectors` |
| `ImagePullBackOff` | Cannot pull from `kcshbr83.kcs`. Check registry access. |

## Upgrading ESO

1. Download the new CRD file for the new version (Step 2).
2. Apply the CRDs, then the operator file (Step 3).

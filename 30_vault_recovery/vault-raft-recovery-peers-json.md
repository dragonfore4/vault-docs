# Vault Raft Recovery with peers.json (2 of 3 nodes down)

> Run every step on the **healthy (surviving) node**, the one with the most recent data. Do not start the dead nodes until Step 5.

## Step 1: Collect values

From `config/vault.hcl` on the survivor:

| Value | Source | Example |
|-------|--------|---------|
| `id` | `node_id` in `storage "raft"` (must match exactly) | `vault-1` |
| `address` | this node's `cluster_addr` host + port **8201** (not 8200), no `http://` | `13.251.124.180:8201` |

## Step 2: Create peers.json

Stop Vault and back up the data folder first:

```bash
docker compose stop
cp -a data data.backup-$(date +%Y%m%d-%H%M%S)
```

The host path is `data/raft/peers.json` (mounted as `/vault/data/raft/peers.json`):

```bash
ls data/raft    # the folder already exists next to vault.db

cat > data/raft/peers.json <<'EOF'
[
  {
    "id": "vault-1",
    "address": "13.251.124.180:8201",
    "non_voter": false
  }
]
EOF
```

List **only the survivor**. `non_voter` is optional (default `false`).

## Step 3: Start and unseal

```bash
docker compose up -d
docker logs -f vault
```

Expect these lines. Vault reads `peers.json` at startup and deletes it:

```
raft recovery initiated: recovery_file=peers.json
raft recovery found new config
raft recovery deleted peers.json
```

If they are missing, check the file path and the `id`. Then unseal with 3 different keys:

```bash
docker exec -it vault vault operator unseal
```

## Step 4: Verify

```bash
docker exec -it vault vault login
docker exec vault vault operator raft list-peers   # only the survivor: leader, Voter = true
docker exec vault vault status                     # Sealed false, HA Mode active
```

Check the data:

```bash
# Old data exists (use any secret you know existed, e.g. from 10_vault_secret)
docker exec vault vault kv get secret/kgov/uat/kafka
```

If the old secret is missing, you may have recovered from a node with older data. Stop and compare with your backup or snapshot.

The cluster is now a **1-node cluster with no fault tolerance**. Do Step 5 as soon as the DCs are back.

## Step 5: Rejoin the other nodes

The recovered nodes still hold **old Raft data and the old membership list**. Wipe them and join as new members. Do the nodes **one at a time** (node 2, then node 3), and make sure the survivor is the leader first.

On each recovered node:

1. Stop Vault, back up and empty the data folder. Keep `config/vault.hcl` as is.
   ```bash
   docker compose stop
   cp -a data data.old-$(date +%Y%m%d-%H%M%S)
   rm -rf data/*
   ```
2. Start Vault. `retry_join` in `vault.hcl` should join the leader by itself.
   ```bash
   docker compose up -d
   ```
3. Wait about 30 seconds, then unseal with 3 keys:
   ```bash
   docker exec -it vault vault operator unseal
   ```
4. **On the leader**, check that this node is in the peer list:
   ```bash
   docker exec vault vault operator raft list-peers
   ```
   - **Listed** (for example `vault-2`): it joined. Go to step 5.
   - **Not listed:** join by hand, then unseal again (step 3). If it fails, check that ports `8200` and `8201` are open between the nodes.
     ```bash
     docker exec vault vault operator raft join http://<SURVIVOR_IP>:8200
     ```
5. Check that data was copied. A follower forwards reads to the leader, so a normal `kv get` does **not** prove replication. Compare Raft indexes on the leader and the rejoined node:
   ```bash
   docker exec vault vault status | grep -i raft
   ```
   The rejoined node's `Applied Index` should equal (or be just behind) the leader's `Committed Index` within a few seconds. If it stays far behind, check the node's logs and port `8201`.

> **Why wipe?** The recovered node still thinks it belongs to the old 3-node cluster, and its log may contain entries the new leader never had. A fresh join lets the leader replicate its data to it.

<details>
<summary>Alternative: list all 3 nodes in peers.json</summary>

Use this only if the 2 DCs return **soon**, with the **same addresses and healthy original data**. Otherwise use wipe-and-join above.

```json
[
  { "id": "vault-1", "address": "13.251.124.180:8201", "non_voter": false },
  { "id": "vault-2", "address": "13.212.227.50:8201",  "non_voter": false },
  { "id": "vault-3", "address": "18.138.224.190:8201", "non_voter": false }
]
```

Put the **same file** on every node you want to restore, then restart them. Quorum returns once 2 of 3 are up.
</details>

## After recovery

- `raft list-peers` shows 3 voters and one leader.
- Every node is unsealed (a restart does not keep the unsealed state).
- Take a snapshot and copy it **off the server**:
  ```bash
  docker exec vault vault operator raft snapshot save /vault/data/backup.snap
  ```
- Delete `data.backup-*` and `data.old-*` only when everything works. They contain Vault data, so keep them safe until then.

## Common mistakes

- Port `8200` in `address`. It must be the cluster port **8201**.
- `id` different from `node_id` in `vault.hcl`.
- `peers.json` placed in `data/` instead of `data/raft/`.
- Starting old nodes with old data while the survivor runs alone.
- Using `peers.json` during a network split between DCs.
- Forgetting to unseal after a restart.

## Prevention

- A 3-node cluster survives only **1** failure. To survive 2 DCs down you need 5 nodes (majority 3), or accept manual recovery like this.
- Schedule `raft snapshot save` (cron) and store snapshots off-site.
- Raft Autopilot removes dead servers only while quorum still exists. It cannot fix a lost quorum.

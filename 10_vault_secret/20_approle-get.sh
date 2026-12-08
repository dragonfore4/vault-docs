#!/usr/bin/env bash
# Print ONLY the AppRole role_id and a NEW secret_id (needs vault, no kubectl).
# Run on the Vault VM after: docker exec -it vault vault login
#
#   ./20_approle-get.sh                  # role_id + new secret_id
#   ./20_approle-get.sh --role-id-only   # role_id only, no new secret_id
#
# The secret_id is shown ONLY ONCE. Each run creates another one (old ones stay valid).
# If you are already inside the container shell, run:  VAULT_CMD=vault ./20_approle-get.sh

set -euo pipefail

ROLE="kgov-read-role"
read -r -a VAULT <<<"${VAULT_CMD:-docker exec vault vault}"

[ "${1:-}" = "--role-id-only" ] && ROLE_ID_ONLY=true || ROLE_ID_ONLY=false

"${VAULT[@]}" token lookup >/dev/null 2>&1 \
  || { echo "ERROR: not logged in. Run: docker exec -it vault vault login" >&2; exit 1; }

role_id=$("${VAULT[@]}" read -field=role_id "auth/approle/role/${ROLE}/role-id")
echo "role_id:   ${role_id}"

$ROLE_ID_ONLY && exit 0

secret_id=$("${VAULT[@]}" write -f -field=secret_id "auth/approle/role/${ROLE}/secret-id")
echo "secret_id: ${secret_id}"
echo
echo "!!! SAVE BOTH VALUES NOW. The secret_id is shown only once. Do not put them in Git. !!!"

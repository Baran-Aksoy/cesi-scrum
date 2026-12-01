#!/usr/bin/env bash
# Génère tous les secrets du projet dans inventory/group_vars/all/vault.yml
# puis chiffre le fichier avec Ansible Vault (un mot de passe est demandé).
set -euo pipefail
cd "$(dirname "$0")/.."

OUT=inventory/group_vars/all/vault.yml
if [[ -e "$OUT" ]]; then
  echo "$OUT existe déjà. Pour le modifier : ansible-vault edit $OUT" >&2
  exit 1
fi

hex() { openssl rand -hex "$1"; }

cat > "$OUT" <<EOF
---
vault_postgres_password: "$(hex 16)"
vault_postgres_api_password: "$(hex 16)"
vault_garage_rpc_secret: "$(hex 32)"
vault_garage_admin_token: "$(hex 32)"
# Format imposé par Garage : GK + 24 caractères hexa / secret de 64 caractères hexa
vault_s3_backup_key_id: "GK$(hex 12)"
vault_s3_backup_secret_key: "$(hex 32)"
vault_s3_admin_key_id: "GK$(hex 12)"
vault_s3_admin_secret_key: "$(hex 32)"
vault_api_key: "$(hex 32)"
vault_dwh_etl_password: "$(hex 16)"
vault_dwh_analyst_password: "$(hex 16)"
EOF

ansible-vault encrypt "$OUT"
echo "Secrets générés et chiffrés dans $OUT"

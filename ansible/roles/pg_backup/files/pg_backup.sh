#!/usr/bin/env bash
# =============================================================================
# pg_backup.sh : sauvegarde PostgreSQL (conteneur Docker Compose) vers le S3
# Déployé par Ansible (rôle pg_backup), lancé chaque nuit par cron.
#
#  1. dump de chaque base (pg_dump -Fc) et des rôles (pg_dumpall --globals-only)
#  2. vérification de chaque dump (pg_restore --list) + empreintes SHA256
#  3. envoi dans le S3 : daily/ toujours, weekly/ le dimanche, monthly/ le 1er
#  4. vérification de la taille des fichiers envoyés
#  5. purge des copies locales trop anciennes
# La purge dans le S3 est faite par Garage lui-même (règles de cycle de vie).
#
# Usage : pg_backup.sh [weekly] [monthly]   (force en plus l'envoi vers ces niveaux)
# =============================================================================
set -Eeuo pipefail
umask 077
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

STATE_DIR=/var/lib/pg_backup
# shellcheck source=/dev/null
source /etc/pg_backup/pg_backup.conf
set -a
# shellcheck source=/dev/null
source /etc/pg_backup/s3.env
set +a

log() { printf '%s [%s] %s\n' "$(date '+%F %T')" "$1" "$2" | tee -a "$LOG_FILE"; }

fail() {
  trap - ERR
  log ERREUR "$1"
  logger -t pg_backup -p user.err -- "$1" || true
  date -Is > "$STATE_DIR/last_failure"
  exit 1
}
trap 'fail "échec ligne $LINENO : $BASH_COMMAND"' ERR

# --- Une seule sauvegarde à la fois ---
exec 9> /run/lock/pg_backup.lock
flock -n 9 || fail "une sauvegarde est déjà en cours"

# --- Niveaux GFS alimentés par cette sauvegarde ---
TIERS=(daily)
if [[ "$(date +%u)" == "$WEEKLY_DAY" ]]; then TIERS+=(weekly); fi
if [[ "$(date +%-d)" == "$MONTHLY_DAY" ]]; then TIERS+=(monthly); fi
for forced in "$@"; do
  case "$forced" in
    weekly | monthly) [[ " ${TIERS[*]} " == *" $forced "* ]] || TIERS+=("$forced") ;;
    *) fail "niveau inconnu : $forced (attendu : weekly ou monthly)" ;;
  esac
done

TS=$(date -u +%Y%m%dT%H%M%SZ)
RUN_DIR="$BACKUP_DIR/$TS"
S3_DAILY="daily/$HOST_ID/$TS"

cd "$COMPOSE_DIR"
pg() { docker compose exec -T "$PG_SERVICE" "$@"; }

log INFO "Début de la sauvegarde $TS (niveaux : ${TIERS[*]})"
mkdir -p "$RUN_DIR"

# --- 1. Bases à sauvegarder (toutes par défaut) ---
if [[ -n "$DATABASES" ]]; then
  read -ra DBS <<< "$DATABASES"
else
  mapfile -t DBS < <(pg psql -U "$PG_USER" -d postgres -AtX -c \
    "SELECT datname FROM pg_database WHERE datallowconn AND NOT datistemplate ORDER BY 1")
fi
(( ${#DBS[@]} > 0 )) || fail "aucune base trouvée (PostgreSQL est-il démarré ?)"

# --- 2. Dumps + vérification ---
pg pg_dumpall -U "$PG_USER" --globals-only | gzip > "$RUN_DIR/globals.sql.gz"
for db in "${DBS[@]}"; do
  pg pg_dump -U "$PG_USER" -d "$db" -Fc > "$RUN_DIR/$db.dump"
  pg pg_restore --list < "$RUN_DIR/$db.dump" > /dev/null || fail "dump illisible : $db"
  log INFO "Base $db : $(du -h "$RUN_DIR/$db.dump" | cut -f1)"
done
(cd "$RUN_DIR" && sha256sum -- * > SHA256SUMS)

# --- 3. Envoi dans le S3 (daily), vérification, puis copie vers weekly/monthly ---
aws s3 cp --recursive --only-show-errors "$RUN_DIR/" "s3://$S3_BUCKET/$S3_DAILY/"
for file in "$RUN_DIR"/*; do
  name=$(basename "$file")
  remote_size=$(aws s3api head-object --bucket "$S3_BUCKET" --key "$S3_DAILY/$name" \
    --query ContentLength --output text)
  [[ "$remote_size" == "$(stat -c %s "$file")" ]] || fail "taille différente dans le S3 : $name"
done
log INFO "Envoyé dans s3://$S3_BUCKET/$S3_DAILY/"

for tier in "${TIERS[@]:1}"; do
  # --copy-props none : Garage n'implémente pas les tags d'objets
  aws s3 cp --recursive --only-show-errors --copy-props none \
    "s3://$S3_BUCKET/$S3_DAILY/" "s3://$S3_BUCKET/$tier/$HOST_ID/$TS/"
  log INFO "Copié dans s3://$S3_BUCKET/$tier/$HOST_ID/$TS/"
done

# --- 4. Purge des copies locales ---
while IFS= read -r -d '' old; do
  rm -rf -- "$old"
  log INFO "Purge locale : $old"
done < <(find "$BACKUP_DIR" -mindepth 1 -maxdepth 1 -type d \
  -mmin +$((LOCAL_RETENTION_DAYS * 1440)) -print0)

date -Is > "$STATE_DIR/last_success"
rm -f "$STATE_DIR/last_failure"
log INFO "Sauvegarde $TS terminée ($(du -sh "$RUN_DIR" | cut -f1))"

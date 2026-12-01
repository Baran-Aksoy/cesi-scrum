#!/usr/bin/env bash
# =============================================================================
# pg_restore_backup.sh : lister et restaurer les sauvegardes stockées dans le S3
# Déployé par Ansible (rôle pg_backup).
#
#  pg_restore_backup.sh list [daily|weekly|monthly]
#      liste les sauvegardes disponibles
#  pg_restore_backup.sh fetch <niveau>/<horodatage>
#      télécharge une sauvegarde et vérifie ses empreintes SHA256
#  pg_restore_backup.sh restore <niveau>/<horodatage> <base> [base_cible]
#      restaure <base> dans <base_cible> (par défaut <base>_restore : la base
#      d'origine n'est pas touchée). Si base_cible = base, confirmation demandée.
#  pg_restore_backup.sh restore-globals <niveau>/<horodatage>
#      recrée les rôles PostgreSQL (après une reconstruction complète)
#
#  Exemple : pg_restore_backup.sh restore daily/20261130T010000Z appdb
# =============================================================================
set -Eeuo pipefail
umask 077
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

# shellcheck source=/dev/null
source /etc/pg_backup/pg_backup.conf
set -a
# shellcheck source=/dev/null
source /etc/pg_backup/s3.env
set +a

cd "$COMPOSE_DIR"
pg() { docker compose exec -T "$PG_SERVICE" "$@"; }
die() { echo "ERREUR : $*" >&2; exit 1; }
usage() { sed -n '6,16p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 1; }

# Télécharge <niveau>/<horodatage> et affiche le répertoire local obtenu
fetch() {
  local run=$1 tier=${1%%/*} ts=${1#*/}
  [[ "$run" == */* && "$tier" =~ ^(daily|weekly|monthly)$ ]] \
    || die "format attendu : <niveau>/<horodatage>, ex. daily/20261130T010000Z"
  local dir="$BACKUP_DIR/restore/$ts"
  mkdir -p "$dir"
  aws s3 cp --recursive --only-show-errors "s3://$S3_BUCKET/$tier/$HOST_ID/$ts/" "$dir/"
  [[ -f "$dir/SHA256SUMS" ]] || die "sauvegarde introuvable dans le S3 : $run"
  (cd "$dir" && sha256sum --quiet -c SHA256SUMS) || die "empreintes SHA256 incorrectes"
  echo "$dir"
}

case "${1:-}" in
  list)
    for tier in ${2:-daily weekly monthly}; do
      echo "== $tier"
      aws s3 ls "s3://$S3_BUCKET/$tier/$HOST_ID/" 2> /dev/null \
        | awk -v t="$tier" '$1 == "PRE" { sub("/$", "", $2); print "  " t "/" $2 }' || true
    done
    ;;

  fetch)
    [[ -n "${2:-}" ]] || usage
    dir=$(fetch "$2")
    echo "Sauvegarde téléchargée et vérifiée dans $dir"
    ls -lh "$dir"
    ;;

  restore)
    run=${2:-}
    db=${3:-}
    [[ -n "$run" && -n "$db" ]] || usage
    target=${4:-${db}_restore}
    [[ "$target" =~ ^[A-Za-z0-9_]+$ ]] || die "nom de base cible invalide : $target"

    dir=$(fetch "$run")
    [[ -f "$dir/$db.dump" ]] || die "pas de dump de la base « $db » dans $run"

    if [[ "$target" == "$db" ]]; then
      read -rp "La base « $db » va être ÉCRASÉE par la sauvegarde $run. Taper OUI pour continuer : " answer
      [[ "$answer" == "OUI" ]] || die "abandon"
    fi

    exists=$(pg psql -U "$PG_USER" -d postgres -AtX \
      -c "SELECT 1 FROM pg_database WHERE datname = '$target'")
    [[ -n "$exists" ]] || pg createdb -U "$PG_USER" "$target"

    pg pg_restore -U "$PG_USER" -d "$target" --clean --if-exists --no-owner < "$dir/$db.dump"
    echo "OK : base « $db » de la sauvegarde $run restaurée dans « $target »"
    ;;

  restore-globals)
    [[ -n "${2:-}" ]] || usage
    dir=$(fetch "$2")
    # Les erreurs « role ... already exists » sont normales (rôle créé par le conteneur)
    gunzip -c "$dir/globals.sql.gz" | pg psql -U "$PG_USER" -d postgres -X -q
    echo "OK : rôles restaurés depuis $2"
    ;;

  *)
    usage
    ;;
esac

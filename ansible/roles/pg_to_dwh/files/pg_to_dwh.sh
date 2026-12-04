#!/usr/bin/env bash
# =============================================================================
# pg_to_dwh.sh : envoie les tables PostgreSQL vers l'entrepôt ClickHouse
# Déployé par Ansible (rôle pg_to_dwh), lancé chaque nuit par cron.
#
# Snapshot complet : chaque table est rechargée en entière à chaque passage.
#  1. liste des tables et de leurs colonnes (types PostgreSQL -> ClickHouse)
#  2. création d'une table temporaire « <cible>__tmp » dans ClickHouse
#  3. export (COPY ... CSV) envoyé directement dans ClickHouse (HTTP), sans
#     fichier intermédiaire, dans une transaction REPEATABLE READ
#  4. contrôle : nombre de lignes PostgreSQL = nombre de lignes ClickHouse
#  5. bascule atomique (EXCHANGE TABLES) : les requêtes d'analyse ne voient
#     jamais une table à moitié chargée
#  6. une ligne par table dans <base entrepôt>._sync_log
#
# Nom des tables dans l'entrepôt : <base>__<schéma>__<table>
# Usage : pg_to_dwh.sh
# =============================================================================
set -Eeuo pipefail
umask 077
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

STATE_DIR=/var/lib/pg_to_dwh
# shellcheck source=/dev/null
source /etc/pg_to_dwh/pg_to_dwh.conf
CURL_CONF=/etc/pg_to_dwh/curl.conf

log() { printf '%s [%s] %s\n' "$(date '+%F %T')" "$1" "$2" | tee -a "$LOG_FILE"; }

fail() {
  trap - ERR
  log ERREUR "$1"
  logger -t pg_to_dwh -p user.err -- "$1" || true
  date -Is > "$STATE_DIR/last_failure"
  exit 1
}
trap 'fail "échec ligne $LINENO : $BASH_COMMAND"' ERR

# --- Un seul envoi à la fois ---
exec 9> /run/lock/pg_to_dwh.lock
flock -n 9 || fail "un envoi est déjà en cours"

WORK=$(mktemp -d)
trap 'rm -rf -- "$WORK"' EXIT

cd "$COMPOSE_DIR"
pg() { docker compose exec -T "$PG_SERVICE" "$@"; }

# Requête ClickHouse lue sur l'entrée standard (identifiants dans curl.conf)
ch() {
  curl -sS --fail-with-body --max-time "$CH_TIMEOUT" -K "$CURL_CONF" \
    --data-binary @- "$CH_URL/?${1:-}"
}
# Identifiant ClickHouse entre backquotes
chq() { local s=${1//\\/\\\\}; s=${s//\`/\\\`}; printf '`%s`' "$s"; }

DB_CH=$(chq "$CH_DATABASE")
log INFO "Début de l'envoi vers l'entrepôt $CH_URL (base $CH_DATABASE)"

ch <<< "SELECT 1" > /dev/null || fail "ClickHouse injoignable : $CH_URL"
ch <<SQL > /dev/null
CREATE TABLE IF NOT EXISTS $DB_CH._sync_log (
  ts DateTime64(3, 'UTC') DEFAULT now64(3),
  host LowCardinality(String),
  source String,
  target String,
  rows UInt64,
  duration_s Float32
) ENGINE = MergeTree ORDER BY ts
TTL toDateTime(ts) + INTERVAL 1 YEAR
SQL

# Schémas exclus, au format SQL : 'a','b'
EXCLUDED="'pg_catalog','information_schema'"
read -ra extra_schemas <<< "$EXCLUDE_SCHEMAS"
for s in "${extra_schemas[@]}"; do EXCLUDED+=",'${s//\'/\'\'}'"; done

# --- 1. Tables et colonnes, avec la correspondance de types ---
# Une ligne par table : nom PG qualifié | nom cible | colonnes CH | SELECT PG | clé de tri
TABLES_SQL=$(cat <<SQL
WITH cols AS (
  SELECT c.oid AS relid, n.nspname, c.relname, a.attnum, a.attname, a.attnotnull,
         t.typname, a.atttypmod,
         ((a.atttypmod - 4) >> 16) & 65535 AS num_p,
         (a.atttypmod - 4) & 65535 AS num_s
  FROM pg_class c
  JOIN pg_namespace n ON n.oid = c.relnamespace
  JOIN pg_attribute a ON a.attrelid = c.oid AND a.attnum > 0 AND NOT a.attisdropped
  JOIN pg_type t ON t.oid = a.atttypid
  WHERE c.relkind IN ('r', 'p') AND NOT c.relispartition
    AND n.nspname NOT IN ($EXCLUDED) AND n.nspname NOT LIKE 'pg\_%'
), mapped AS (
  SELECT *,
    CASE
      WHEN typname = 'int2' THEN 'Int16'
      WHEN typname = 'int4' THEN 'Int32'
      WHEN typname = 'int8' THEN 'Int64'
      WHEN typname = 'float4' THEN 'Float32'
      WHEN typname = 'float8' THEN 'Float64'
      WHEN typname = 'numeric' AND atttypmod > 0 AND num_p BETWEEN 1 AND 76 AND num_s <= num_p
        THEN format('Decimal(%s, %s)', num_p, num_s)
      WHEN typname = 'numeric' THEN 'Decimal(38, 9)'
      WHEN typname = 'bool' THEN 'Bool'
      WHEN typname = 'date' THEN 'Date32'
      WHEN typname = 'timestamp' THEN 'DateTime64(6)'
      WHEN typname = 'timestamptz' THEN 'DateTime64(6, ''UTC'')'
      WHEN typname = 'uuid' THEN 'UUID'
      ELSE 'String'
    END AS ch_type,
    CASE
      WHEN typname IN ('int2', 'int4', 'int8', 'float4', 'float8', 'date', 'timestamp', 'uuid')
        THEN quote_ident(attname)
      WHEN typname = 'numeric' AND atttypmod > 0 AND num_p BETWEEN 1 AND 76 AND num_s <= num_p
        THEN quote_ident(attname)
      WHEN typname = 'numeric' THEN format('round(%I, 9)', attname)
      WHEN typname = 'bool' THEN format('%I::int', attname)
      WHEN typname = 'timestamptz' THEN format('(%I AT TIME ZONE ''UTC'')', attname)
      ELSE format('%I::text', attname)
    END AS pg_expr,
    '\`' || replace(replace(attname, '\\', '\\\\'), '\`', '\\\`') || '\`' AS ch_col
  FROM cols
), pk AS (
  SELECT i.indrelid AS relid,
         string_agg('\`' || replace(replace(a.attname, '\\', '\\\\'), '\`', '\\\`') || '\`', ', '
                    ORDER BY k.ord) AS cols
  FROM pg_index i
  CROSS JOIN LATERAL unnest(i.indkey) WITH ORDINALITY AS k(attnum, ord)
  JOIN pg_attribute a ON a.attrelid = i.indrelid AND a.attnum = k.attnum
  WHERE i.indisprimary
  GROUP BY i.indrelid
)
SELECT format('%I.%I', m.nspname, m.relname),
       current_database() || '__' || m.nspname || '__' || m.relname,
       string_agg(m.ch_col || ' ' || CASE WHEN m.attnotnull THEN m.ch_type
                                          ELSE 'Nullable(' || m.ch_type || ')' END,
                  ', ' ORDER BY m.attnum),
       string_agg(m.pg_expr, ', ' ORDER BY m.attnum),
       coalesce('(' || pk.cols || ')', 'tuple()')
FROM mapped m
LEFT JOIN pk ON pk.relid = m.relid
GROUP BY m.relid, m.nspname, m.relname, pk.cols
ORDER BY 1
SQL
)

# --- Envoi d'une table ---
sync_table() {
  local db=$1 pg_table=$2 target=$3 ch_cols=$4 pg_select=$5 order_by=$6
  local start pg_rows ch_rows tgt tmp elapsed duration
  start=${EPOCHREALTIME/./}
  tgt="$DB_CH.$(chq "$target")"
  tmp="$DB_CH.$(chq "${target}__tmp")"

  # 2. Table temporaire (rejetée si un envoi précédent a échoué)
  ch <<< "DROP TABLE IF EXISTS $tmp SYNC" > /dev/null
  ch <<< "CREATE TABLE $tmp ($ch_cols) ENGINE = MergeTree ORDER BY $order_by" > /dev/null

  # 3. Export -> ClickHouse. La 1re ligne de la sortie de psql est le nombre
  #    de lignes, lu dans la même transaction que le COPY (même instantané).
  pg psql -U "$PG_USER" -d "$db" -qAtX -v ON_ERROR_STOP=1 <<SQL |
SET TimeZone = 'UTC';
SET DateStyle = 'ISO, YMD';
SET extra_float_digits = 3;
BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY;
SELECT count(*) FROM $pg_table;
COPY (SELECT $pg_select FROM $pg_table) TO STDOUT WITH (FORMAT csv, NULL '\N');
COMMIT;
SQL
    {
      IFS= read -r count
      printf '%s\n' "$count" > "$WORK/pg_rows"
      # Lecture CSV fidèle : pas de suppression des espaces en début/fin de
      # champ, chaîne vide = '' (pas la valeur par défaut), ' = caractère normal
      { printf 'INSERT INTO %s FORMAT CSV\n' "$tmp"; cat; } \
        | ch "input_format_csv_empty_as_default=0&input_format_csv_trim_whitespaces=0&format_csv_allow_single_quotes=0" \
        > /dev/null
    }

  # 4. Contrôle du nombre de lignes
  pg_rows=$(< "$WORK/pg_rows")
  ch_rows=$(ch <<< "SELECT count() FROM $tmp")
  [[ "$pg_rows" == "$ch_rows" ]] \
    || fail "$db.$pg_table : $pg_rows lignes dans PostgreSQL, $ch_rows dans ClickHouse"

  # 5. Bascule atomique
  if [[ "$(ch <<< "EXISTS TABLE $tgt")" == 1 ]]; then
    ch <<< "EXCHANGE TABLES $tmp AND $tgt" > /dev/null
    ch <<< "DROP TABLE $tmp SYNC" > /dev/null
  else
    ch <<< "RENAME TABLE $tmp TO $tgt" > /dev/null
  fi

  # 6. Journal dans l'entrepôt
  elapsed=$(( ${EPOCHREALTIME/./} - start ))   # microsecondes
  printf -v duration '%d.%03d' $((elapsed / 1000000)) $((elapsed / 1000 % 1000))
  printf '%s\t%s\t%s\t%s\t%s\n' "$HOST_ID" "$db.$pg_table" "$target" "$ch_rows" "$duration" \
    | { printf 'INSERT INTO %s._sync_log (host, source, target, rows, duration_s) FORMAT TSV\n' "$DB_CH"; cat; } \
    | ch > /dev/null
  log INFO "$db.$pg_table -> $CH_DATABASE.$target : $ch_rows lignes ($duration s)"
}

# --- Boucle sur les bases et les tables ---
read -ra DBS <<< "$DATABASES"
(( ${#DBS[@]} > 0 )) || fail "aucune base à envoyer (variable pg_to_dwh_databases)"

total=0
for db in "${DBS[@]}"; do
  pg psql -U "$PG_USER" -d "$db" -qAtX -v ON_ERROR_STOP=1 -F $'\t' -c "$TABLES_SQL" < /dev/null \
    > "$WORK/tables.tsv" || fail "impossible de lister les tables de la base $db"
  if [[ ! -s "$WORK/tables.tsv" ]]; then
    log INFO "Base $db : aucune table à envoyer"
    continue
  fi
  while IFS=$'\t' read -r pg_table target ch_cols pg_select order_by; do
    sync_table "$db" "$pg_table" "$target" "$ch_cols" "$pg_select" "$order_by" < /dev/null
    total=$((total + 1))
  done < "$WORK/tables.tsv"
done

date -Is > "$STATE_DIR/last_success"
rm -f "$STATE_DIR/last_failure"
log INFO "Envoi terminé : $total table(s)"

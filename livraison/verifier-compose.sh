#!/usr/bin/env bash
# =============================================================================
# verifier-compose.sh : vérifie qu'un docker-compose respecte le contrat
# d'interface (voir README.md, même dossier).
#
# Usage : ./verifier-compose.sh [fichier] [service]
#   fichier : défaut bdd/docker-compose.yml (à côté de ce script)
#   service : défaut postgres
# Variables supplémentaires fournies par Ansible (postgres_env_extra) :
#   VARIABLES_SUPPLEMENTAIRES="NOM1 NOM2" ./verifier-compose.sh
#
# Code retour : 0 = conforme (des avertissements sont possibles), 1 = non conforme.
# Besoins : docker compose (v2) et jq. Le démon Docker n'est pas nécessaire.
#
# Le même script est lancé par Ansible (rôle postgres) avant chaque déploiement.
# =============================================================================
set -Eeuo pipefail

FICHIER=${1:-"$(dirname "$0")/bdd/docker-compose.yml"}
SERVICE=${2:-postgres}

erreurs=0
avert=0
erreur() { printf '  [ERREUR]    %s\n' "$*"; erreurs=$((erreurs + 1)); }
attention() { printf '  [ATTENTION] %s\n' "$*"; avert=$((avert + 1)); }
ok() { printf '  [OK]        %s\n' "$*"; }

for outil in docker jq; do
  command -v "$outil" > /dev/null || { echo "Outil manquant : $outil" >&2; exit 2; }
done
[[ -f "$FICHIER" ]] || { echo "Fichier introuvable : $FICHIER" >&2; exit 2; }

DOSSIER=$(cd "$(dirname "$FICHIER")" && pwd)
TMP=$(mktemp -d)
trap 'rm -rf -- "$TMP"' EXIT

# Valeurs témoins : si on les retrouve dans la configuration, c'est que les
# identifiants viennent bien du .env et ne sont pas écrits en dur.
T_USER=contrat_user_temoin
T_PASS=contrat_pass_temoin
T_DB=contrat_db_temoin
{
  echo "POSTGRES_USER=$T_USER"
  echo "POSTGRES_PASSWORD=$T_PASS"
  echo "POSTGRES_DB=$T_DB"
  for v in ${VARIABLES_SUPPLEMENTAIRES:-}; do echo "$v=valeur_temoin"; done
} > "$TMP/env"

echo "Contrat d'interface : $FICHIER (service « $SERVICE »)"

# --- C1. Le fichier se lit avec les seules variables fournies par Ansible ---
# Environnement vidé : une variable définie sur le poste ne doit pas masquer un oubli.
if ! env -i PATH="$PATH" HOME="${HOME:-/root}" \
    docker compose -f "$FICHIER" --env-file "$TMP/env" -p bdd config --format json \
    > "$TMP/config.json" 2> "$TMP/stderr"; then
  erreur "C1 fichier illisible par « docker compose config » :"
  sed 's/^/                /' "$TMP/stderr"
  echo "Résultat : NON CONFORME"
  exit 1
fi
manquantes=$(grep -oE 'The \\?"[A-Za-z0-9_]+\\?" variable is not set' "$TMP/stderr" \
  | sed -E 's/^The \\?"([A-Za-z0-9_]+).*/\1/' | sort -u | paste -sd' ' || true)
if [[ -n "$manquantes" ]]; then
  erreur "C1 variables non fournies par Ansible (vides au déploiement) : $manquantes"
else
  ok "C1 fichier valide, seules les variables du .env sont utilisées"
fi
while IFS= read -r l; do
  attention "compose : $l"
done < <(grep -v 'variable is not set' "$TMP/stderr" | grep -i 'warn' || true)

C="$TMP/config.json"
q() { jq -r "$@" "$C"; }

# --- C2. Le service PostgreSQL existe et démarre avec « up » ---
if [[ "$(q --arg s "$SERVICE" '.services | has($s)')" != true ]]; then
  erreur "C2 pas de service « $SERVICE » (services : $(q '.services | keys | join(", ")'))"
  echo "Résultat : NON CONFORME"
  exit 1
fi
S=".services[\"$SERVICE\"]"
if [[ "$(q "$S.profiles // [] | length")" != 0 ]]; then
  erreur "C2 le service « $SERVICE » a un « profiles » : « docker compose up -d » ne le démarrerait pas"
else
  ok "C2 service « $SERVICE » présent"
fi

# --- C3. Images uniquement, aucun fichier en dehors du compose ---
c3=0
while IFS=$'\t' read -r svc; do
  erreur "C3 le service « $svc » utilise « build » : seul docker-compose.yml est copié, livrer une image publiée"
  c3=1
done < <(q '.services | to_entries[] | select(.value.build != null) | .key')
while IFS=$'\t' read -r svc src; do
  erreur "C3 le service « $svc » monte « $src » : ce fichier n'est pas copié sur la VM"
  c3=1
done < <(q --arg d "$DOSSIER" '.services | to_entries[] | .key as $k
  | (.value.volumes // [])[] | select(.type == "bind")
  | select(.source == $d or (.source | startswith($d + "/"))) | [$k, .source] | @tsv')
while IFS=$'\t' read -r svc src; do
  attention "C3 le service « $svc » monte « $src » : ce chemin doit exister sur la VM BDD"
done < <(q --arg d "$DOSSIER" '.services | to_entries[] | .key as $k
  | (.value.volumes // [])[] | select(.type == "bind")
  | select((.source == $d or (.source | startswith($d + "/"))) | not) | [$k, .source] | @tsv')
while IFS=$'\t' read -r svc src; do
  [[ "$src" == "$DOSSIER/.env" ]] && continue
  erreur "C3 le service « $svc » lit « $src » (env_file) : ce fichier n'est pas copié sur la VM"
  c3=1
done < <(# env_file n'apparaît que dans la configuration non interpolée
  env -i PATH="$PATH" HOME="${HOME:-/root}" \
    docker compose -f "$FICHIER" --env-file "$TMP/env" -p bdd config --no-interpolate --format json 2> /dev/null \
  | jq -r '.services | to_entries[] | .key as $k | (.value.env_file // [])[] | [$k, (.path // .)] | @tsv')
while IFS= read -r f; do
  erreur "C3 configs/secrets lit « $f » : ce fichier n'est pas copié sur la VM"
  c3=1
done < <(q '[(.configs // {}), (.secrets // {})][] | to_entries[] | .value.file // empty')
image=$(q "$S.image // \"\"")
if [[ -z "$image" ]]; then
  erreur "C3 le service « $SERVICE » n'a pas d'« image »"
  c3=1
fi
(( c3 )) || ok "C3 images publiées uniquement, aucun fichier annexe"

# --- C4. Identifiants lus dans le .env, rien en dur ---
c4=0
for paire in "POSTGRES_USER:$T_USER" "POSTGRES_PASSWORD:$T_PASS" "POSTGRES_DB:$T_DB"; do
  var=${paire%%:*} attendu=${paire#*:}
  val=$(q --arg v "$var" "$S.environment[\$v] // \"\"")
  if [[ "$val" != "$attendu" ]]; then
    erreur "C4 $var doit valoir \${$var} (lu dans le .env généré par Ansible)"
    c4=1
  fi
done
if [[ -n "$(q "$S.environment.POSTGRES_PASSWORD_FILE // \"\"")" ]]; then
  erreur "C4 POSTGRES_PASSWORD_FILE interdit : utiliser POSTGRES_PASSWORD=\${POSTGRES_PASSWORD}"
  c4=1
fi
(( c4 )) || ok "C4 POSTGRES_USER / POSTGRES_PASSWORD / POSTGRES_DB viennent du .env"

# --- C5. Connexion locale sans mot de passe dans le conteneur ---
initdb_args=$(q "$S.environment.POSTGRES_INITDB_ARGS // \"\"")
if [[ "$initdb_args" =~ --auth(-local)?[=\ ] || "$initdb_args" =~ (^|\ )-A ]]; then
  erreur "C5 POSTGRES_INITDB_ARGS change l'authentification locale ($initdb_args) : sauvegardes et restauration (docker compose exec … psql) ne pourraient plus se connecter"
else
  ok "C5 authentification locale par défaut (sauvegardes possibles)"
fi

# --- C6. Données dans un volume persistant, au bon chemin ---
tag=${image##*/}; tag=${tag#*:}; [[ "$image" == *:* ]] || tag=""
nom=${image%%:*}; nom=${nom##*/}
majeure=""
[[ "$nom" == postgres && "$tag" =~ ^([0-9]+) ]] && majeure=${BASH_REMATCH[1]}
pgdata=$(q "$S.environment.PGDATA // \"\"")
if [[ -n "$pgdata" ]]; then
  donnees=$pgdata
elif [[ -n "$majeure" ]] && (( majeure >= 18 )); then
  donnees=/var/lib/postgresql/$majeure/docker
else
  donnees=/var/lib/postgresql/data
fi
montage=$(q --arg d "$donnees" "$S.volumes // [] | map(select(.type == \"volume\" or .type == \"bind\")
  | select(.target as \$t | \$d == \$t or (\$d | startswith(\$t + \"/\")))) | sort_by(.target | length) | last // empty
  | [.type, (.source // \"\"), .target] | @tsv")
if [[ -z "$montage" ]]; then
  if [[ -n "$majeure" ]] && (( majeure >= 18 )) \
     && [[ "$(q "$S.volumes // [] | map(select(.target == \"/var/lib/postgresql/data\")) | length")" != 0 ]]; then
    erreur "C6 postgres:$majeure : monter le volume sur /var/lib/postgresql (et non /var/lib/postgresql/data, refusé par l'image)"
  else
    erreur "C6 aucun volume sur le dossier des données ($donnees) : la base serait perdue à la recréation du conteneur"
  fi
else
  IFS=$'\t' read -r type source cible <<< "$montage"
  if [[ "$type" == volume && -z "$source" ]]; then
    attention "C6 volume anonyme sur $cible : préférer un volume nommé (ex. pgdata)"
  elif [[ "$type" == volume && "$(q --arg v "$source" '.volumes[$v].external // false')" == true ]]; then
    erreur "C6 volume « $source » externe : il n'existe pas sur une VM neuve (PRA), le déclarer sans « external »"
  else
    ok "C6 données persistantes ($type « $source » sur $cible)"
  fi
fi
[[ -z "$majeure" ]] && attention "C6 image « $image » : version de PostgreSQL non reconnue, chemin des données supposé $donnees"

# --- C7. Redémarrage automatique (reboot de la VM, PRA) ---
restart=$(q "$S.restart // \"no\"")
case "$restart" in
  always | unless-stopped) ok "C7 restart: $restart" ;;
  *) erreur "C7 restart: $restart : utiliser « unless-stopped » pour redémarrer après un reboot de la VM" ;;
esac

# --- C8. Port 5432 publié sur la VM (connexion de l'API) ---
if [[ "$(q "$S.network_mode // \"\"")" == host ]]; then
  erreur "C8 network_mode: host interdit : publier le port avec « ports: - \"127.0.0.1:5432:5432\" »"
else
  publie=$(q "$S.ports // [] | map(select(.target == 5432)) | first // empty
    | ((.host_ip // \"\") + \":\" + (.published // \"5432\" | tostring))")
  if [[ -z "$publie" ]]; then
    erreur "C8 le port 5432 du service « $SERVICE » n'est pas publié : l'API ne pourrait pas se connecter (ajouter « ports: - \"127.0.0.1:5432:5432\" »)"
  else
    ok "C8 port 5432 publié sur la VM (${publie#:})"
  fi
fi

# --- Recommandations (non bloquantes) ---
if [[ -z "$tag" || "$tag" == latest ]]; then
  attention "R1 image « $image » sans version : fixer la version majeure (ex. postgres:17), un changement de majeure rend le volume illisible"
fi
while IFS=$'\t' read -r svc port; do
  attention "R2 le service « $svc » publie le port $port sur toutes les interfaces : préférer 127.0.0.1:$port"
done < <(q '.services | to_entries[] | .key as $k | (.value.ports // [])[]
  | select((.host_ip // "") == "" or .host_ip == "0.0.0.0" or .host_ip == "::")
  | [$k, (.published // (.target | tostring))] | @tsv')
[[ "$(q "$S.healthcheck // {} | length")" == 0 ]] \
  && attention "R3 pas de healthcheck : Ansible ne peut pas attendre que la base soit prête"

echo
if (( erreurs > 0 )); then
  echo "Résultat : NON CONFORME ($erreurs erreur(s), $avert avertissement(s))"
  exit 1
fi
echo "Résultat : CONFORME ($avert avertissement(s))"

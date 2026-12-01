# Livraison : contrat d'interface du docker-compose PostgreSQL

Ce dossier reçoit ce que **l'équipe « livraison »** fournit : le docker-compose qui fait tourner PostgreSQL sur la VM BDD. L'équipe infra (Ansible) le déploie tel quel, sans le modifier, et branche dessus les sauvegardes, la restauration et l'envoi vers l'entrepôt de données.

Ce contrat dit **ce que le fichier doit respecter pour être déployable**. Il est vérifié automatiquement : par l'équipe livraison avant de livrer, et par Ansible avant chaque déploiement. Un fichier non conforme est refusé et ne remplace pas celui en service.

> Le fichier `bdd/docker-compose.yml` actuel est un **exemple conforme**, à remplacer par la vraie livraison.

**Version du contrat : 1.1** (1.1 : ajout de C8, port publié pour l'API) (voir [Faire évoluer le contrat](#faire-évoluer-le-contrat)).

---

## En bref : livrer en 3 étapes

```bash
# 1. Déposer le fichier
cp mon-compose.yml livraison/bdd/docker-compose.yml

# 2. Vérifier qu'il respecte le contrat (docker compose v2 et jq, pas besoin de démarrer Docker)
./livraison/verifier-compose.sh
#   → « Résultat : CONFORME » : on peut livrer
#   → « Résultat : NON CONFORME » : corriger chaque [ERREUR] (code de la règle ci-dessous)

# 3. Prévenir l'équipe infra, qui déploie
cd ansible && ansible-playbook bdd.yml
```

---

## Ce que l'infra fournit au compose

| Élément | Valeur | Remarque |
|---|---|---|
| Emplacement sur la VM | `/opt/bdd/docker-compose.yml` | **Seul ce fichier** est copié, rien d'autre du dossier |
| Nom du projet compose | `bdd` (nom du dossier) | Un volume `pgdata` devient `bdd_pgdata` sur la VM |
| Fichier `.env` (généré, à côté du compose) | `POSTGRES_USER`, `POSTGRES_PASSWORD`, `POSTGRES_DB` | Valeurs issues du vault Ansible (par défaut `app` / *secret* / `appdb`) |
| Variables supplémentaires | sur demande | L'infra les ajoute dans `postgres_env_extra` (voir [Faire évoluer le contrat](#faire-évoluer-le-contrat)) |
| Commandes lancées | `docker compose up -d`, puis `docker compose exec -T postgres …` | Voir ci-dessous |

Ce que l'infra exécute **dans** le conteneur, sans mot de passe (connexion locale) :

| Outil infra | Commandes | Quand |
|---|---|---|
| Déploiement (Ansible) | `pg_isready` | à chaque déploiement |
| Sauvegarde `pg_backup.sh` | `psql`, `pg_dump -Fc`, `pg_dumpall --globals-only`, `pg_restore --list` | chaque nuit à 02:00 |
| Restauration `pg_restore_backup.sh` | `psql`, `pg_restore` | PRA, tests de restauration |
| Entrepôt `pg_to_dwh.sh` | `psql` (`COPY … TO STDOUT`) | chaque nuit à 03:00 |

Et **depuis la VM**, par le port publié (règle C8) :

| Client | Connexion |
|---|---|
| API (conteneur en `network_mode: host`) | `127.0.0.1:<port publié>`, utilisateur `api` en lecture seule créé par Ansible, avec mot de passe |

---

## Règles obligatoires

Chaque règle porte un code, repris dans les messages du vérificateur.

| Code | Règle | Pourquoi |
|---|---|---|
| **C1** | Le fichier est valide pour `docker compose config` et n'utilise **que** les variables du `.env` (`${POSTGRES_USER}`, `${POSTGRES_PASSWORD}`, `${POSTGRES_DB}`). Toute autre variable doit être demandée à l'infra ou avoir une valeur par défaut (`${VAR:-defaut}`). | Une variable inconnue devient une **chaîne vide** sur la VM, sans erreur visible |
| **C2** | Le service PostgreSQL s'appelle **`postgres`** et n'a pas de `profiles`. | Tous les scripts font `docker compose exec postgres …`. Un service avec `profiles` n'est pas démarré par `up -d` |
| **C3** | **Uniquement des images publiées** (pas de `build`), et **aucun fichier annexe** : pas de montage `./fichier`, pas d'`env_file` (hors `.env`), pas de `configs`/`secrets` en fichier. | Seul `docker-compose.yml` est copié sur la VM. Un script d'initialisation doit être intégré à une image publiée |
| **C4** | `POSTGRES_USER: ${POSTGRES_USER}`, `POSTGRES_PASSWORD: ${POSTGRES_PASSWORD}`, `POSTGRES_DB: ${POSTGRES_DB}`. **Aucun secret écrit en dur.** Pas de `POSTGRES_PASSWORD_FILE`. | Les secrets sont chiffrés dans le vault et ne doivent jamais apparaître dans le dépôt. `POSTGRES_USER` reste superutilisateur (comportement de l'image officielle), nécessaire pour `pg_dumpall` et la restauration |
| **C5** | Pas de `POSTGRES_INITDB_ARGS` qui modifie l'authentification (`--auth`, `--auth-local`, `-A`). | Les scripts se connectent **sans mot de passe** par le socket local du conteneur. Le réseau, lui, peut exiger un mot de passe (`POSTGRES_HOST_AUTH_METHOD`) |
| **C6** | Les données sont dans un **volume nommé**, non `external`, monté sur le bon chemin : `/var/lib/postgresql/data` jusqu'à `postgres:17`, **`/var/lib/postgresql`** à partir de `postgres:18`. | Sinon la base est perdue à la recréation du conteneur. Un volume `external` n'existe pas sur une VM neuve, et la reconstruction du PRA échouerait |
| **C7** | `restart: unless-stopped` (ou `always`) sur le service `postgres`. | La base doit redémarrer seule après un reboot de la VM |
| **C8** | Le port **5432** du conteneur est **publié sur la VM** (`ports:`), pas de `network_mode: host`. | L'API tourne sur la VM et se connecte par ce port. Ansible lit le port publié et le donne à l'API : `"127.0.0.1:5432:5432"` ou un autre port de la VM conviennent |

## Recommandations (avertissements, non bloquantes)

| Code | Recommandation | Pourquoi |
|---|---|---|
| **R1** | Fixer la version majeure de l'image (`postgres:17`, pas `postgres` ni `latest`). | Une nouvelle version majeure ne sait pas lire le volume de la précédente : la base ne démarre plus |
| **R2** | Publier le port (C8) sur `127.0.0.1` uniquement (`"127.0.0.1:5432:5432"`). | L'API, sur la même VM, y accède ; la base n'est pas exposée sur le réseau. Si un client est sur une autre machine, en parler à l'infra (pare-feu) |
| **R3** | Un `healthcheck` avec `pg_isready`. | Ansible attend que la base soit prête avant de lancer la première sauvegarde |

Autorisé sans accord préalable : ajouter d'autres services (ex. un outil d'administration) s'ils respectent C1 et C3, changer la configuration de PostgreSQL par `command: postgres -c …`, ajouter des limites de ressources.

---

## Exemple conforme

```yaml
services:
  postgres:
    image: postgres:17                        # R1 : version majeure fixée
    restart: unless-stopped                   # C7
    environment:                              # C4 : uniquement les variables du .env
      POSTGRES_USER: ${POSTGRES_USER:?POSTGRES_USER manquant}
      POSTGRES_PASSWORD: ${POSTGRES_PASSWORD:?POSTGRES_PASSWORD manquant}
      POSTGRES_DB: ${POSTGRES_DB:?POSTGRES_DB manquant}
    volumes:
      - pgdata:/var/lib/postgresql/data       # C6 (postgres:18 et plus : /var/lib/postgresql)
    ports:
      - "127.0.0.1:5432:5432"                 # C8 + R2 : publié, sur 127.0.0.1
    healthcheck:                              # R3
      test: ["CMD-SHELL", "pg_isready -U $${POSTGRES_USER} -d $${POSTGRES_DB}"]
      interval: 10s
      timeout: 5s
      retries: 5

volumes:
  pgdata:                                     # C6 : volume nommé, pas « external »
```

## Erreurs fréquentes

| Message du vérificateur | Correction |
|---|---|
| `C1 variables non fournies par Ansible : X` | Remplacer `${X}` par une valeur fixe ou `${X:-defaut}`, ou demander à l'infra d'ajouter `X` |
| `C3 … monte « …/init.sql »` | Construire une image qui contient le script (`COPY init.sql /docker-entrypoint-initdb.d/`), la publier, et l'utiliser dans `image:` |
| `C4 POSTGRES_PASSWORD doit valoir ${POSTGRES_PASSWORD}` | Retirer le mot de passe écrit en dur |
| `C6 postgres:18 : monter le volume sur /var/lib/postgresql` | Changer la cible du volume (nouveauté de l'image officielle 18) |
| `C8 le port 5432 … n'est pas publié` | Ajouter `ports: ["127.0.0.1:5432:5432"]` au service `postgres` |

---

## Côté infra : ce qui se passe au déploiement

`ansible-playbook bdd.yml` (rôle `postgres`) :

1. copie le fichier livré sur la VM sous `/opt/bdd/docker-compose.livre.yml` ;
2. lance **le même** `verifier-compose.sh` dessus ;
3. **non conforme** : le playbook s'arrête et affiche les erreurs. Le compose en service, la base et les sauvegardes ne sont pas touchés ;
4. **conforme** : le fichier remplace `/opt/bdd/docker-compose.yml`, le `.env` est généré, `docker compose up -d` applique les changements, puis Ansible attend `pg_isready` ;
5. Ansible crée (ou remet à jour) l'utilisateur `api` en lecture seule et **teste la connexion de l'API** depuis la VM, par le port publié, avec son mot de passe.

> ⚠️ **Changement de version majeure** (ex. 17 → 18) : la base ne démarre pas sur l'ancien volume. Le passage se prépare avec l'infra : sauvegarde, nouveau volume, restauration avec `pg_restore_backup.sh` (procédure du PRA).

> Les variables `POSTGRES_*` ne sont lues qu'à la **création** de la base (premier démarrage sur un volume vide). Changer le mot de passe dans le vault ne change pas celui d'une base existante.

## Faire évoluer le contrat

Toute demande qui sort du contrat (nouvelle variable, autre nom de service, fichier annexe, port exposé sur le réseau) passe par **l'équipe infra** (ticket dans le backlog), car elle touche les sauvegardes et le PRA. Une fois acceptée :

- **nouvelle variable** : l'infra l'ajoute dans `postgres_env_extra` (`ansible/inventory/group_vars/bdd.yml`) ;
- **autre nom de service** : l'infra change `postgres_service` ;
- **changement de règle** : `README.md` et `verifier-compose.sh` sont modifiés ensemble, et la version du contrat augmente.

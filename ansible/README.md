# Ansible : PostgreSQL conteneurisé, sauvegardes S3 et entrepôt de données

Ce projet déploie, sur **2 VMs Debian 13** joignables en SSH par clé :

| VM | Rôles Ansible | Résultat |
|---|---|---|
| **vm-s3** | `common`, `docker`, `garage`, `clickhouse` | Serveur S3 [Garage](https://garagehq.deuxfleurs.fr/) en conteneur, bucket `pg-backups`, 2 clés d'accès, rétention GFS ; entrepôt analytique [ClickHouse](https://clickhouse.com/) (base `dwh`) |
| **vm-bdd** | `common`, `docker`, `postgres`, `pg_backup`, `pg_to_dwh`, `api` | PostgreSQL via le docker-compose livré (`../livraison/`), dump chaque nuit par cron, envoi vers le S3, scripts de restauration ; envoi des tables vers l'entrepôt chaque nuit |

Documentation projet (PRA, MCO, parties prenantes) : [../documentation/](../documentation/README.md).

---

## Sommaire

1. [Arborescence](#arborescence)
2. [Prérequis](#prérequis)
3. [Installation pas à pas](#installation-pas-à-pas)
4. [Vérifier le déploiement](#vérifier-le-déploiement)
5. [Fonctionnement des sauvegardes](#fonctionnement-des-sauvegardes)
6. [Entrepôt de données (ClickHouse)](#entrepôt-de-données-clickhouse)
7. [Opérations courantes](#opérations-courantes)
8. [Restauration](#restauration)
9. [Variables principales](#variables-principales)
10. [Dépannage](#dépannage)

---

## Arborescence

```
agile/
├── ansible/                         ← ce projet
│   ├── ansible.cfg
│   ├── requirements.yml             collections Ansible nécessaires
│   ├── bootstrap.yml                VM neuve sans sudo : installe python3 + sudo (une fois, via su)
│   ├── site.yml                     déploie tout (s3.yml puis bdd.yml)
│   ├── s3.yml                       VM S3 uniquement
│   ├── bdd.yml                      VM BDD uniquement
│   ├── inventory/
│   │   ├── hosts.yml                IPs des VMs + clé SSH de chaque VM
│   │   └── group_vars/
│   │       ├── all/main.yml         variables communes (bucket, rétention…)
│   │       ├── all/vault.yml        secrets chiffrés (généré à l'étape 3)
│   │       ├── bdd.yml              variables de la VM BDD
│   │       └── s3.yml               variables de la VM S3
│   ├── scripts/generer-secrets.sh   génère et chiffre vault.yml
│   └── roles/
│       ├── common/                  paquets de base, fuseau horaire, SSH par clé uniquement
│       ├── docker/                  Docker Engine + Compose (dépôt officiel Docker)
│       ├── garage/                  S3 : conteneur, bucket, clés, rétention
│       ├── clickhouse/              entrepôt analytique : conteneur, utilisateurs, base dwh
│       ├── postgres/                déploie le compose livré + .env
│       ├── pg_backup/               script de dump, cron, restauration, logrotate
│       └── pg_to_dwh/               envoi nocturne des tables PostgreSQL vers ClickHouse
└── livraison/                       ← déposé par l'équipe « livraison »
    ├── README.md                    contrat d'interface du compose (règles C1 à C8)
    ├── verifier-compose.sh          vérifie le contrat (lancé aussi par Ansible)
    └── bdd/docker-compose.yml       compose PostgreSQL livré
```

---

## Prérequis

**Poste admin** (celui qui lance Ansible, ex. WSL ou Linux) :
- `ansible-core` 2.16 ou plus récent, `ssh`, `openssl` ;
- les collections Ansible :
  ```bash
  cd ansible
  ansible-galaxy collection install -r requirements.yml
  ```

**VMs** :
- 2 VMs **Debian 13 (trixie)** avec accès Internet (paquets apt, images Docker) ;
- un utilisateur avec `sudo` (par défaut `debian`, modifiable dans `inventory/hosts.yml`) ;
- la VM BDD doit joindre la VM S3 sur les **ports TCP 3900** (API S3) et **8123** (HTTP ClickHouse) ;
- la VM S3 doit avoir au moins **4 Go de RAM** (ClickHouse est limité à la moitié de la RAM).

---

## Installation pas à pas

### Étape 1 : clés SSH (une par VM)

Les 2 clés ont déjà été générées sur le poste admin :

| Clé privée | Clé publique | VM |
|---|---|---|
| `~/.ssh/cesi_vm_bdd` | `~/.ssh/cesi_vm_bdd.pub` | vm-bdd |
| `~/.ssh/cesi_vm_s3` | `~/.ssh/cesi_vm_s3.pub` | vm-s3 |

Pour les recréer (sur un autre poste par exemple) :

```bash
ssh-keygen -t ed25519 -a 100 -f ~/.ssh/cesi_vm_bdd -C "ansible@vm-bdd"
ssh-keygen -t ed25519 -a 100 -f ~/.ssh/cesi_vm_s3  -C "ansible@vm-s3"
```

**Déposer chaque clé publique sur SA VM** (le mot de passe de l'utilisateur est demandé une dernière fois) :

```bash
ssh-copy-id -i ~/.ssh/cesi_vm_bdd.pub debian@<IP_VM_BDD>
ssh-copy-id -i ~/.ssh/cesi_vm_s3.pub  debian@<IP_VM_S3>
```

> Sans `ssh-copy-id` (par exemple depuis la console de l'hyperviseur), sur la VM :
> ```bash
> mkdir -p ~/.ssh && chmod 700 ~/.ssh
> echo "<contenu du fichier .pub>" >> ~/.ssh/authorized_keys
> chmod 600 ~/.ssh/authorized_keys
> ```

**Tester la connexion et sudo :**

```bash
ssh -i ~/.ssh/cesi_vm_bdd debian@<IP_VM_BDD> 'sudo -v && echo OK'
ssh -i ~/.ssh/cesi_vm_s3  debian@<IP_VM_S3>  'sudo -v && echo OK'
```

> ⚠️ Le rôle `common` **désactive la connexion SSH par mot de passe**. Vérifie que la connexion par clé fonctionne **avant** de lancer le playbook.
>
> Si `sudo` n'est pas installé sur la VM (installation Debian avec un mot de passe root), Ansible s'en charge, une seule fois, avec le mot de passe **root** de la VM :
> ```bash
> ansible-playbook bootstrap.yml --ask-become-pass            # les 2 VMs
> ansible-playbook bootstrap.yml --ask-become-pass -l vm-s3   # une seule VM
> ```
> Il installe `python3` et `sudo` et ajoute l'utilisateur au groupe `sudo` (sans effet sur une VM déjà prête).

**Pour travailler directement sur les VMs**, ajoute dans `~/.ssh/config` :

```
Host vm-bdd
    HostName <IP_VM_BDD>
    User debian
    IdentityFile ~/.ssh/cesi_vm_bdd

Host vm-s3
    HostName <IP_VM_S3>
    User debian
    IdentityFile ~/.ssh/cesi_vm_s3
```

Ensuite, `ssh vm-bdd` ou `ssh vm-s3` suffit.

### Étape 2 : inventaire

Dans [inventory/hosts.yml](inventory/hosts.yml), remplacer les IPs (`ansible_host`) et, si besoin, l'utilisateur (`ansible_user`).

### Étape 3 : secrets (Ansible Vault)

```bash
./scripts/generer-secrets.sh
```

Le script génère des valeurs aléatoires dans `inventory/group_vars/all/vault.yml`, puis le chiffre. Un **mot de passe de vault** est demandé : conserve-le hors du dépôt (gestionnaire de mots de passe). Sans lui, pas de reconstruction possible (voir le PRA).

| Secret | Usage |
|---|---|
| `vault_postgres_password` | Mot de passe de l'utilisateur PostgreSQL `app` (superutilisateur) |
| `vault_postgres_api_password` | Mot de passe de l'utilisateur PostgreSQL `api` (lecture seule, utilisé par l'API) |
| `vault_garage_rpc_secret`, `vault_garage_admin_token` | Configuration interne de Garage |
| `vault_s3_backup_key_id` / `_secret_key` | Clé S3 de la VM BDD (lecture et écriture des dumps) |
| `vault_s3_admin_key_id` / `_secret_key` | Clé S3 « owner » qui ne sert qu'à poser la rétention |
| `vault_dwh_etl_password` | Mot de passe ClickHouse de l'utilisateur `etl` (envoi depuis la VM BDD) |
| `vault_dwh_analyst_password` | Mot de passe ClickHouse de l'utilisateur `analyste` (lecture seule) |

> Vault créé avant l'ajout de l'entrepôt ou de l'utilisateur API : ajouter les secrets manquants (`vault_dwh_*`, `vault_postgres_api_password`) avec `ansible-vault edit inventory/group_vars/all/vault.yml` (valeurs : `openssl rand -hex 16`).

Consulter ou modifier : `ansible-vault view|edit inventory/group_vars/all/vault.yml`.

> Pour ne pas retaper le mot de passe à chaque fois : `echo 'mon-mot-de-passe' > .vault_pass && chmod 600 .vault_pass`, puis décommenter `vault_password_file` dans `ansible.cfg`. Le fichier `.vault_pass` est ignoré par Git.

### Étape 4 : livraison du docker-compose

Vérifier que l'équipe « livraison » a déposé `../livraison/bdd/docker-compose.yml` en respectant le [contrat d'interface](../livraison/README.md). En attendant, un compose d'exemple est fourni.

Pour le vérifier sans rien déployer (docker compose v2 et jq suffisent) : `../livraison/verifier-compose.sh`. Ansible relance ce même contrôle à l'étape 5 et **refuse** un fichier non conforme, sans toucher au compose déjà en service.

### Étape 5 : déploiement

```bash
cd ansible
ansible all -m ping --ask-vault-pass           # test de connexion aux 2 VMs
ansible-playbook site.yml --ask-vault-pass     # déploie tout
```

`site.yml` déploie d'abord la VM S3, puis la VM BDD : le bucket doit exister avant la première sauvegarde. Pour une seule VM : `ansible-playbook s3.yml …` ou `ansible-playbook bdd.yml …`.

Ajouter `-K` si `sudo` demande un mot de passe sur les VMs.

À la fin du déploiement de la VM BDD, **une première sauvegarde est lancée** pour valider toute la chaîne (dump, envoi S3, vérification). Si elle échoue, le playbook échoue.

Le playbook est **idempotent** : on peut le relancer autant de fois que nécessaire.

---

## Vérifier le déploiement

Sur la **VM BDD** (`ssh vm-bdd`) :

```bash
sudo docker compose --project-directory /opt/bdd ps   # PostgreSQL « healthy »
cat /etc/cron.d/pg_backup                     # tâche planifiée à 02:00
sudo cat /var/lib/pg_backup/last_success      # date de la dernière sauvegarde réussie
sudo tail /var/log/pg_backup.log              # journal des sauvegardes
sudo pg_restore_backup.sh list                # sauvegardes présentes dans le S3
cat /etc/cron.d/pg_to_dwh                     # envoi vers l'entrepôt planifié à 03:00
sudo cat /var/lib/pg_to_dwh/last_success      # date du dernier envoi réussi
sudo tail /var/log/pg_to_dwh.log              # journal des envois (lignes par table)
```

Sur la **VM S3** (`ssh vm-s3`) :

```bash
sudo docker ps                                     # conteneur garage « healthy »
sudo docker exec garage /garage bucket info pg-backups
sudo docker exec clickhouse clickhouse-client -q "SHOW TABLES FROM dwh"   # tables de l'entrepôt
```

### Connexion de l'API à PostgreSQL

Le rôle `postgres` prépare tout ce qu'il faut à l'API, à chaque déploiement :

1. il lit le port publié par le compose livré (`docker compose port postgres 5432`, règle C8 du contrat) ;
2. il crée l'utilisateur **`api`**, en **lecture seule** : `SELECT` sur les tables du schéma `public`, y compris celles créées plus tard par `app`. Il remet aussi son mot de passe (vault) et ses droits ;
3. il **teste la connexion comme l'API** : depuis la VM, par le port publié, avec l'utilisateur `api` et son mot de passe. Si le test échoue, le déploiement échoue.

Paramètres pour l'équipe API (affichés à la fin du rôle `postgres`) :

| Paramètre | Valeur |
|---|---|
| Hôte / port | `127.0.0.1` / port publié par le compose (`5432` dans l'exemple), **depuis la VM BDD** |
| Base | `appdb` (`postgres_db`) |
| Utilisateur | `api` (`postgres_api_user`) |
| Mot de passe | `vault_postgres_api_password` : `ansible-vault view inventory/group_vars/all/vault.yml` |

Le rôle `api` reçoit ces valeurs directement (`DB_DSN` de son docker-compose). L'API ne se connecte **jamais** avec `app`, le superutilisateur.

Tester à la main depuis la VM BDD :

```bash
sudo docker run --rm -it --network host postgres:17 psql -h 127.0.0.1 -p 5432 -U api -d appdb -c '\dt'
```

Besoin d'écrire, ou d'un autre schéma : changer `postgres_api_schemas`, ou demander un utilisateur dédié (ticket au backlog).

---

## Fonctionnement des sauvegardes

Chaque nuit à 02:00, le cron lance `/usr/local/sbin/pg_backup.sh` sur la VM BDD :

1. **Dump** de chaque base (`pg_dump -Fc`, format compressé) et des rôles (`pg_dumpall --globals-only`), exécutés **dans** le conteneur via `docker compose exec` ;
2. **Vérification** de chaque dump (`pg_restore --list`), puis calcul des empreintes `SHA256SUMS` ;
3. **Envoi** dans le S3 sous `daily/` ; le dimanche, copie aussi sous `weekly/` et le 1er du mois sous `monthly/` (copie côté serveur, sans renvoyer les données) ;
4. **Contrôle** : la taille de chaque fichier dans le S3 est comparée à celle du fichier local ;
5. **Purge locale** des copies de plus de 3 jours dans `/var/backups/postgres`.

En cas d'erreur, le script s'arrête, écrit `ERREUR` dans `/var/log/pg_backup.log` et dans syslog, et crée `/var/lib/pg_backup/last_failure`. Un verrou empêche deux sauvegardes simultanées.

Organisation du bucket (horodatage en UTC) :

```
pg-backups/
├── daily/vm-bdd/20261130T010000Z/
│   ├── appdb.dump
│   ├── postgres.dump
│   ├── globals.sql.gz
│   └── SHA256SUMS
├── weekly/vm-bdd/…
└── monthly/vm-bdd/…
```

### Rétention GFS (grand-père / père / fils)

| Niveau | Alimenté | Conservé dans le S3 | Variable |
|---|---|---|---|
| `daily/` | chaque nuit | 7 jours | `backup_retention_daily: 7` |
| `weekly/` | le dimanche | 4 semaines (28 j) | `backup_retention_weekly: 4` |
| `monthly/` | le 1er du mois | 12 mois (372 j) | `backup_retention_monthly: 12` |
| local VM BDD | chaque nuit | 3 jours | `pg_backup_local_retention_days: 3` |

La suppression dans le S3 est faite **par Garage lui-même**, avec des règles de cycle de vie S3 (une règle d'expiration par préfixe) posées par le rôle `garage`. Le script de sauvegarde ne supprime rien dans le S3.

La clé de la VM BDD n'a pas le droit `owner` : **elle ne peut pas modifier la rétention**. Seule la clé admin, utilisée par Ansible depuis la VM S3, le peut.

Pour changer la rétention : modifier `backup_retention_*` dans [inventory/group_vars/all/main.yml](inventory/group_vars/all/main.yml), puis `ansible-playbook s3.yml --ask-vault-pass`.

---

## Entrepôt de données (ClickHouse)

Les tables de PostgreSQL sont copiées chaque nuit dans **ClickHouse**, une base orientée colonnes faite pour l'analyse (agrégations sur des millions de lignes). Les requêtes d'analyse ne chargent donc pas la base de production.

```
VM BDD                                          VM S3
PostgreSQL ── COPY (CSV) ──► pg_to_dwh.sh ──HTTP :8123──► ClickHouse, base « dwh »
           (cron 03:00, après la sauvegarde)
```

### Fonctionnement

Chaque nuit à 03:00, le cron lance `/usr/local/sbin/pg_to_dwh.sh` sur la VM BDD. Pour **chaque table** des bases listées dans `pg_to_dwh_databases` (par défaut `appdb`) :

1. les colonnes sont lues dans le catalogue PostgreSQL et converties en types ClickHouse (voir ci-dessous) ; la clé primaire devient la clé de tri ;
2. une table `<cible>__tmp` est créée dans ClickHouse ;
3. les données sont exportées (`COPY … CSV`) et envoyées **directement** à ClickHouse par HTTP, sans fichier intermédiaire. Le nombre de lignes est compté dans la **même transaction** (même instantané) ;
4. **contrôle** : le nombre de lignes dans ClickHouse doit être égal à celui de PostgreSQL ;
5. **bascule atomique** (`EXCHANGE TABLES`) : les analystes voient l'ancienne version de la table jusqu'à la dernière seconde, jamais une table à moitié chargée ;
6. une ligne est ajoutée dans la table de suivi `dwh._sync_log` (table, lignes, durée ; conservée 1 an).

C'est un **snapshot complet** : chaque table est rechargée en entier, ce qui gère sans effort les suppressions et les changements de schéma. En cas d'erreur, le script s'arrête, écrit `ERREUR` dans `/var/log/pg_to_dwh.log` et dans syslog, crée `/var/lib/pg_to_dwh/last_failure`, et **l'entrepôt garde la version de la veille**.

Nom des tables dans l'entrepôt : `dwh.<base>__<schéma>__<table>`, par exemple `dwh.appdb__public__clients`.

| Type PostgreSQL | Type ClickHouse |
|---|---|
| `smallint`, `integer`, `bigint` | `Int16`, `Int32`, `Int64` |
| `real`, `double precision` | `Float32`, `Float64` |
| `numeric(p,s)` / `numeric` | `Decimal(p,s)` / `Decimal(38,9)` (arrondi à 9 décimales) |
| `boolean` | `Bool` |
| `date` | `Date32` |
| `timestamp` / `timestamptz` | `DateTime64(6)` / `DateTime64(6, 'UTC')` |
| `uuid` | `UUID` |
| tout le reste (`text`, `varchar`, `json`, tableaux, enums…) | `String` |

Une colonne qui accepte `NULL` devient `Nullable(…)`. Les textes sont copiés à l'identique (espaces en début et fin conservés).

### Utilisateurs

| Utilisateur | Droits | Depuis |
|---|---|---|
| `etl` | tout sur la base `dwh` | VM BDD uniquement (`clickhouse_etl_networks`) |
| `analyste` | lecture seule sur `dwh` (profil `analyse`, `readonly=2` : les outils peuvent régler leur session) | partout (`clickhouse_analyst_networks`) |
| `default` | administrateur, sans mot de passe | l'intérieur du conteneur uniquement |

### Interroger l'entrepôt

Depuis la VM S3 :

```bash
sudo docker exec -it clickhouse clickhouse-client      # client interactif (administrateur)
```

Depuis n'importe quel poste, par HTTP (mot de passe : `ansible-vault view inventory/group_vars/all/vault.yml`) :

```bash
echo "SELECT target, rows, ts FROM dwh._sync_log ORDER BY ts DESC LIMIT 10 FORMAT PrettyCompact" \
  | curl -s -u analyste:<mot_de_passe> --data-binary @- http://<IP_VM_S3>:8123/
```

Outils graphiques (DBeaver, Metabase, Grafana, Superset…) : pilote **ClickHouse**, hôte `<IP_VM_S3>`, port `8123` (HTTP), base `dwh`, utilisateur `analyste`.

### Limites

- Snapshot complet : la durée de l'envoi grandit avec le volume. Au-delà de quelques millions de lignes par table, passer à un chargement incrémental (colonne `updated_at`) ou à la réplication (`MaterializedPostgreSQL`, Debezium).
- Une table supprimée dans PostgreSQL reste dans l'entrepôt : la supprimer à la main (`DROP TABLE dwh.…`).
- Les dates hors de la plage 1900-2299 et les valeurs `infinity` / `NaN` ne sont pas acceptées par ClickHouse : l'envoi échoue et le signale dans le journal.
- L'entrepôt n'est pas sauvegardé : il se reconstruit entièrement à partir de PostgreSQL (`sudo pg_to_dwh.sh`).
- Le port 8123 est en HTTP non chiffré, comme le port S3 (voir [Sécurité](#sécurité--points-dattention)).

---

## Opérations courantes

| Besoin | Commande |
|---|---|
| Sauvegarde manuelle | VM BDD : `sudo pg_backup.sh` |
| Sauvegarde manuelle copiée aussi en hebdo et en mensuel | VM BDD : `sudo pg_backup.sh weekly monthly` |
| Lancer une sauvegarde depuis le poste admin | `ansible bdd -b -a /usr/local/sbin/pg_backup.sh --ask-vault-pass` |
| Changer l'heure de sauvegarde | `pg_backup_cron_hour` / `_minute` dans `group_vars/bdd.yml`, puis `ansible-playbook bdd.yml` |
| Nouvelle livraison du compose | déposer le fichier dans `livraison/bdd/`, puis `ansible-playbook bdd.yml` |
| Mettre à jour Garage | changer `garage_image` (rôle `garage`), puis `ansible-playbook s3.yml` |
| Envoi manuel vers l'entrepôt | VM BDD : `sudo pg_to_dwh.sh` |
| Envoyer une autre base, ou ignorer un schéma | `pg_to_dwh_databases` / `pg_to_dwh_exclude_schemas` dans `group_vars/bdd.yml`, puis `ansible-playbook bdd.yml` |
| Mettre à jour ClickHouse | changer `clickhouse_image` (rôle `clickhouse`), puis `ansible-playbook s3.yml` |
| Mises à jour système | VM : `sudo apt update && sudo apt upgrade` |

---

## Restauration

Toutes les commandes se lancent sur la **VM BDD**. Les sauvegardes sont désignées par `<niveau>/<horodatage>`, par exemple `daily/20261130T010000Z`.

**1. Lister les sauvegardes disponibles**

```bash
sudo pg_restore_backup.sh list            # tous les niveaux
sudo pg_restore_backup.sh list weekly     # un seul niveau
```

**2. Restaurer dans une base à part (recommandé)**

```bash
sudo pg_restore_backup.sh restore daily/20261130T010000Z appdb
```

Le script télécharge la sauvegarde, vérifie les empreintes SHA256 et restaure dans une **nouvelle base `appdb_restore`** : la base de production n'est pas touchée. On peut ensuite vérifier les données :

```bash
sudo docker compose --project-directory /opt/bdd exec postgres psql -U app -d appdb_restore
```

**3. Écraser la base de production** (après vérification)

```bash
sudo pg_restore_backup.sh restore daily/20261130T010000Z appdb appdb   # demande de taper OUI
```

> Arrêter d'abord l'API (ou toute application connectée à la base) pour éviter les verrous pendant la restauration.

**4. Reconstruction complète (VM BDD perdue)**

```bash
# poste admin : nouvelle VM, clé SSH déposée, IP mise à jour dans l'inventaire
ansible-playbook bdd.yml --ask-vault-pass

# VM BDD
sudo pg_restore_backup.sh list
sudo pg_restore_backup.sh restore-globals daily/<horodatage>      # rôles PostgreSQL
sudo pg_restore_backup.sh restore daily/<horodatage> appdb appdb  # données
```

Le déploiement lance une première sauvegarde (de la base encore vide) : elle est rangée dans un nouveau dossier horodaté et ne remplace aucune sauvegarde existante.

**Télécharger seulement** (pour une restauration manuelle) : `sudo pg_restore_backup.sh fetch daily/<horodatage>`, qui télécharge dans `/var/backups/postgres/restore/<horodatage>/`.

---

## Variables principales

| Variable | Défaut | Où | Rôle |
|---|---|---|---|
| `ansible_host` | `192.168.56.10` / `.11` | `inventory/hosts.yml` | IP des VMs |
| `ansible_ssh_private_key_file` | `~/.ssh/cesi_vm_*` | `inventory/hosts.yml` | Clé SSH de chaque VM |
| `s3_bucket` | `pg-backups` | `group_vars/all/main.yml` | Nom du bucket |
| `s3_endpoint_url` | `http://<IP vm-s3>:3900` | `group_vars/all/main.yml` | Adresse du S3 vue par la VM BDD |
| `backup_retention_daily` / `_weekly` / `_monthly` | `7` / `4` / `12` | `group_vars/all/main.yml` | Rétention GFS |
| `postgres_user` / `postgres_db` | `app` / `appdb` | `group_vars/bdd.yml` | Utilisateur et base créés au 1er démarrage |
| `pg_backup_cron_hour` / `_minute` | `2` / `0` | `group_vars/bdd.yml` | Heure de la sauvegarde |
| `garage_capacity` | `20G` | `group_vars/s3.yml` | Espace réservé au S3 |
| `postgres_service` | `postgres` | `roles/postgres/defaults` | Nom du service dans le compose livré |
| `postgres_api_user` / `postgres_api_schemas` | `api` / `[public]` | `roles/postgres/defaults` | Utilisateur de l'API (lecture seule) et schémas lisibles. `postgres_api_user: ""` = pas d'utilisateur API |
| `pg_backup_databases` | `[]` (toutes) | `roles/pg_backup/defaults` | Bases à sauvegarder |
| `pg_backup_local_retention_days` | `3` | `roles/pg_backup/defaults` | Copies locales |
| `pg_backup_weekly_day` / `pg_backup_monthly_day` | `7` / `1` | `roles/pg_backup/defaults` | Jour de la sauvegarde hebdo (7 = dimanche) / mensuelle |
| `garage_image` | `dxflrs/garage:v2.6.0` | `roles/garage/defaults` | Version de Garage |
| `dwh_database` / `dwh_http_port` | `dwh` / `8123` | `group_vars/all/main.yml` | Base et port de l'entrepôt ClickHouse |
| `clickhouse_image` | `clickhouse/clickhouse-server:25.8` | `roles/clickhouse/defaults` | Version de ClickHouse (LTS) |
| `clickhouse_max_ram_ratio` | `0.5` | `roles/clickhouse/defaults` | Part de la RAM de la VM S3 utilisable par ClickHouse |
| `clickhouse_etl_networks` | IP de vm-bdd | `roles/clickhouse/defaults` | Adresses autorisées pour l'utilisateur `etl` |
| `pg_to_dwh_databases` | `[appdb]` | `roles/pg_to_dwh/defaults` | Bases envoyées dans l'entrepôt |
| `pg_to_dwh_exclude_schemas` | `[]` | `roles/pg_to_dwh/defaults` | Schémas ignorés |
| `pg_to_dwh_cron_hour` / `_minute` | `3` / `0` | `roles/pg_to_dwh/defaults` | Heure de l'envoi vers l'entrepôt |

---

## Dépannage

| Symptôme | Cause probable / solution |
|---|---|
| `Permission denied (publickey)` | Clé non déposée sur la VM, ou mauvaise clé dans `hosts.yml` (étape 1) |
| `Missing sudo password` | Ajouter `-K` à la commande `ansible-playbook` |
| `Attempting to decrypt but no vault secrets found` | Ajouter `--ask-vault-pass` (ou configurer `.vault_pass`) |
| `docker-compose introuvable : …/livraison/bdd/docker-compose.yml` | La livraison n'a pas été déposée (étape 4) |
| `Le docker-compose livré ne respecte pas le contrat` | Lire les lignes `[ERREUR] Cx …` affichées juste avant : chaque code renvoie à une règle de [livraison/README.md](../livraison/README.md). À corriger par l'équipe livraison (`livraison/verifier-compose.sh`) ; rien n'a été modifié sur la VM |
| `C2 pas de service « postgres »` | Le service a un autre nom : le renommer, ou (après accord) définir `postgres_service` dans `group_vars/bdd.yml` |
| `C1 variables non fournies par Ansible : X` | Le compose attend une variable de plus : l'ajouter dans `postgres_env_extra` (`group_vars/bdd.yml`) |
| `'vault_postgres_api_password' is undefined` | Vault créé avant l'ajout de l'utilisateur API : ajouter ce secret (étape 3) |
| Tâche « Vérifier que PostgreSQL répond sur la VM » en échec | Le port publié n'écoute pas : `sudo docker compose --project-directory /opt/bdd ps` et `… logs postgres` |
| Tâche « Vérifier la connexion de l'API » en échec | Mot de passe `api` refusé ou `pg_hba.conf` personnalisé qui bloque les connexions TCP : relancer le playbook (le mot de passe est remis), sinon voir les logs PostgreSQL |
| Tâche « Vérifier l'accès au bucket S3 » en échec | VM S3 éteinte, `s3.yml` pas encore lancé, ou port 3900 bloqué entre les VMs |
| Sauvegarde en échec la nuit | `grep ERREUR /var/log/pg_backup.log` sur la VM BDD, puis voir [mco.md](../documentation/mco.md) |
| `'vault_dwh_etl_password' is undefined` | Vault créé avant l'ajout de l'entrepôt : ajouter les secrets `vault_dwh_*` (étape 3) |
| Tâche « Vérifier l'accès à l'entrepôt » en échec | `s3.yml` pas encore relancé, port 8123 bloqué, ou la VM BDD arrive sur la VM S3 avec une autre IP que celle de l'inventaire (NAT) : la mettre dans `clickhouse_etl_networks` |
| `Authentication failed` / `is not allowed to connect from address` dans le journal de l'envoi | Même cause : mot de passe ou IP source de la VM BDD non autorisés côté ClickHouse |
| Envoi vers l'entrepôt en échec | `grep ERREUR /var/log/pg_to_dwh.log` sur la VM BDD : le message donne la table et l'erreur ClickHouse. Corriger, puis `sudo pg_to_dwh.sh` |
| Mot de passe PostgreSQL changé dans le vault mais pas pris en compte | Normal : PostgreSQL ne lit `POSTGRES_PASSWORD` qu'à la création de la base. Le changer avec `ALTER USER app PASSWORD '…'` |

### Sécurité : points d'attention

- Les ports S3 (3900) et ClickHouse (8123) sont en HTTP sur le réseau des VMs. Les échanges sont signés par les clés S3, mais ne sont pas chiffrés. Pistes : pare-feu limité à l'IP de la VM BDD, ou reverse proxy TLS.
- Les dumps ne sont pas chiffrés au repos (voir les limites dans le [PRA](../documentation/pra.md)).

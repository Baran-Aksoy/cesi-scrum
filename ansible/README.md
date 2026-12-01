# Ansible : PostgreSQL conteneurisé et sauvegardes S3

Ce projet déploie, sur **2 VMs Debian 13** joignables en SSH par clé :

| VM | Rôles Ansible | Résultat |
|---|---|---|
| **vm-s3** | `common`, `docker`, `garage` | Serveur S3 [Garage](https://garagehq.deuxfleurs.fr/) en conteneur, bucket `pg-backups`, 2 clés d'accès, rétention GFS |
| **vm-bdd** | `common`, `docker`, `postgres`, `pg_backup` | PostgreSQL via le docker-compose livré (`../livraison/`), dump chaque nuit par cron, envoi vers le S3, scripts de restauration |

Documentation projet (PRA, MCO, parties prenantes) : [../documentation/](../documentation/README.md).

---

## Sommaire

1. [Arborescence](#arborescence)
2. [Prérequis](#prérequis)
3. [Installation pas à pas](#installation-pas-à-pas)
4. [Vérifier le déploiement](#vérifier-le-déploiement)
5. [Fonctionnement des sauvegardes](#fonctionnement-des-sauvegardes)
6. [Opérations courantes](#opérations-courantes)
7. [Restauration](#restauration)
8. [Variables principales](#variables-principales)
9. [Dépannage](#dépannage)

---

## Arborescence

```
agile/
├── ansible/                         ← ce projet
│   ├── ansible.cfg
│   ├── requirements.yml             collections Ansible nécessaires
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
│       ├── postgres/                déploie le compose livré + .env
│       └── pg_backup/               script de dump, cron, restauration, logrotate
└── livraison/                       ← déposé par l'équipe « livraison »
    └── bdd/docker-compose.yml       compose PostgreSQL (voir livraison/README.md)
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
- la VM BDD doit joindre la VM S3 sur le **port TCP 3900** (API S3).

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
> Si `sudo` n'est pas installé sur la VM (installation Debian avec un mot de passe root) :
> `su -c 'apt install -y sudo && usermod -aG sudo debian'`, puis se reconnecter.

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
| `vault_postgres_password` | Mot de passe de l'utilisateur PostgreSQL `app` |
| `vault_garage_rpc_secret`, `vault_garage_admin_token` | Configuration interne de Garage |
| `vault_s3_backup_key_id` / `_secret_key` | Clé S3 de la VM BDD (lecture et écriture des dumps) |
| `vault_s3_admin_key_id` / `_secret_key` | Clé S3 « owner » qui ne sert qu'à poser la rétention |

Consulter ou modifier : `ansible-vault view|edit inventory/group_vars/all/vault.yml`.

> Pour ne pas retaper le mot de passe à chaque fois : `echo 'mon-mot-de-passe' > .vault_pass && chmod 600 .vault_pass`, puis décommenter `vault_password_file` dans `ansible.cfg`. Le fichier `.vault_pass` est ignoré par Git.

### Étape 4 : livraison du docker-compose

Vérifier que l'équipe « livraison » a déposé `../livraison/bdd/docker-compose.yml` en respectant le [contrat d'interface](../livraison/README.md). En attendant, un compose d'exemple est fourni.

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
```

Sur la **VM S3** (`ssh vm-s3`) :

```bash
sudo docker ps                                     # conteneur garage « healthy »
sudo docker exec garage /garage bucket info pg-backups
```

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

## Opérations courantes

| Besoin | Commande |
|---|---|
| Sauvegarde manuelle | VM BDD : `sudo pg_backup.sh` |
| Sauvegarde manuelle copiée aussi en hebdo et en mensuel | VM BDD : `sudo pg_backup.sh weekly monthly` |
| Lancer une sauvegarde depuis le poste admin | `ansible bdd -b -a /usr/local/sbin/pg_backup.sh --ask-vault-pass` |
| Changer l'heure de sauvegarde | `pg_backup_cron_hour` / `_minute` dans `group_vars/bdd.yml`, puis `ansible-playbook bdd.yml` |
| Nouvelle livraison du compose | déposer le fichier dans `livraison/bdd/`, puis `ansible-playbook bdd.yml` |
| Mettre à jour Garage | changer `garage_image` (rôle `garage`), puis `ansible-playbook s3.yml` |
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
| `pg_backup_databases` | `[]` (toutes) | `roles/pg_backup/defaults` | Bases à sauvegarder |
| `pg_backup_local_retention_days` | `3` | `roles/pg_backup/defaults` | Copies locales |
| `pg_backup_weekly_day` / `pg_backup_monthly_day` | `7` / `1` | `roles/pg_backup/defaults` | Jour de la sauvegarde hebdo (7 = dimanche) / mensuelle |
| `garage_image` | `dxflrs/garage:v2.6.0` | `roles/garage/defaults` | Version de Garage |

---

## Dépannage

| Symptôme | Cause probable / solution |
|---|---|
| `Permission denied (publickey)` | Clé non déposée sur la VM, ou mauvaise clé dans `hosts.yml` (étape 1) |
| `Missing sudo password` | Ajouter `-K` à la commande `ansible-playbook` |
| `Attempting to decrypt but no vault secrets found` | Ajouter `--ask-vault-pass` (ou configurer `.vault_pass`) |
| `docker-compose introuvable : …/livraison/bdd/docker-compose.yml` | La livraison n'a pas été déposée (étape 4) |
| `Le compose livré ne contient pas de service « postgres »` | Le service a un autre nom : définir `postgres_service` dans `group_vars/bdd.yml` |
| Tâche « Vérifier l'accès au bucket S3 » en échec | VM S3 éteinte, `s3.yml` pas encore lancé, ou port 3900 bloqué entre les VMs |
| Sauvegarde en échec la nuit | `grep ERREUR /var/log/pg_backup.log` sur la VM BDD, puis voir [mco.md](../documentation/mco.md) |
| Mot de passe PostgreSQL changé dans le vault mais pas pris en compte | Normal : PostgreSQL ne lit `POSTGRES_PASSWORD` qu'à la création de la base. Le changer avec `ALTER USER app PASSWORD '…'` |

### Sécurité : points d'attention

- Le port S3 (3900) est en HTTP sur le réseau des VMs. Les échanges sont signés par les clés S3, mais ne sont pas chiffrés. Pistes : pare-feu limité à l'IP de la VM BDD, ou reverse proxy TLS.
- Les dumps ne sont pas chiffrés au repos (voir les limites dans le [PRA](../documentation/pra.md)).

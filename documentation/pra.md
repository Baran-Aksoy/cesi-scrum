# Plan de reprise d'activité (PRA)

## 1. Périmètre

| Élément | Où | Criticité |
|---|---|---|
| Base PostgreSQL (données) | VM BDD, conteneur Docker | Critique |
| Sauvegardes | VM S3 (Garage) + copie locale 3 jours sur la VM BDD | Critique |
| Code d'infrastructure (Ansible) | Dépôt Git du projet | Important |
| Secrets (`vault.yml` + mot de passe du vault) | Dépôt Git (chiffré) + mot de passe conservé hors dépôt | Critique |

## 2. Objectifs

| Indicateur | Cible | Justification |
|---|---|---|
| **RPO / PDMA** (perte de données maximale admissible) | 24 h | Une sauvegarde par nuit (02:00) |
| **RTO / DMIA** (durée maximale d'interruption admissible) | 4 h | Le temps de recréer une VM, de lancer Ansible et de restaurer |

## 3. Dispositif de sauvegarde

- **Quoi** : chaque base au format `pg_dump -Fc`, les rôles PostgreSQL (`globals.sql.gz`) et un fichier `SHA256SUMS`.
- **Quand** : tous les jours à 02:00 (cron sur la VM BDD).
- **Où** : bucket S3 `pg-backups` sur la VM S3, plus une copie locale de 3 jours dans `/var/backups/postgres`.
- **Contrôles** : chaque dump est relu (`pg_restore --list`) et la taille de chaque fichier envoyé est comparée à celle du fichier local.
- **Rétention (GFS)** : la purge est faite par le S3 lui-même (règles de cycle de vie).

| Niveau | Alimenté | Conservé |
|---|---|---|
| `daily/` | chaque nuit | 7 jours |
| `weekly/` | le dimanche | 4 semaines |
| `monthly/` | le 1er du mois | 12 mois |

## 4. Scénarios et procédures

Toutes les commandes sont détaillées dans [../ansible/README.md](../ansible/README.md#restauration).

### S1 : base corrompue ou données supprimées par erreur

1. Lister les sauvegardes : `sudo pg_restore_backup.sh list`
2. Restaurer dans une base de test : `sudo pg_restore_backup.sh restore daily/<horodatage> <base>`, qui crée `<base>_restore`
3. Vérifier les données, puis restaurer sur la vraie base : `sudo pg_restore_backup.sh restore daily/<horodatage> <base> <base>` (confirmation demandée)

### S2 : perte de la VM BDD

1. Recréer une VM Debian 13 et y déposer la clé SSH BDD (`ssh-copy-id`)
2. Mettre à jour l'IP dans `ansible/inventory/hosts.yml`
3. `ansible-playbook bdd.yml` : Docker, PostgreSQL et le cron sont réinstallés
4. Restaurer les rôles puis chaque base (voir README Ansible, « Reconstruction complète »)

### S3 : perte de la VM S3

1. Recréer la VM, déposer la clé SSH S3, mettre à jour l'IP dans l'inventaire
2. `ansible-playbook site.yml` : Garage est recréé avec les **mêmes** clés d'accès (issues du vault), donc la VM BDD n'a rien à changer
3. Relancer une sauvegarde tout de suite : `sudo pg_backup.sh`
4. ⚠️ L'historique S3 est perdu. Il reste les 3 derniers jours en local sur la VM BDD.

### S4 : perte des 2 VMs

Rejouer S3 puis S2. ⚠️ **Sans copie hors site, les données sont perdues** : c'est un risque accepté dans le cadre du projet (voir § 7).

### S5 : clé SSH compromise

1. Générer une nouvelle clé (`ssh-keygen`, voir README Ansible)
2. La déposer sur la VM, puis supprimer l'ancienne ligne de `~/.ssh/authorized_keys`
3. Mettre à jour `ansible_ssh_private_key_file` dans l'inventaire si le nom change

## 5. Qui fait quoi pendant un incident

| Action | Responsable |
|---|---|
| Déclarer l'incident, décider de lancer le PRA | Product Owner |
| Exécuter les procédures | Developers (équipe projet) |
| Vérifier les données restaurées | Équipe applicative (API) |
| Communiquer l'avancement | Scrum Master |

## 6. Tests du PRA

Une fois par mois (ou à chaque sprint), on joue le scénario S1 sur une base de test et on note le résultat :

| Date | Scénario | Sauvegarde utilisée | Durée | Résultat | Testeur |
|---|---|---|---|---|---|
| | S1 | | | | |

## 7. Limites connues

- Les 2 VMs sont sur la même infrastructure : pas de copie **hors site**. Amélioration possible : répliquer le bucket vers un second S3 externe.
- Le RPO est de 24 h. Pour faire mieux, il faudrait l'archivage continu des WAL (pgBackRest, WAL-G).
- Les sauvegardes ne sont pas chiffrées au repos. Amélioration possible : chiffrer les dumps avec `age` ou `gpg` avant l'envoi.

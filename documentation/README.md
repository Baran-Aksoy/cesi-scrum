# Plateforme data : documentation projet

Projet CESI (module Agile). On déploie une plateforme data sur **2 VMs Debian 13** :
- **VM BDD** : PostgreSQL en conteneur (docker-compose livré par une autre équipe) et sauvegarde automatique toutes les nuits ;
- **VM S3** : stockage objet S3 (Garage) qui reçoit les sauvegardes et applique la rétention.

Tout est automatisé avec Ansible (voir [../ansible/README.md](../ansible/README.md)).

## Product Goal

> **Maintenir la plateforme data en condition opérationnelle (MCO) et garantir la reprise d'activité (PRA) en cas d'incident.**

Le Product Goal est atteint quand :
1. la plateforme se (re)déploie de façon reproductible, en une commande Ansible ;
2. une sauvegarde de la base part automatiquement chaque nuit sur une autre VM ;
3. les sauvegardes sont conservées selon une rétention connue (7 jours, 4 semaines, 12 mois) ;
4. la restauration est documentée **et testée**.

## Sommaire

| Document | Contenu |
|---|---|
| [backlog.md](backlog.md) | Sprints, user stories, story points, Definition of Done |
| [parties-prenantes.md](parties-prenantes.md) | Users, influencers, providers, gouvernance interne et externe |
| [pra.md](pra.md) | Plan de reprise d'activité : objectifs, scénarios, procédures, tests |
| [mco.md](mco.md) | Maintien en condition opérationnelle : vérifications et routines |
| [../ansible/README.md](../ansible/README.md) | Documentation d'installation technique (Ansible) |
| [../livraison/README.md](../livraison/README.md) | Contrat avec l'équipe qui livre le docker-compose PostgreSQL |

## Architecture

```
            Poste admin (Ansible)
             │ clé SSH BDD      │ clé SSH S3
             ▼                  ▼
┌─────────────────────────┐   ┌───────────────────────────┐
│ VM BDD (Debian 13)      │   │ VM S3 (Debian 13)         │
│                         │   │                           │
│  PostgreSQL (compose    │   │  Garage (S3)              │
│  livré par l'équipe)    │   │  bucket « pg-backups »    │
│        │ pg_dump        │   │   ├─ daily/   (7 jours)   │
│        ▼                │   │   ├─ weekly/  (4 semaines)│
│  cron 02:00 ─► dumps ───┼──►│   └─ monthly/ (12 mois)   │
│  /var/backups (3 jours) │S3 │  purge auto (cycle de vie)│
└─────────────────────────┘   └───────────────────────────┘
```

# Parties prenantes

Product Goal : **maintenir la plateforme data en condition opérationnelle (MCO) et garantir la reprise d'activité (PRA).**

## Users (utilisateurs)

Ceux qui utilisent la plateforme ou ses sauvegardes au quotidien.

| Partie prenante | Ce qu'elle attend |
|---|---|
| Équipe applicative (API) | Une base PostgreSQL disponible et des données intactes |
| Équipe data / analystes | Accéder aux données de façon fiable |
| Équipe d'exploitation (nous) | Des sauvegardes automatiques, une restauration simple et documentée |

## Influencers (influenceurs)

Ceux qui ne décident pas, mais orientent les choix.

| Partie prenante | Influence |
|---|---|
| Formateur / tuteur CESI | Oriente les choix techniques et méthodologiques, fait des retours en revue de sprint |
| Référent sécurité (RSSI) | Recommandations : clés SSH, secrets chiffrés (Ansible Vault), accès minimum |
| Utilisateurs finaux de l'API | Leurs besoins (disponibilité, perte de données tolérée) fixent le RTO et le RPO |

## Providers (fournisseurs)

Ceux qui fournissent un composant dont on dépend.

| Partie prenante | Ce qu'elle fournit |
|---|---|
| Équipe « livraison » | Le docker-compose PostgreSQL (dossier [../livraison/](../livraison/)) |
| Hébergeur des VMs (CESI ou hyperviseur local) | Les 2 VMs Debian 13, le réseau entre elles |
| Debian | Système d'exploitation, paquets (cron, awscli…) |
| Docker Inc. | Docker Engine et Docker Compose (dépôt apt officiel) |
| PostgreSQL Global Development Group | Le moteur de base de données (image officielle) |
| Deuxfleurs (Garage) | Le serveur de stockage S3 |

## Governance (gouvernance)

### Interne

| Partie prenante | Rôle |
|---|---|
| Product Owner | Porte le Product Goal, priorise le backlog, accepte les incréments |
| Scrum Master | Fait respecter le cadre Scrum, lève les obstacles |
| Developers (équipe projet) | Réalisent les incréments : Ansible, sauvegardes, documentation |
| Équipe « livraison » | Respecte le contrat d'interface du docker-compose |

### Externe

| Partie prenante | Rôle |
|---|---|
| CESI (pédagogie, jury) | Fixe le calendrier, les livrables attendus et évalue le projet |
| RGPD / CNIL | Si la base contient des données personnelles : durée de conservation des sauvegardes limitée et justifiée (12 mois max ici) |
| Licences open source | Respect des licences : PostgreSQL License, AGPLv3 (Garage), Apache 2.0 (Docker, AWS CLI) |

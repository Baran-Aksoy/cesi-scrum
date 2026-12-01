# Backlog et sprints

**Product Goal** : maintenir la plateforme data en condition opérationnelle (MCO) et garantir la reprise d'activité (PRA).

## Organisation

- **Sprints** d'une semaine : planning (début), daily (15 min), review + rétro (fin)
- **Rôles** : Product Owner `<nom>`, Scrum Master `<nom>`, Developers `<noms>`
- **Story points** (suite de Fibonacci) :

| Points | Signification |
|---|---|
| 1 | Trivial, moins d'une heure |
| 2 | Simple, connu |
| 3 | Un peu de travail, peu d'inconnues |
| 5 | Gros morceau ou une inconnue technique |
| 8 | Trop gros : à découper |

**Definition of Done** : la story est terminée quand :
1. le code est dans le dépôt (Ansible, scripts) ;
2. il a été testé (ansible-lint OK + exécution réussie) ;
3. la documentation est à jour ;
4. le PO l'a validée en revue de sprint.

Statuts : ✅ fait · 🔄 en cours · ⬜ à faire

---

## Sprint 1 : cadrage et socle (11 pts)

**Objectif** : l'équipe est organisée et les VMs sont administrables par Ansible.

| ID | User story | Critères d'acceptation | Pts | Statut |
|---|---|---|---|---|
| US01 | En tant que Scrum Master, je veux un projet Jira avec toute l'équipe invitée, afin de suivre le backlog | Projet Jira Scrum créé, membres invités, backlog saisi | 1 | ⬜ |
| US02 | En tant que PO, je veux identifier les parties prenantes et le Product Goal, afin d'aligner l'équipe | `parties-prenantes.md` et Product Goal rédigés | 2 | ✅ |
| US03 | En tant qu'admin, je veux 2 VMs Debian 13 accessibles par clé SSH (une clé par VM), afin de les administrer de façon sécurisée | Connexion par clé OK sur les 2 VMs, utilisateur avec sudo | 3 | 🔄 VM S3 créée (sudo et réseau à corriger), VM BDD à créer |
| US04 | En tant qu'admin, je veux qu'Ansible installe les dépendances (paquets, Docker), afin de ne rien faire à la main | Rôles `common` + `docker` OK, relance sans changement ; `bootstrap.yml` installe `python3` et `sudo` sur une VM neuve (aucune commande à taper sur la VM) | 5 | ✅ |

## Sprint 2 : base de données et stockage S3 (14 pts)

**Objectif** : PostgreSQL et le stockage S3 sont déployés automatiquement.

| ID | User story | Critères d'acceptation | Pts | Statut |
|---|---|---|---|---|
| US05 | En tant qu'équipe « livraison », je veux un contrat d'interface pour le docker-compose, afin de livrer un fichier compatible | `livraison/README.md` décrit les règles (C1 à C8 : service, variables, images, volume, redémarrage, port publié) ; `livraison/verifier-compose.sh` les contrôle, et Ansible refuse un compose non conforme sans toucher à celui en service | 2 | ✅ |
| US06 | En tant qu'équipe API, je veux PostgreSQL déployé en conteneur à partir du compose livré, afin d'y connecter l'API | `ansible-playbook bdd.yml` démarre PostgreSQL, qui répond à `pg_isready` ; un utilisateur `api` en lecture seule est créé et la connexion de l'API est testée depuis la VM (port publié + mot de passe) | 5 | ✅ |
| US07 | En tant qu'admin, je veux un stockage S3 sur la VM S3, afin de garder les sauvegardes hors de la VM BDD | Garage démarré, bucket `pg-backups` créé, clés d'accès en place | 5 | ✅ |
| US08 | En tant que référent sécurité, je veux que les secrets soient chiffrés, afin qu'aucun mot de passe ne soit lisible dans le dépôt | `vault.yml` chiffré avec Ansible Vault | 2 | ✅ |

## Sprint 3 : sauvegardes et rétention (16 pts)

**Objectif** : la base est sauvegardée chaque nuit dans le S3 et peut être restaurée.

| ID | User story | Critères d'acceptation | Pts | Statut |
|---|---|---|---|---|
| US09 | En tant qu'admin, je veux un dump automatique chaque nuit, afin de perdre au maximum 24 h de données | Cron à 02:00, dump de chaque base + des rôles | 5 | ✅ |
| US10 | En tant qu'admin, je veux envoyer les dumps dans le S3 et vérifier qu'ils sont intacts, afin d'être sûr de pouvoir les utiliser | Dumps dans le S3, contrôle SHA256 et taille, erreur écrite dans le log | 3 | ✅ |
| US11 | En tant que PO, je veux une rétention automatique (7 jours / 4 semaines / 12 mois), afin de maîtriser l'espace disque et la durée de conservation | Règles de cycle de vie posées sur le bucket, copies locales purgées après 3 jours | 3 | ✅ |
| US12 | En tant qu'admin, je veux restaurer une base depuis le S3 en une commande, afin de reprendre l'activité rapidement | `pg_restore_backup.sh restore` restaure dans une base de test, sans toucher à la production | 5 | ✅ |

## Sprint 4 : PRA, MCO et recette (13 pts)

**Objectif** : la plateforme tourne sur les vraies VMs et le PRA est testé.

| ID | User story | Critères d'acceptation | Pts | Statut |
|---|---|---|---|---|
| US13 | En tant que PO, je veux un PRA (RTO, RPO, scénarios de sinistre), afin de savoir quoi faire en cas d'incident | `pra.md` rédigé et relu par l'équipe | 3 | ✅ |
| US14 | En tant qu'admin, je veux des routines de MCO, afin de détecter un problème avant qu'il devienne grave | `mco.md` : vérifications quotidiennes, hebdomadaires et mensuelles | 2 | ✅ |
| US15 | En tant que nouveau membre de l'équipe, je veux une documentation d'installation, afin de déployer seul | `ansible/README.md` suivi de bout en bout par quelqu'un d'autre | 3 | ✅ |
| US16 | En tant que PO, je veux le déploiement sur les vraies VMs et un test de restauration, afin de valider le Product Goal | `site.yml` OK sur les 2 VMs, scénario S1 du PRA joué et noté dans le journal de tests | 5 | ⬜ |

---

## Suivi

| Sprint | Points prévus | Points faits |
|---|---|---|
| Sprint 1 | 11 | 7 |
| Sprint 2 | 14 | 14 |
| Sprint 3 | 16 | 16 |
| Sprint 4 | 13 | 8 |
| **Total** | **54** | **45** |

Il reste US01 (Jira), US03 (VMs) et US16 (déploiement réel et recette).

# Livraison : docker-compose PostgreSQL

Ce dossier reçoit ce que **l'équipe « livraison »** fournit. Ansible ne modifie pas ces fichiers : il les copie tels quels sur la VM BDD (`/opt/bdd/docker-compose.yml`) puis lance `docker compose up -d`.

Le fichier `bdd/docker-compose.yml` actuel est un **exemple**, à remplacer par la vraie livraison.

## Contrat d'interface (à respecter par l'équipe qui livre)

| Règle | Pourquoi |
|---|---|
| Fichier déposé ici : `livraison/bdd/docker-compose.yml` | Ansible le cherche à cet endroit (variable `postgres_compose_src`) |
| Le service PostgreSQL s'appelle `postgres` | Le script de sauvegarde fait `docker compose exec postgres …` (sinon, adapter `postgres_service`) |
| Identifiants lus dans `${POSTGRES_USER}`, `${POSTGRES_PASSWORD}`, `${POSTGRES_DB}` | Ansible génère un fichier `.env` à côté du compose à partir du vault : **aucun secret en dur dans le compose** |
| L'utilisateur `POSTGRES_USER` est superutilisateur (comportement par défaut de l'image officielle) | Il faut ce droit pour `pg_dumpall --globals-only` et pour la restauration |
| Les données sont dans un volume persistant | Un `docker compose down` ou une mise à jour ne doit pas effacer la base |
| Le conteneur contient `pg_dump`, `pg_restore` et `psql` | C'est le cas de l'image officielle `postgres` |
| Port publié sur `127.0.0.1` uniquement (recommandé) | La base n'est pas exposée sur le réseau |

## Après une nouvelle livraison

```bash
cd ansible
ansible-playbook bdd.yml
```

# Maintien en condition opérationnelle (MCO)

## Routines

| Fréquence | Action | Commande (sur la VM indiquée) |
|---|---|---|
| Chaque jour | Vérifier que la sauvegarde de la nuit est OK | VM BDD : `sudo cat /var/lib/pg_backup/last_success` et `sudo tail /var/log/pg_backup.log` |
| Chaque semaine | Vérifier l'espace disque | les 2 VMs : `df -h /` |
| Chaque semaine | Vérifier le contenu du S3 | VM BDD : `sudo pg_restore_backup.sh list` |
| Chaque mois | Test de restauration (PRA, scénario S1) | VM BDD : `sudo pg_restore_backup.sh restore …` |
| Chaque mois | Mises à jour système | VM : `sudo apt update && sudo apt upgrade` |
| Selon besoin | Mettre à jour Garage ou PostgreSQL | changer la version (variable ou compose livré), puis relancer `ansible-playbook site.yml` |

Vérification rapide des 2 VMs depuis le poste admin :

```bash
cd ansible
ansible bdd -b -a "cat /var/lib/pg_backup/last_success"
ansible all -b -a "docker ps"
```

## Indicateurs suivis

- Date de la dernière sauvegarde réussie (doit dater de moins de 24 h)
- Nombre d'échecs de sauvegarde dans le mois (`sudo grep ERREUR /var/log/pg_backup.log`)
- Durée du dernier test de restauration (à comparer au RTO de 4 h)

## En cas d'échec de sauvegarde

1. Lire l'erreur : `sudo grep ERREUR /var/log/pg_backup.log | tail`
2. Causes fréquentes :
   - le conteneur PostgreSQL est arrêté : `sudo docker compose --project-directory /opt/bdd ps` ;
   - le S3 est injoignable : vérifier que la VM S3 tourne et que `sudo docker ps` y affiche `garage` ;
   - le disque est plein : `df -h`.
3. Corriger, puis relancer à la main : `sudo pg_backup.sh`

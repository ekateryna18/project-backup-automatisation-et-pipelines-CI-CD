# Projet Backup MongoDB — TP1

Projet implémentant un système de sauvegarde modulaire pour une base de données MongoDB tournant dans Docker.

---

## Structure du projet

```
.
├── docker-compose.yml        # Stack Docker de base (dev)
├── docker-compose.prod.yml   # Surcharges production (port fermé, limites de ressources)
├── .env                      # Config active — générée par switch-env.sh, ne pas éditer manuellement
├── .env.dev                  # Paramètres développement
├── .env.prod                 # Paramètres production
├── .env.example              # Modèle — peut être commité sur Git
├── switch-env.sh             # Bascule entre les environnements dev et prod
└── backup-iot.sh             # Script principal de sauvegarde
```

---

## Ce qui a été mis en place

### Installation Docker

MongoDB 7.0 (LTS) tourne entièrement en local dans Docker — aucun compte MongoDB Atlas ou cloud nécessaire. Les données sont persistées dans un volume Docker nommé (`mongo_data`) et survivent aux redémarrages du conteneur.

Deux fichiers Compose sont utilisés ensemble en production :
- `docker-compose.yml` — config de base, expose le port 27017 pour les outils de développement locaux
- `docker-compose.prod.yml` — ajouté par-dessus en prod, ferme le port vers l'extérieur et ajoute des limites mémoire/CPU

### Gestion des environnements

Les identifiants et paramètres ne sont jamais dans le code — ils viennent des fichiers `.env` :

| Variable | Rôle |
|---|---|
| `MONGO_USER` / `MONGO_PASS` | Identifiants de la base de données |
| `MONGO_DB` | Nom de la base de données |
| `MONGO_HOST` | Nom du conteneur (utilisé par le script de backup) |
| `BACKUP_RETENTION_DAYS` | Durée de conservation des sauvegardes (7 en dev, 90 en prod) |
| `BACKUP_FREQUENCY` | Expression cron pour les sauvegardes planifiées |
| `NOTIFICATION_WEBHOOK` | URL webhook Slack (vide en dev, actif en prod) |

**Important :** MongoDB verrouille le mot de passe du `.env` au premier démarrage. Si le mot de passe est modifié ensuite, il faut effacer le volume et redémarrer :
```bash
docker compose down -v
./switch-env.sh dev
```

### Basculer entre les environnements

```bash
chmod +x switch-env.sh backup-iot.sh
./switch-env.sh dev    # copie .env.dev → .env, démarre la stack de base
./switch-env.sh prod   # copie .env.prod → .env, démarre base + surcharges prod
```

---

## Script de sauvegarde

`backup-iot.sh` sauvegarde MongoDB avec `mongodump --archive --gzip`, ce qui produit un seul fichier compressé.

### Fonctionnement

1. Charge le fichier `.env` automatiquement au démarrage
2. Vérifie que le conteneur cible (`MONGO_HOST`) est bien en cours d'exécution
3. Exécute `mongodump` à l'intérieur du conteneur via une URI de connexion (plus fiable que les flags séparés pour l'authentification)
4. Copie l'archive vers `~/backups/<conteneur>_<horodatage>/` sur la machine hôte
5. Génère un fichier `backup_info.txt` avec les métadonnées de la sauvegarde
6. Supprime les sauvegardes plus anciennes que `BACKUP_RETENTION_DAYS`
7. Envoie une notification Slack si `NOTIFICATION_WEBHOOK` est renseigné (prod uniquement)

### Correction de l'authentification

MongoDB 7 exige que la source d'authentification soit spécifiée explicitement. Le script utilise :
```
mongodb://user:pass@127.0.0.1:27017/?authSource=admin
```
`authSource=admin` indique à MongoDB de chercher l'utilisateur dans la base `admin`, là où Docker le crée via `MONGO_INITDB_ROOT_USERNAME`.

### Lancer une sauvegarde

```bash
chmod +x backup-iot.sh
./backup-iot.sh
```

### Vérifier la sauvegarde

```bash
ls ~/backups/
cat ~/backups/*/backup_info.txt
mongorestore --archive=~/backups/*/mongo_backup.archive --gzip --dryRun
```

---

## Démarrage rapide

```bash
# 1. Entrer dans le dossier du projet
cd votre-projet/

# 2. Donner les permissions d'exécution
chmod +x switch-env.sh backup-iot.sh

# 3. Démarrer MongoDB en mode dev
./switch-env.sh dev

# 4. Vérifier que le conteneur tourne
docker ps

# 5. Se connecter et vérifier la base
docker exec -it mongo mongosh -u admin -p changeme123 --authenticationDatabase admin
# Dans mongosh :
# use myprojectdb
# db.devices.find()

# 6. Lancer une sauvegarde
./backup-iot.sh

#check sum in /backups/mongo_2026-02-17_13-12-22
sha256sum -c checksums.sha256
```

---

## Sécurité

- Seul `.env.example` est commité sur Git — il ne contient aucun identifiant réel
- En production, le port 27017 de MongoDB n'est pas exposé à la machine hôte (défini dans `docker-compose.prod.yml`)
- Remplacer `changeme123` par un mot de passe fort dans `.env.prod` avant tout déploiement réel


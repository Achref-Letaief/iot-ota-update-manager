## Partie client : conception et implémentation

**Objectif.** Le client simule un objet connecté capable de se mettre à jour de façon sûre :
il ne remplace son firmware que s'il est plus récent *et* intègre.

**Choix techniques.**
- *Bash + curl + jq* : outils standard d'un système Linux embarqué, faciles à auditer.
- *Intégrité par SHA256* : le hash du manifeste est comparé à celui du fichier téléchargé ;
  un fichier corrompu ou altéré est rejeté avant toute installation.
- *Installation sûre* : téléchargement dans un répertoire temporaire, copie puis renommage
  atomique, sauvegarde de l'ancienne version et retour arrière si le démarrage échoue.
- *Robustesse* : `set -euo pipefail`, timeouts réseau, validation du manifeste (format de la
  version, du hash, du nom de fichier contre les `../`), nettoyage par `trap`.
- *Flotte* : un script, plusieurs appareils via `DEVICE_ID` ; le CSV partagé est protégé par
  `flock` pour éviter des lignes mélangées lors d'exécutions simultanées.
- *Planification* : unité systemd modèle `ota-client@.timer` (une instance par appareil) ou cron.

**Scénarios validés (19 vérifications automatiques).** nouvelle version, déjà à jour, firmware
corrompu, fichier absent, serveur arrêté, rollback, exécution parallèle de 4 appareils.

**Limites et pistes.** Le hash garantit l'intégrité mais pas l'authenticité : un attaquant qui
contrôle le serveur peut publier un faux manifeste. La signature du manifeste (OpenSSL, côté
serveur) et HTTPS sont la suite logique.

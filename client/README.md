# Client OTA (partie CLIENT)

Simule des objets connectés (`device01`, `device02`...) qui interrogent le serveur Nginx,
téléchargent un firmware plus récent, vérifient son SHA256, l'installent ou le rejettent,
et consignent le résultat dans `/var/iot/fleet_status.csv`.

## Prérequis (Kali)
```bash
sudo apt update && sudo apt install -y curl jq coreutils util-linux
sudo mkdir -p /var/iot && sudo chown "$USER" /var/iot
sudo install -m 755 client_ota.sh /usr/local/bin/client_ota.sh
```

## Utilisation
```bash
# Initialiser des appareils de la flotte
for d in device01 device02 device03; do mkdir -p /var/iot/$d; echo 1.0.0 > /var/iot/$d/version.txt; done

client_ota.sh -s http://<SERVER_IP> device01      # un appareil
SERVER_URL=http://<SERVER_IP> client_ota.sh -d device02
cat /var/iot/fleet_status.csv
```

| Code | Signification |
|------|---------------|
| 0 | mise à jour réussie ou déjà à jour |
| 1 | serveur injoignable / téléchargement échoué (ou arguments invalides) |
| 2 | hash SHA256 invalide (firmware rejeté), ou échec du démarrage + rollback |

## Fonctionnement
1. `curl` récupère `manifest.json`, `jq` en extrait `version`, `file`, `sha256`.
2. Comparaison avec `/var/iot/<id>/version.txt` (`sort -V`) : rien à faire si pas plus récent.
3. Téléchargement dans un dossier temporaire (`mktemp -d`, supprimé à la sortie).
4. `sha256sum` : le hash calculé doit égaler celui du manifeste, sinon le fichier est supprimé.
5. Installation : l'ancien firmware est gardé (`previous.bin`), le nouveau est copié puis renommé
   (atomique), `version.txt` est mis à jour ; en cas d'échec du « boot check », rollback.
6. Une ligne est ajoutée au CSV (verrou `flock` : plusieurs appareils peuvent tourner en parallèle).

## Planification
**Cron** (`crontab -e`) : `*/5 * * * * SERVER_URL=http://<SERVER_IP> /usr/local/bin/client_ota.sh device01 >> /var/log/ota-device01.log 2>&1`

**systemd timer** (une unité modèle pour tous les appareils) :
```bash
echo 'SERVER_URL=http://<SERVER_IP>' | sudo tee /etc/default/ota-client
sudo cp systemd/ota-client@.* /etc/systemd/system/ && sudo systemctl daemon-reload
sudo systemctl enable --now ota-client@device01.timer ota-client@device02.timer
systemctl list-timers 'ota-client@*' ; journalctl -u ota-client@device01 -n 20
```

## Tests
```bash
./tests/test_client.sh        # faux serveur Python, ne touche pas à /var/iot
```
Tests manuels contre le vrai serveur :
```bash
# Firmware corrompu (côté serveur, après publish.sh) -> code 2, HASH_MISMATCH
echo X | sudo tee -a /var/www/firmware/firmware_v1.2.0.bin >/dev/null
# Serveur injoignable -> code 1, SERVER_UNREACHABLE
sudo systemctl stop nginx          # puis : sudo systemctl start nginx
# Déjà à jour : relancer deux fois le client
# Rollback (démo) : OTA_SIMULATE_BOOT_FAIL=1 client_ota.sh device01
```

## Preuves de test

| Scénario | Capture |
|---|---|
| Tests automatiques (19 vérifications) | ![](captures/01_tests_automatiques.png) |
| Nouvelle version (SUCCESS) | ![](captures/02_nouvelle_version.png) |
| Déjà à jour (UP_TO_DATE) | ![](captures/03_deja_a_jour.png) |
| Firmware corrompu (HASH_MISMATCH, code 2) | ![](captures/04_firmware_corrompu.png) |
| Serveur arrêté (SERVER_UNREACHABLE, code 1) | ![](captures/05_serveur_arrete.png) |
| Flotte de 3 appareils mise à jour | ![](captures/06_flotte.png) |
| Rollback après échec de démarrage | ![](captures/07_rollback.png) |
| Planification automatique (timer systemd) | ![](captures/08_timer.png) |

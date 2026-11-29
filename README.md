# iot-ota-update-manager
# IoT OTA Update Manager

An Over-The-Air (OTA) firmware update system for a fleet of simulated IoT devices, built on Linux.

A Linux server hosts firmware binaries and a JSON manifest. Each device checks the manifest, downloads a new firmware only if one is available, **verifies its SHA256 integrity**, and installs it or rejects it. The state of the whole fleet is tracked in a CSV file.

> University mini-project (Linux/IoT, 2nd year, IEE4), Subject 14.
> Authors: **Achref Letaief** (server side) and **[PARTNER NAME]** (client side).

---

## Why this project

Updating a connected device remotely is one of the hardest real-world problems in embedded systems. A corrupted or tampered firmware can make a device unusable (a "bricked" device). This project shows the core safety mechanism: **never install a firmware before its integrity is verified**.

## Architecture

```
        SERVER (Linux + Nginx)                       CLIENTS (simulated devices)
 ┌───────────────────────────────────┐           ┌──────────────────────────┐
 │ /var/www/firmware/                │           │ client_ota.sh            │
 │   ├── manifest.json               │◄──curl────│  1. reads the manifest   │
 │   ├── firmware_v1.1.0.bin         │           │  2. compares versions    │
 │   └── firmware_v1.2.0.bin         │──────────►│  3. downloads the .bin   │
 │                                   │           │  4. checks sha256sum     │
 │ /var/log/nginx/firmware_*.log     │           │  5. installs or rejects  │
 │   (rotated with logrotate)        │           └────────────┬─────────────┘
 │                                   │                        │ reports its state
 │ /var/iot/fleet_status.csv ◄───────┼────────────────────────┘
 └───────────────────────────────────┘
```

## Repository structure

```
iot-ota-update-manager/
├── README.md
├── .gitignore
├── server/
│   ├── publish.sh                  # generates a firmware + its manifest
│   ├── nginx-firmware.conf         # Nginx site configuration
│   └── logrotate-firmware-nginx    # log rotation configuration
├── client/
│   └── client_ota.sh               # simulated device (see client section)
└── docs/                           # screenshots, diagrams
```

## Technologies and Linux skills demonstrated

| Area | Tools |
|---|---|
| Web server | Nginx, `sites-available` / `sites-enabled`, `nginx -t` |
| Integrity | `sha256sum` |
| Scripting | Bash (`set -euo pipefail`), `curl`, `jq`, `awk`, `dd`, `stat` |
| Logs | Nginx access/error logs, `logrotate` |
| Automation | `cron` / systemd timer (client) |
| Network | VirtualBox bridged networking |

Tested on **Kali Linux** (Debian-based). The same commands work on Ubuntu.

---

## Interface contract (server <-> client)

**Manifest** at `http://<SERVER_IP>/manifest.json`
```json
{
  "version": "1.2.0",
  "file": "firmware_v1.2.0.bin",
  "sha256": "<64 hex characters>",
  "size": 65536
}
```

**Firmware** at `http://<SERVER_IP>/<file>`

**Device local version:** `/var/iot/<device_id>/version.txt`, containing only the version (e.g. `1.1.0`).

**Fleet status:** `/var/iot/fleet_status.csv`
```
device_id,old_version,new_version,timestamp,status
device01,1.1.0,1.2.0,2026-12-01T14:32:10,SUCCESS
```
Allowed `status` values: `SUCCESS`, `UP_TO_DATE`, `HASH_MISMATCH`, `DOWNLOAD_FAILED`, `SERVER_UNREACHABLE`.

**`client_ota.sh` exit codes:** `0` success or already up to date, `1` download or server error, `2` hash mismatch.

---

## Server side

### 1. Installation
```bash
sudo apt update
sudo apt install -y nginx curl jq logrotate
sudo systemctl enable --now nginx
```

### 2. Firmware folder
```bash
sudo mkdir -p /var/www/firmware
sudo chown -R $USER:www-data /var/www/firmware
sudo chmod 755 /var/www/firmware
```
The owner can write firmware files, and `www-data` (the Nginx user) can read them.

### 3. Nginx site
```bash
sudo cp server/nginx-firmware.conf /etc/nginx/sites-available/firmware
sudo ln -s /etc/nginx/sites-available/firmware /etc/nginx/sites-enabled/firmware
sudo rm -f /etc/nginx/sites-enabled/default
sudo nginx -t
sudo systemctl reload nginx
```
The manifest is served with `Cache-Control: no-store`, so devices always see the newest version.

### 4. Log rotation
```bash
sudo cp server/logrotate-firmware-nginx /etc/logrotate.d/firmware-nginx
sudo logrotate -d /etc/logrotate.d/firmware-nginx   # dry run
sudo logrotate -f /etc/logrotate.d/firmware-nginx   # forced rotation
```
Logs are rotated weekly, 4 archives are kept, and old ones are compressed.

### 5. Publishing a firmware version
```bash
chmod +x server/publish.sh
./server/publish.sh 1.1.0
```
`publish.sh` creates a fake 64 KB firmware (`dd`), computes its SHA256 (`sha256sum`), reads its size (`stat`), and writes `manifest.json` (`jq`). Publish a newer version at any time to trigger updates on the devices:
```bash
./server/publish.sh 1.2.0
```

### 6. Verification
```bash
curl -s http://localhost/manifest.json | jq
curl -sO http://localhost/firmware_v1.1.0.bin
sha256sum firmware_v1.1.0.bin     # must match the hash in the manifest
```

### 7. Network setup (VMs)
The VM runs in **bridged mode**, so it gets a real address on the local network that the client machine can reach. Get it with:
```bash
hostname -I
```
The address can change after a reboot. Check it before each test session.

---

## Client side

> To be completed by **[PARTNER NAME]**.

`client_ota.sh` (usage example):
```bash
DEVICE_ID=device01 SERVER_IP=<SERVER_IP> ./client/client_ota.sh
```
Expected behavior: read the manifest, compare it with the local version, download to a temporary folder, verify SHA256, install or delete the file, append a line to the fleet CSV, and return the correct exit code.

---

## Test scenarios

| # | Scenario | Expected result | Status |
|---|---|---|---|
| 1 | A new version is published | The device downloads and installs it (`SUCCESS`) | ☐ |
| 2 | The device is already up to date | Nothing is downloaded (`UP_TO_DATE`) | ☐ |
| 3 | The firmware file is corrupted (one byte changed) | Hash check fails, update rejected (`HASH_MISMATCH`) | ☐ |
| 4 | The server is stopped | The error is handled cleanly (`SERVER_UNREACHABLE`) | ☐ |
| 5 | Several devices with different versions | Each one updates independently | ☐ |

Simulating a corrupted firmware on the server:
```bash
printf '\x00' | dd of=/var/www/firmware/firmware_v1.2.0.bin bs=1 seek=100 conv=notrunc
```

## Screenshots

Add them in `docs/` and link them here.

- `nginx -t` and `systemctl status nginx`
- `curl http://<SERVER_IP>/manifest.json | jq`
- Matching hashes between the manifest and `sha256sum`
- `ls -l /var/log/nginx/` after a logrotate run
- Client run (success, then hash mismatch)

## Possible improvements

- HTTPS on Nginx with a self-signed certificate
- Signed manifest with OpenSSL (`openssl dgst -sha256 -sign`), verified by the client with a public key
- Rollback: keep the previous firmware and restore it if the installation fails
- Real hardware client (ESP32 or Raspberry Pi)
- Small web dashboard reading `fleet_status.csv`

## Authors

- **Achref Letaief**: server side (Nginx, `publish.sh`, logrotate, network)
- **[PARTNER NAME]**: client side (`client_ota.sh`, fleet CSV, scheduling)

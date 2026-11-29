#!/usr/bin/env bash
# =============================================================================
# test_client.sh - Tests automatiques de client_ota.sh (sans Nginx)
#
# Un mini-serveur "python3 -m http.server" remplace Nginx et publie un faux
# manifeste + firmware (comme le fera publish.sh du binôme). Tout se passe
# dans un dossier temporaire : /var/iot n'est pas touché.
# Usage : ./tests/test_client.sh
# =============================================================================
set -uo pipefail

HERE="$(cd "$(dirname "$0")/.." && pwd)"
CLIENT="$HERE/client_ota.sh"
ROOT="$(mktemp -d)"
WWW="$ROOT/www"; export IOT_BASE_DIR="$ROOT/iot"
PORT=8089; export SERVER_URL="http://127.0.0.1:$PORT"
CSV="$IOT_BASE_DIR/fleet_status.csv"
mkdir -p "$WWW" "$IOT_BASE_DIR"
PASS=0; FAIL=0; SRV_PID=""

start_server() { python3 -m http.server "$PORT" --bind 127.0.0.1 --directory "$WWW" >/dev/null 2>&1 & SRV_PID=$!; sleep 1; }
stop_server()  { [[ -n "$SRV_PID" ]] && kill "$SRV_PID" 2>/dev/null; wait "$SRV_PID" 2>/dev/null; SRV_PID=""; }
cleanup()      { stop_server; rm -rf "$ROOT"; }
trap cleanup EXIT

# Imite publish.sh : firmware aléatoire de 64 Kio + manifeste conforme au contrat.
publish() {   # $1 = version
    local f="firmware_v$1.bin"
    dd if=/dev/urandom of="$WWW/$f" bs=1024 count=64 status=none
    jq -n --arg v "$1" --arg f "$f" --arg s "$(sha256sum "$WWW/$f" | cut -d' ' -f1)" \
          --argjson z "$(stat -c %s "$WWW/$f")" \
          '{version:$v,file:$f,sha256:$s,size:$z}' > "$WWW/manifest.json"
}
set_version() { mkdir -p "$IOT_BASE_DIR/$1"; echo "$2" > "$IOT_BASE_DIR/$1/version.txt"; }
last_status() { tail -n1 "$CSV" | cut -d, -f5; }

check() {   # $1 = nom, $2 = attendu, $3 = obtenu
    if [[ "$2" == "$3" ]]; then echo "  OK   $1"; PASS=$((PASS+1))
    else echo "  FAIL $1 (attendu='$2' obtenu='$3')"; FAIL=$((FAIL+1)); fi
}

run() { "$CLIENT" "$@" >/dev/null 2>&1; echo $?; }

start_server

echo "[1] Nouvelle version disponible"
publish 1.2.0; set_version device01 1.1.0
check "code de sortie 0"        0         "$(run device01)"
check "version.txt = 1.2.0"     1.2.0     "$(cat "$IOT_BASE_DIR/device01/version.txt")"
check "statut CSV SUCCESS"      SUCCESS   "$(last_status)"
check "firmware installé"       yes       "$([[ -f $IOT_BASE_DIR/device01/firmware/current.bin ]] && echo yes)"

echo "[2] Déjà à jour"
check "code de sortie 0"        0           "$(run device01)"
check "statut CSV UP_TO_DATE"   UP_TO_DATE  "$(last_status)"

echo "[3] Firmware corrompu"
publish 1.3.0; printf 'X' >> "$WWW/firmware_v1.3.0.bin"     # on altère le fichier après le calcul du hash
check "code de sortie 2"        2             "$(run device01)"
check "version inchangée"       1.2.0         "$(cat "$IOT_BASE_DIR/device01/version.txt")"
check "statut CSV HASH_MISMATCH" HASH_MISMATCH "$(last_status)"

echo "[4] Fichier annoncé mais absent (404)"
publish 1.4.0; rm "$WWW/firmware_v1.4.0.bin"
check "code de sortie 1"         1               "$(run device01)"
check "statut CSV DOWNLOAD_FAILED" DOWNLOAD_FAILED "$(last_status)"

echo "[5] Serveur arrêté"
stop_server
check "code de sortie 1"         1                  "$(run device01)"
check "statut CSV SERVER_UNREACHABLE" SERVER_UNREACHABLE "$(last_status)"
start_server

echo "[6] Rollback (le nouveau firmware 'ne démarre pas')"
publish 1.5.0; cp "$IOT_BASE_DIR/device01/firmware/current.bin" "$ROOT/before.bin"
check "code de sortie 2"         2    "$(OTA_SIMULATE_BOOT_FAIL=1 run device01)"
check "version restaurée 1.2.0"  1.2.0 "$(cat "$IOT_BASE_DIR/device01/version.txt")"
check "ancien firmware restauré" yes  "$(cmp -s "$ROOT/before.bin" "$IOT_BASE_DIR/device01/firmware/current.bin" && echo yes)"

echo "[7] Plusieurs appareils en parallèle (verrou sur le CSV)"
: > "$CSV"
for d in device02 device03 device04 device05; do set_version "$d" 1.0.0; done
PIDS=()
for d in device02 device03 device04 device05; do "$CLIENT" "$d" >/dev/null 2>&1 & PIDS+=($!); done
wait "${PIDS[@]}"      # attend uniquement les clients (pas le serveur HTTP)
check "1 en-tête + 4 lignes"     5   "$(wc -l < "$CSV")"
check "4 lignes SUCCESS"         4   "$(grep -c ',SUCCESS$' "$CSV")"

echo "[8] Arguments invalides"
check "sans DEVICE_ID -> code 1" 1 "$("$CLIENT" -s "$SERVER_URL" >/dev/null 2>&1; echo $?)"

echo; echo "Résultat : $PASS réussis, $FAIL échoués"
[[ "$FAIL" -eq 0 ]]

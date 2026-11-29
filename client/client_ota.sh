#!/usr/bin/env bash
# =============================================================================
# client_ota.sh - Client OTA simulé (Sujet 14 : OTA Update Manager)
#
# Rôle : un "objet connecté" (device01, device02...) interroge le serveur,
# télécharge un firmware plus récent, vérifie son SHA256, l'installe ou le
# rejette, puis écrit une ligne dans le CSV de la flotte.
#
# Usage  : client_ota.sh [-d DEVICE_ID] [-s SERVER_URL] [DEVICE_ID]
#          DEVICE_ID et SERVER_URL peuvent aussi venir de l'environnement.
# Exemple: ./client_ota.sh -s http://192.168.1.10 device01
#
# Codes de sortie (contrat) : 0 = succès ou déjà à jour
#                             1 = erreur serveur / téléchargement (ou config)
#                             2 = hash SHA256 invalide
# =============================================================================
set -euo pipefail

# --- Configuration (surchargeable par variables d'environnement) -------------
BASE_DIR="${IOT_BASE_DIR:-/var/iot}"      # /var/iot par défaut (contrat)
SERVER_URL="${SERVER_URL:-}"
DEVICE_ID="${DEVICE_ID:-}"
CONNECT_TIMEOUT=5                          # secondes pour joindre le serveur
MAX_TIME_MANIFEST=15
MAX_TIME_FIRMWARE=120
# Statut écrit dans le CSV si le firmware installé échoue au "boot check" et
# que l'on revient en arrière. Le contrat n'a pas de statut ROLLED_BACK : on
# réutilise HASH_MISMATCH. À changer ici si le binôme accepte un nouveau statut.
ROLLBACK_STATUS="HASH_MISMATCH"

usage() {
    sed -n '2,15p' "$0" | sed 's/^# \{0,1\}//'
}

# --- Fonctions utilitaires ---------------------------------------------------
ts()  { date -u +%Y-%m-%dT%H:%M:%SZ; }
log() { printf '%s [%s] %s\n' "$(ts)" "${DEVICE_ID:-?}" "$*" >&2; }

# Erreur de configuration (avant de connaître la version) : pas de ligne CSV,
# car aucun statut du contrat ne décrit "mauvais arguments".
die_cfg() { log "ERREUR: $*"; exit 1; }

# Ajoute une ligne au CSV de flotte. flock = verrou : si plusieurs devices
# tournent en même temps, leurs lignes ne se mélangent pas.
report() {   # $1 = statut, $2 = nouvelle version
    local csv="$BASE_DIR/fleet_status.csv"
    local line="${DEVICE_ID},${OLD_VERSION},$2,$(ts),$1"
    (
        flock -x 9
        [[ -s "$csv" ]] || echo "device_id,old_version,new_version,timestamp,status" >> "$csv"
        echo "$line" >> "$csv"
    ) 9>>"${csv}.lock"
}

# Écrit le CSV, affiche un message et quitte avec le bon code.
finish() {   # $1 = statut, $2 = nouvelle version, $3 = code de sortie, $4 = message
    report "$1" "$2"
    log "$4 (status=$1)"
    exit "$3"
}

# Écriture atomique de version.txt (fichier temporaire puis mv).
write_version() {
    printf '%s\n' "$1" > "$VERSION_FILE.tmp" && mv -f -- "$VERSION_FILE.tmp" "$VERSION_FILE"
}

# Vrai si $1 est strictement plus récent que $2 (tri "version" : 1.10.0 > 1.9.0).
is_newer() {
    [[ "$1" != "$2" && "$(printf '%s\n%s\n' "$1" "$2" | sort -V | tail -n1)" == "$1" ]]
}

# --- Lecture des arguments ---------------------------------------------------
while getopts ":d:s:h" opt; do
    case "$opt" in
        d) DEVICE_ID="$OPTARG" ;;
        s) SERVER_URL="$OPTARG" ;;
        h) usage; exit 0 ;;
        *) usage >&2; exit 1 ;;
    esac
done
shift $((OPTIND - 1))
[[ -z "$DEVICE_ID" && $# -ge 1 ]] && DEVICE_ID="$1"

[[ -n "$DEVICE_ID" ]]  || { usage >&2; die_cfg "DEVICE_ID manquant"; }
[[ -n "$SERVER_URL" ]] || die_cfg "SERVER_URL manquant (ex: http://192.168.1.10)"
[[ "$DEVICE_ID" =~ ^[A-Za-z0-9_-]+$ ]] || die_cfg "DEVICE_ID invalide: '$DEVICE_ID'"
SERVER_URL="${SERVER_URL%/}"               # retire un éventuel "/" final

for cmd in curl jq sha256sum flock sort mktemp; do
    command -v "$cmd" >/dev/null 2>&1 || die_cfg "commande requise introuvable: $cmd"
done

# --- Préparation de l'appareil simulé ----------------------------------------
DEVICE_DIR="$BASE_DIR/$DEVICE_ID"
VERSION_FILE="$DEVICE_DIR/version.txt"
FW_DIR="$DEVICE_DIR/firmware"              # current.bin / previous.bin (rollback)
mkdir -p "$FW_DIR" || die_cfg "impossible de créer $FW_DIR (droits sur $BASE_DIR ?)"

[[ -f "$VERSION_FILE" ]] || echo "0.0.0" > "$VERSION_FILE"   # appareil jamais flashé
OLD_VERSION="$(tr -d '[:space:]' < "$VERSION_FILE")"
[[ "$OLD_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die_cfg "version locale invalide: '$OLD_VERSION'"

TMP_DIR="$(mktemp -d)"
trap 'rm -rf -- "$TMP_DIR"' EXIT           # nettoyage garanti, même en cas d'erreur

log "Version locale: $OLD_VERSION - interrogation de $SERVER_URL"

# --- 1) Lire le manifeste ----------------------------------------------------
if ! MANIFEST="$(curl -fsS --connect-timeout "$CONNECT_TIMEOUT" --max-time "$MAX_TIME_MANIFEST" \
                      "$SERVER_URL/manifest.json")"; then
    finish SERVER_UNREACHABLE "-" 1 "Serveur injoignable ou manifeste absent"
fi

# jq -e échoue si le champ est absent/null ; on valide ensuite le format.
if ! REMOTE_VERSION="$(jq -er '.version' <<<"$MANIFEST" 2>/dev/null)" ||
   ! FILE="$(jq -er '.file' <<<"$MANIFEST" 2>/dev/null)" ||
   ! EXPECTED_SHA="$(jq -er '.sha256' <<<"$MANIFEST" 2>/dev/null)"; then
    finish SERVER_UNREACHABLE "-" 1 "Manifeste illisible ou incomplet"
fi
EXPECTED_SIZE="$(jq -r '.size // empty' <<<"$MANIFEST" 2>/dev/null || true)"

[[ "$REMOTE_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || finish SERVER_UNREACHABLE "-" 1 "Version du manifeste invalide"
[[ "$EXPECTED_SHA"   =~ ^[0-9a-fA-F]{64}$ ]]        || finish SERVER_UNREACHABLE "-" 1 "SHA256 du manifeste invalide"
# Le nom de fichier ne doit pas contenir de "/" (évite ../../etc/passwd).
[[ "$FILE" =~ ^[A-Za-z0-9._-]+$ ]]                  || finish SERVER_UNREACHABLE "-" 1 "Nom de fichier du manifeste invalide"
EXPECTED_SHA="${EXPECTED_SHA,,}"           # minuscules

# --- 2) Comparer les versions ------------------------------------------------
if ! is_newer "$REMOTE_VERSION" "$OLD_VERSION"; then
    finish UP_TO_DATE "$OLD_VERSION" 0 "Déjà à jour (serveur: $REMOTE_VERSION)"
fi
log "Nouvelle version disponible: $OLD_VERSION -> $REMOTE_VERSION"

# --- 3) Télécharger dans un dossier temporaire -------------------------------
if ! curl -fsS --connect-timeout "$CONNECT_TIMEOUT" --max-time "$MAX_TIME_FIRMWARE" \
          -o "$TMP_DIR/$FILE" "$SERVER_URL/$FILE"; then
    finish DOWNLOAD_FAILED "$REMOTE_VERSION" 1 "Échec du téléchargement de $FILE"
fi

if [[ -n "$EXPECTED_SIZE" ]]; then
    ACTUAL_SIZE="$(stat -c %s "$TMP_DIR/$FILE")"
    [[ "$ACTUAL_SIZE" == "$EXPECTED_SIZE" ]] || log "ATTENTION: taille $ACTUAL_SIZE != $EXPECTED_SIZE attendu"
fi

# --- 4) Vérifier l'intégrité (SHA256) ----------------------------------------
ACTUAL_SHA="$(sha256sum -- "$TMP_DIR/$FILE" | cut -d' ' -f1)"
if [[ "$ACTUAL_SHA" != "$EXPECTED_SHA" ]]; then
    log "SHA256 attendu: $EXPECTED_SHA"
    log "SHA256 calculé: $ACTUAL_SHA"
    rm -f -- "$TMP_DIR/$FILE"              # le fichier corrompu est supprimé
    finish HASH_MISMATCH "$REMOTE_VERSION" 2 "Firmware rejeté: hash invalide, version locale conservée"
fi
log "Intégrité OK (SHA256 conforme)"

# --- 5) Installer, avec sauvegarde et retour arrière -------------------------
CUR="$FW_DIR/current.bin"
PREV="$FW_DIR/previous.bin"

# "Démarrage" simulé du nouveau firmware : on relit le fichier installé et on
# revérifie son hash. OTA_SIMULATE_BOOT_FAIL=1 force un échec (pour la démo).
boot_check() {
    [[ "${OTA_SIMULATE_BOOT_FAIL:-0}" != "1" ]] || return 1
    [[ "$(sha256sum -- "$CUR" | cut -d' ' -f1)" == "$EXPECTED_SHA" ]]
}

rollback() {
    if [[ -f "$PREV" ]]; then
        mv -f -- "$PREV" "$CUR"
        write_version "$OLD_VERSION"
        log "Rollback: firmware $OLD_VERSION restauré"
    else
        rm -f -- "$CUR"                    # première installation: rien à restaurer
        log "Rollback: pas de version précédente, firmware supprimé"
    fi
}

if [[ -f "$CUR" ]]; then
    cp -p -- "$CUR" "$PREV"                # on garde l'ancien firmware
fi
if ! { cp -- "$TMP_DIR/$FILE" "$CUR.new" && mv -f -- "$CUR.new" "$CUR"; }; then
    rollback
    finish DOWNLOAD_FAILED "$REMOTE_VERSION" 1 "Échec de l'écriture du firmware sur l'appareil"
fi
write_version "$REMOTE_VERSION"

if ! boot_check; then
    rollback
    finish "$ROLLBACK_STATUS" "$REMOTE_VERSION" 2 "Le nouveau firmware ne démarre pas, retour à $OLD_VERSION"
fi

finish SUCCESS "$REMOTE_VERSION" 0 "Mise à jour réussie: $OLD_VERSION -> $REMOTE_VERSION"

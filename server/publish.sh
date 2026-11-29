#!/usr/bin/env bash
set -euo pipefail

VERSION="${1:?Usage: $0 <version>  (example: $0 1.2.0)}"
WEBROOT="/var/www/firmware"
FILE="firmware_v${VERSION}.bin"

# fake firmware
dd if=/dev/urandom of="${WEBROOT}/${FILE}" bs=1k count=64 status=none

HASH=$(sha256sum "${WEBROOT}/${FILE}" | awk '{print $1}')
SIZE=$(stat -c %s "${WEBROOT}/${FILE}")

jq -n --arg v "$VERSION" --arg f "$FILE" --arg h "$HASH" --argjson s "$SIZE" \
  '{version:$v, file:$f, sha256:$h, size:$s}' > "${WEBROOT}/manifest.json"

echo "Published ${FILE} (sha256: ${HASH})"

#!/bin/sh
# TASK B2 — restore a backup.  Run with:  make restore FILE=backups/backup_XXXX.sql.gz
#
# Steps:
#  1. check that FILE was given and exists, and that FILE.sha256 exists
#  2. REFUSE a file that is not intact: compute the SHA-256 of FILE itself and compare
#     it with the first field of FILE.sha256; also check gzip -t. Exit with an error
#     BEFORE touching the database if anything is wrong.
#  3. load the dump:   gunzip -c FILE | docker compose exec -T db sh -c 'psql ... -v ON_ERROR_STOP=1 --single-transaction'
#     --single-transaction: if one statement fails, nothing is changed (all or nothing)
set -eu
FILE="${1:-}"

if [ -z "$FILE" ]; then
  echo "File backup belum diisi. Contoh: make restore FILE=backups/backup_XXXX.sql.gz" >&2
  exit 1
fi

if [ ! -f "$FILE" ]; then
  echo "File backup tidak ditemukan: $FILE" >&2
  exit 1
fi

CHECKSUM_FILE="${FILE}.sha256"
if [ ! -f "$CHECKSUM_FILE" ]; then
  echo "File checksum tidak ditemukan: $CHECKSUM_FILE" >&2
  exit 1
fi

# 2. Cek integritas file (SHA-256 dan gzip -t) sebelum menyentuh database
if command -v sha256sum > /dev/null 2>&1; then
  ACTUAL=$(sha256sum "$FILE" | awk '{print $1}')
else
  ACTUAL=$(shasum -a 256 "$FILE" | awk '{print $1}')
fi

EXPECTED=$(awk 'NR==1 {print $1}' "$CHECKSUM_FILE")
if [ -z "$EXPECTED" ] || [ "$ACTUAL" != "$EXPECTED" ]; then
  echo "Checksum tidak cocok! Restore dibatalkan." >&2
  exit 1
fi

if ! gzip -t "$FILE"; then
  echo "File gzip rusak atau tidak valid! Restore dibatalkan." >&2
  exit 1
fi

# 3. Restore dump ke database (all or nothing pakai --single-transaction)
echo "Restore database dari $FILE..."
gunzip -c "$FILE" | docker compose exec -T db sh -c 'psql -U "${POSTGRES_USER:-postgres}" -d "${POSTGRES_DB:-${POSTGRES_USER:-postgres}}" -v ON_ERROR_STOP=1 --single-transaction'
echo "Restore selesai."

exit 0

echo "TODO: write scripts/restore.sh (see the steps above)" >&2
exit 1

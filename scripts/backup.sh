#!/bin/sh
# TASK B1 — take a backup of the database.  Run with:  make backup
#
# Steps, in this order:
#  1. create the backup folder (BACKUP_DIR, default "backups") with permission 700
#  Tip: put `umask 077` near the top, then every file the script creates is owner-only.
#  2. dump the database:   docker compose exec -T db sh -c 'pg_dump ...' | gzip > <file>
#     file name: backup_YYYYmmdd_HHMMSS.sql.gz
#     use --clean --if-exists --no-owner --no-privileges so a restore replaces the tables
#     and also works on another machine
#  3. make sure the file is a valid, non-empty dump (gzip -t, and it contains "CREATE TABLE");
#     a failed pg_dump still leaves a tiny valid .gz, so a bare exit code is not enough
#     (tip: dump to <file>.part first and rename it only after the check passes)
#  4. write the SHA-256 checksum next to it: <file>.sha256  in the format "<hex>  <file name>"
#     (sha256sum on Linux, shasum -a 256 on macOS)
#  5. set permission 600 on the backup and on the checksum file
#  6. keep only the newest N backups, N = `go run ./cmd/policy retention_count`
# Check your work with: make check-backup
set -euo pipefall
unmask 077

BACKUP_DIR="${BACKUP_DIR:-backups}"
mkdir -p "$BACKUP_DIR"
chmod 700 "$BACKUP_DIR"

TIMESTAMP=$(date +%Y%m%d_%H%M%S)
FILENAME="backup_${TIMESTAMP}.sql.gz"
BACKUP_FILE="$BACKUP_DIR/$FILENAME"
PART_FILE="${BACKUP_FILE}.part"
CHECKSUM_FILE="${BACKUP_FILE}.sha256"

echo "Mulai backup database..."
if ! docker compose exec -T db sh -c 'pg_dump -U "${POSTGRES_USER:-postgres}" -d "${POSTGRES_DB:-${POSTGRES_USER:-postgres}}" --clean --if-exists --no-owner --no-privileges' | gzip > "$PART_FILE"; then
  echo "Backup gagal saat pg_dump."
  rm -f "$PART_FILE"
  exit 1
fi

if [ ! -s "$PART_FILE" ] || ! gzip -t "$PART_FILE" || ! gzip -dc "$PART_FILE" | grep "CREATE TABLE" > /dev/null; then
  echo "Backup gagal: file kosong atau hasil dump tidak valid."
  rm -f "$PART_FILE"
  exit 1
fi

mv "$PART_FILE" "$BACKUP_FILE"

if command -v sha256sum > /dev/null 2>&1; then
  (cd "$BACKUP_DIR" && sha256sum "$FILENAME" > "${FILENAME}.sha256")
else
  (cd "$BACKUP_DIR" && shasum -a 256 "$FILENAME" > "${FILENAME}.sha256")
fi

chmod 600 "$BACKUP_FILE" "$CHECKSUM_FILE"
echo "Backup selesai: $BACKUP_FILE"

KEEP=$(go run ./cmd/policy retention_count | tr -d '[:space:]')
if [ -z "$KEEP" ] || ! [[ "$KEEP" =~ ^[0-9]+$ ]] || [ "$KEEP" -lt 1 ]; then
  echo "Gagal membaca retention_count: $KEEP"
  exit 1
fi

ls -1t "$BACKUP_DIR"/backup_*.sql.gz 2>/dev/null | tail -n +"$((KEEP + 1))" | while IFS= read -r old_file; do
  rm -f "$old_file" "${old_file}.sha256"
  echo "Hapus backup lama: $old_file"
done 

exit 0

echo "TODO: write scripts/backup.sh (see the steps above)" >&2
exit 1

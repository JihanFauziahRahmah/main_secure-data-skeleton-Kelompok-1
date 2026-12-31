#!/bin/sh
# TASK B3 — disaster drill.  Run with:  make drill
#
# It proves that your backup works and measures your real RTO. Steps:
#  1. RPO check: find the newest backup in BACKUP_DIR; compare its age with
#     `go run ./cmd/policy rpo_hours`
#  2. take a fresh backup (sh scripts/backup.sh); count the rows of participants and users
#  3. the disaster: wipe the WHOLE database content, not just one table:
#       DROP SCHEMA public CASCADE; CREATE SCHEMA public;
#  4. note the start time, restore the newest backup (sh scripts/restore.sh <file>), note the end time
#  5. count the rows again: they must be equal to step 2
#  6. compare the elapsed seconds with `go run ./cmd/policy rto_minutes`
#  7. make a corrupted copy of the backup (for example cut it in half and copy the
#     checksum file next to it) and check that scripts/restore.sh REFUSES it; delete the copy
#  Print PASS or FAIL for each step and exit with an error if any step failed.
#  Print a short summary at the end (rows before/after, seconds vs RTO, backup age vs RPO):
#  this output goes on slide 9 and into the report appendix.
#  Helper for SQL from the shell (the same one check-backup.sh uses):
#    sql() { docker compose exec -T db sh -c 'psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" -t -A -c "$1"' sh "$1"; }
#    sql 'SELECT COUNT(*) FROM participants'
#  File age in seconds: $(date +%s) minus  stat -c %Y FILE  (Linux)  or  stat -f %m FILE  (macOS)
# Check your work with: make check-backup
set -eu
BACKUP_DIR="${BACKUP_DIR:-backups}"

sql() { docker compose exec -T db sh -c 'psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" -t -A -c "$1"' sh "$1"; }

FAILED=0
BACKUP_AGE_TEXT="tidak ada"
P_BEFORE="-"
U_BEFORE="-"
P_AFTER="-"
U_AFTER="-"
ELAPSED="-"
RTO_MIN="-"
RTO_MAX_SEC="-"

RPO_HOURS=$(go run ./cmd/policy rpo_hours | tr -d '[:space:]')
RPO_MAX_SEC=$((RPO_HOURS * 3600))
LATEST_BEFORE=$(ls -1t "$BACKUP_DIR"/backup_*.sql.gz 2>/dev/null | head -n 1 || true)

if [ -n "$LATEST_BEFORE" ] && [ -f "$LATEST_BEFORE" ]; then
  MTIME=$(stat -c %Y "$LATEST_BEFORE" 2>/dev/null || stat -f %m "$LATEST_BEFORE")
  NOW=$(date +%s)
  BACKUP_AGE=$((NOW - MTIME))
  BACKUP_AGE_TEXT="${BACKUP_AGE} detik"
  if [ "$BACKUP_AGE" -le "$RPO_MAX_SEC" ]; then
    echo "Step 1 (RPO check): PASS (${BACKUP_AGE}s <= ${RPO_MAX_SEC}s)"
  else
    echo "Step 1 (RPO check): FAIL (${BACKUP_AGE}s > ${RPO_MAX_SEC}s)"
    FAILED=1
  fi
else
  echo "Step 1 (RPO check): FAIL (belum ada backup di $BACKUP_DIR)"
  FAILED=1
fi

STEP2_OK=0
LATEST=""
if sh scripts/backup.sh; then
  LATEST=$(ls -1t "$BACKUP_DIR"/backup_*.sql.gz 2>/dev/null | head -n 1 || true)
  if [ -n "$LATEST" ] && [ -f "$LATEST" ]; then
    P_BEFORE=$(sql 'SELECT COUNT(*) FROM participants' 2>/dev/null | tr -d '[:space:]' || true)
    U_BEFORE=$(sql 'SELECT COUNT(*) FROM users' 2>/dev/null | tr -d '[:space:]' || true)
    if [ -n "$P_BEFORE" ] && [ -n "$U_BEFORE" ]; then
      STEP2_OK=1
      echo "Step 2 (fresh backup): PASS ($LATEST | participants=$P_BEFORE, users=$U_BEFORE)"
    else
      echo "Step 2 (fresh backup): FAIL (gagal hitung jumlah baris)"
      FAILED=1
    fi
  else
    echo "Step 2 (fresh backup): FAIL (file backup tidak ditemukan)"
    FAILED=1
  fi
else
  echo "Step 2 (fresh backup): FAIL (backup.sh gagal)"
  FAILED=1
fi

if [ "$STEP2_OK" -eq 0 ]; then
  echo "Drill dihentikan sebelum Step 3 supaya database tidak terhapus."
  exit 1
fi

if sql 'DROP SCHEMA public CASCADE; CREATE SCHEMA public;' >/dev/null; then
  echo "Step 3 (wipe database): PASS"
else
  echo "Step 3 (wipe database): FAIL"
  FAILED=1
fi

STEP4_OK=0
START_TIME=$(date +%s)
if sh scripts/restore.sh "$LATEST"; then
  STEP4_OK=1
  echo "Step 4 (restore backup): PASS"
else
  echo "Step 4 (restore backup): FAIL"
  FAILED=1
fi
END_TIME=$(date +%s)
ELAPSED=$((END_TIME - START_TIME))

P_AFTER=$(sql 'SELECT COUNT(*) FROM participants' 2>/dev/null | tr -d '[:space:]' || true)
U_AFTER=$(sql 'SELECT COUNT(*) FROM users' 2>/dev/null | tr -d '[:space:]' || true)
if [ -n "$P_AFTER" ] && [ -n "$U_AFTER" ] && [ "$P_BEFORE" = "$P_AFTER" ] && [ "$U_BEFORE" = "$U_AFTER" ]; then
  echo "Step 5 (verify rows): PASS (participants=$P_AFTER, users=$U_AFTER)"
else
  echo "Step 5 (verify rows): FAIL (sebelum: $P_BEFORE/$U_BEFORE, sesudah: ${P_AFTER:-err}/${U_AFTER:-err})"
  FAILED=1
fi

RTO_MIN=$(go run ./cmd/policy rto_minutes | tr -d '[:space:]')
RTO_MAX_SEC=$((RTO_MIN * 60))
if [ "$STEP4_OK" -eq 1 ] && [ "$ELAPSED" -le "$RTO_MAX_SEC" ]; then
  echo "Step 6 (RTO check): PASS (${ELAPSED}s <= ${RTO_MAX_SEC}s)"
else
  echo "Step 6 (RTO check): FAIL (${ELAPSED}s vs batas ${RTO_MAX_SEC}s)"
  FAILED=1
fi

SIZE=$(wc -c < "$LATEST" | tr -d '[:space:]')
HALF=$((SIZE / 2))
if [ "$HALF" -lt 1 ]; then
  HALF=1
fi
BAD_FILE="$BACKUP_DIR/corrupt_drill_test.sql.gz"
BAD_SHA="${BAD_FILE}.sha256"
head -c "$HALF" "$LATEST" > "$BAD_FILE"
cp "${LATEST}.sha256" "$BAD_SHA"

if sh scripts/restore.sh "$BAD_FILE" >/dev/null 2>&1; then
  echo "Step 7 (corrupt backup refused): FAIL"
  FAILED=1
else
  echo "Step 7 (corrupt backup refused): PASS"
fi
rm -f "$BAD_FILE" "$BAD_SHA"

echo ""
echo "=== Ringkasan Disaster Drill ==="
echo "Rows before / after   : participants ${P_BEFORE} -> ${P_AFTER}, users ${U_BEFORE} -> ${U_AFTER}"
echo "Elapsed vs RTO target : ${ELAPSED}s vs ${RTO_MAX_SEC}s (${RTO_MIN} menit)"
echo "Backup age vs RPO     : ${BACKUP_AGE_TEXT} vs ${RPO_MAX_SEC}s (${RPO_HOURS} jam)"
if [ "$FAILED" -eq 0 ]; then
  echo "Hasil akhir           : PASS"
else
  echo "Hasil akhir           : FAIL"
fi

exit "$FAILED"

echo "TODO: write scripts/drill.sh (see the steps above)" >&2
exit 1

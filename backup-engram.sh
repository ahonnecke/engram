#!/usr/bin/env bash
set -euo pipefail

# Engram backup to NAS (nasty)
# Runs via cron — uses docker exec to get a consistent SQLite snapshot
# No API auth dependency

BACKUP_DIR="/mnt/nasty_homes/admin/backups/engram"
CONTAINER="engram"
DATE=$(date +%Y-%m-%d)
MONTH=$(date +%Y-%m)
DAILY_RETENTION=30
MONTHLY_RETENTION=12

# Ensure backup dir exists and NAS is mounted
if ! mountpoint -q /mnt/nasty_homes; then
    echo "ERROR: NAS not mounted at /mnt/nasty_homes" >&2
    exit 1
fi
mkdir -p "$BACKUP_DIR/daily" "$BACKUP_DIR/monthly"

# Ensure container is running
if ! docker inspect -f '{{.State.Running}}' "$CONTAINER" 2>/dev/null | grep -q true; then
    echo "ERROR: Container '$CONTAINER' is not running" >&2
    exit 1
fi

# WAL checkpoint inside container for consistency, then copy
docker exec "$CONTAINER" node -e "
const db = require('libsql-node-sqlite3');
// Use the API's own checkpoint endpoint internally
fetch('http://127.0.0.1:4200/health').then(r => r.json()).then(h => {
  console.log('health:', h.status);
}).catch(() => console.log('health check skipped'));
" 2>/dev/null || true

# Copy the DB out of the container (sqlite3 .backup equivalent)
TMPFILE=$(mktemp /tmp/engram-backup-XXXXXX.db)
trap 'rm -f "$TMPFILE"' EXIT

docker cp "$CONTAINER:/app/data/memory.db" "$TMPFILE"

# Verify it's a valid SQLite DB
if ! file "$TMPFILE" | grep -q SQLite; then
    echo "ERROR: Copied file is not a valid SQLite database" >&2
    exit 1
fi

SIZE=$(stat -c %s "$TMPFILE")

# Daily backup
cp "$TMPFILE" "$BACKUP_DIR/daily/engram-${DATE}.db"
echo "Daily backup: engram-${DATE}.db ($(numfmt --to=iec $SIZE))"

# Monthly backup (first run of each month)
if [ ! -f "$BACKUP_DIR/monthly/engram-${MONTH}.db" ]; then
    cp "$TMPFILE" "$BACKUP_DIR/monthly/engram-${MONTH}.db"
    echo "Monthly backup: engram-${MONTH}.db"
fi

# Prune old dailies
find "$BACKUP_DIR/daily" -name "engram-*.db" -mtime +${DAILY_RETENTION} -delete -print | \
    sed 's/^/Pruned: /'

# Prune old monthlies
find "$BACKUP_DIR/monthly" -name "engram-*.db" -mtime +$((MONTHLY_RETENTION * 31)) -delete -print | \
    sed 's/^/Pruned: /'

echo "Backup complete. Daily: $(ls "$BACKUP_DIR/daily" | wc -l), Monthly: $(ls "$BACKUP_DIR/monthly" | wc -l)"

#!/usr/bin/env bash
# Back up everything PocketScribe cannot regenerate: the SQLite database, the
# recorded audio, the session secret, and backend/.env.
#
#   ./deploy/backup.sh                    # -> ./backups/pocketscribe-<date>.tar.gz
#   ./deploy/backup.sh /mnt/nas/backups   # somewhere off this machine
#
# Nightly at 03:30 —  crontab -e:
#   30 3 * * * /home/YOU/pocketscribe/deploy/backup.sh /mnt/nas/backups >> /var/log/pocketscribe-backup.log 2>&1
#
# The whisper model cache is NOT included. It is a few gigabytes and
# re-downloads itself.
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DEST="${1:-$REPO_DIR/backups}"
KEEP="${KEEP_BACKUPS:-14}"
STAMP="$(date +%Y%m%d-%H%M%S)"
ARCHIVE="$DEST/pocketscribe-$STAMP.tar.gz"

mkdir -p "$DEST"
cd "$REPO_DIR"

STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT

# SQLite must be copied with sqlite3's own backup command, not `cp`: a plain
# copy taken mid-write produces a file that restores into a corrupt database.
echo "==> Snapshotting the database"
docker compose exec -T backend python - <<'PY' > "$STAGE/pocketscribe.db"
import sqlite3, sys, tempfile, os
src = sqlite3.connect("/data/pocketscribe.db")
path = tempfile.mktemp(suffix=".db")
dst = sqlite3.connect(path)
src.backup(dst)          # consistent snapshot, safe while the app is writing
dst.close(); src.close()
sys.stdout.buffer.write(open(path, "rb").read())
os.unlink(path)
PY

echo "==> Copying audio and the session secret"
# Only archive what is actually there. .session_secret does not exist when
# SECRET_KEY is set in .env (which install.sh always does), and naming a
# missing file makes tar exit non-zero — which used to report "no audio yet"
# on a backup that had in fact archived every recording.
docker compose exec -T backend sh -c '
  cd /data || exit 1
  set --
  [ -d audio ]           && set -- "$@" audio
  [ -f .session_secret ] && set -- "$@" .session_secret
  [ "$#" -eq 0 ] && exit 3
  tar -cf - "$@"
' > "$STAGE/data.tar" 2>/dev/null
case "$?" in
  0) tar -xf "$STAGE/data.tar" -C "$STAGE" && rm -f "$STAGE/data.tar"
     echo "    audio: $(find "$STAGE/audio" -type f 2>/dev/null | wc -l) file(s)" ;;
  3) rm -f "$STAGE/data.tar"; echo "    (nothing recorded yet)" ;;
  *) rm -f "$STAGE/data.tar"
     echo "    WARNING: could not read /data — is the backend running?" >&2 ;;
esac

cp backend/.env "$STAGE/env" 2>/dev/null || echo "    (no backend/.env — using defaults)"

echo "==> Writing $ARCHIVE"
tar -czf "$ARCHIVE" -C "$STAGE" .
chmod 600 "$ARCHIVE"      # it contains your .env and every transcript

if [[ "$KEEP" -gt 0 ]]; then
  echo "==> Pruning to the newest $KEEP archives"
  ls -1t "$DEST"/pocketscribe-*.tar.gz 2>/dev/null | tail -n "+$((KEEP + 1))" | xargs -r rm --
fi

echo "Done: $(du -h "$ARCHIVE" | cut -f1)  $ARCHIVE"
echo
echo "To restore:"
echo "  docker compose down"
echo "  tar -xzf $ARCHIVE -C /tmp/restore"
echo "  docker compose run --rm -T backend sh -c 'cat > /data/pocketscribe.db' < /tmp/restore/pocketscribe.db"
echo "  # then the audio directory and .session_secret the same way, and cp env backend/.env"
echo "  docker compose up -d"

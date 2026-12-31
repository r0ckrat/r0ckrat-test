#!/data/data/com.termux/files/usr/bin/bash
set -u
# shellcheck disable=SC1091
. "$(dirname "$0")/lib.sh"

for name in cloudflared syncthing kosync calibre-web; do
  pidfile="$RUN_DIR/$name.pid"
  if [ -f "$pidfile" ]; then
    kill "$(cat "$pidfile")" 2>/dev/null || true
    rm -f "$pidfile"
    echo "stopped $name"
  fi
done
pkill -f "srv/stack/venv/bin/cps" 2>/dev/null || true
pkill -f "srv/stack/kosync_server.py" 2>/dev/null || true
termux-wake-unlock 2>/dev/null || true

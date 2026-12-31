#!/data/data/com.termux/files/usr/bin/bash
set -u
# shellcheck disable=SC1091
. "$(dirname "$0")/lib.sh"
for name in calibre-web kosync syncthing cloudflared; do
  pidfile="$RUN_DIR/$name.pid"
  if [ -f "$pidfile" ] && kill -0 "$(cat "$pidfile")" 2>/dev/null; then
    echo "$name: running"
  else
    echo "$name: stopped"
  fi
done
echo "kosync health:"
curl -fsS "http://127.0.0.1:$KOSYNC_PORT/healthcheck" || echo " (no answer)"
echo

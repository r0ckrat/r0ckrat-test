#!/data/data/com.termux/files/usr/bin/bash
# Start Calibre-Web, kosync, Syncthing and (if a token exists) the tunnel.
set -u
# shellcheck disable=SC1091
. "$(dirname "$0")/lib.sh"

termux-wake-lock 2>/dev/null || true

start_bg() {
  local name="$1"; shift
  local pidfile="$RUN_DIR/$name.pid"
  if [ -f "$pidfile" ] && kill -0 "$(cat "$pidfile")" 2>/dev/null; then
    echo "$name already running"
    return 0
  fi
  nohup "$@" >>"$LOG_DIR/$name.log" 2>&1 &
  echo $! >"$pidfile"
  echo "started $name (pid $!)"
}

start_bg calibre-web "$BIN_DIR/in-distro.sh" env CALIBRE_PORT="$CW_PORT" \
  /srv/stack/venv/bin/cps \
  -p /srv/stack/calibre-web/app.db -g /srv/stack/calibre-web/gdrive.db \
  -i "$BIND_ADDR"

start_bg kosync "$BIN_DIR/in-distro.sh" env \
  KOSYNC_BIND="$BIND_ADDR" KOSYNC_PORT="$KOSYNC_PORT" \
  KOSYNC_DB=/srv/stack/kosync/kosync.db \
  /srv/stack/venv/bin/python /srv/stack/kosync_server.py serve

if command -v syncthing >/dev/null 2>&1; then
  start_bg syncthing syncthing serve --no-browser --no-restart
fi

if command -v cloudflared >/dev/null 2>&1 && [ -s "$STACK_DIR/cloudflared.token" ]; then
  # Read the token into the process args only at launch; file is mode 600.
  start_bg cloudflared cloudflared tunnel --no-autoupdate run \
    --token "$(cat "$STACK_DIR/cloudflared.token")"
fi

#!/data/data/com.termux/files/usr/bin/bash
# shellcheck disable=SC1091
. "$(dirname "$0")/lib.sh"
exec "$BIN_DIR/in-distro.sh" env KOSYNC_DB=/srv/stack/kosync/kosync.db \
  /srv/stack/venv/bin/python /srv/stack/kosync_server.py adduser "$@"

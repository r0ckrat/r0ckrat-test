#!/data/data/com.termux/files/usr/bin/bash
# shellcheck disable=SC1091
. "$(dirname "$0")/lib.sh"
exec "$BIN_DIR/in-distro.sh" /srv/stack/venv/bin/python /srv/stack/set_admin_password.py

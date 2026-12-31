#!/data/data/com.termux/files/usr/bin/bash
# Upgrade Calibre-Web and the Python deps inside Ubuntu, then restart.
set -eu
# shellcheck disable=SC1091
. "$(dirname "$0")/lib.sh"
"$BIN_DIR/stop-stack.sh"
"$BIN_DIR/in-distro.sh" /srv/stack/venv/bin/pip install --upgrade calibreweb flask waitress
"$BIN_DIR/start-stack.sh"

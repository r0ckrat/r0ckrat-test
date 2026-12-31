#!/data/data/com.termux/files/usr/bin/bash
# setup-calibre-stack.sh
#
# Sets up, inside Termux on an Android phone (no root needed):
#   * Ubuntu (via proot-distro)
#   * Calibre-Web  (OPDS + web UI + downloads)      -> port 8083
#   * A small KOReader-compatible "kosync" server    -> port 8081
#   * Optional: Syncthing (to mirror your Calibre library from your PC)
#   * Optional: cloudflared (outbound tunnel; no port forwarding / DMZ)
#
# Usage (in Termux, F-Droid build):
#   bash setup-calibre-stack.sh
#
# Optional environment overrides:
#   STACK_DIR=$HOME/calibre-stack   where app files, logs and databases live
#   LIB_DIR=$HOME/calibre-library   where the Calibre library mirror lives
#   BIND_ADDR=127.0.0.1             use 0.0.0.0 to also serve your home LAN
#   CW_PORT=8083  KOSYNC_PORT=8081
#   INSTALL_SYNCTHING=1  INSTALL_CLOUDFLARED=1  INSTALL_CALIBRE=0
#   CF_TUNNEL_TOKEN=...             Cloudflare tunnel token (saved to a 600 file)
#
# Safe to re-run: existing installs, databases and users are kept.

set -euo pipefail

STACK_DIR="${STACK_DIR:-$HOME/calibre-stack}"
LIB_DIR="${LIB_DIR:-$HOME/calibre-library}"
BIND_ADDR="${BIND_ADDR:-127.0.0.1}"
CW_PORT="${CW_PORT:-8083}"
KOSYNC_PORT="${KOSYNC_PORT:-8081}"
INSTALL_SYNCTHING="${INSTALL_SYNCTHING:-1}"
INSTALL_CLOUDFLARED="${INSTALL_CLOUDFLARED:-1}"
INSTALL_CALIBRE="${INSTALL_CALIBRE:-0}"
DISTRO="ubuntu"

log()  { printf '\n==> %s\n' "$*"; }
warn() { printf 'WARNING: %s\n' "$*" >&2; }
die()  { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

[ -d /data/data/com.termux/files/usr ] || die "Run this inside Termux on the phone."
command -v pkg >/dev/null 2>&1 || die "'pkg' not found; use the F-Droid build of Termux."
termux-wake-lock 2>/dev/null || true   # keep Android from pausing Termux during the install

# ---------------------------------------------------------------------------
# 1. Termux packages
# ---------------------------------------------------------------------------
log "Installing Termux packages"
pkg update -y
pkg install -y proot-distro curl sqlite

if [ "$INSTALL_SYNCTHING" = "1" ]; then
  pkg install -y syncthing || warn "Could not install syncthing from Termux; sync the library by another method."
fi
if [ "$INSTALL_CLOUDFLARED" = "1" ]; then
  pkg install -y cloudflared || warn "Could not install cloudflared from Termux; see the notes at the end."
fi

# ---------------------------------------------------------------------------
# 2. Ubuntu
# ---------------------------------------------------------------------------
# Works on old and new proot-distro: if we can run a command in it, it's installed.
if proot-distro login "$DISTRO" -- true >/dev/null 2>&1; then
  log "Ubuntu already installed, skipping"
else
  log "Installing Ubuntu (proot-distro)"
  proot-distro install "$DISTRO"
  proot-distro login "$DISTRO" -- true >/dev/null 2>&1 \
    || die "Ubuntu install finished but 'proot-distro login $DISTRO' does not work."
fi

# ---------------------------------------------------------------------------
# 3. Directories and config
# ---------------------------------------------------------------------------
log "Creating directories in $STACK_DIR"
mkdir -p "$STACK_DIR"/{bin,logs,run,calibre-web,kosync} "$LIB_DIR"
chmod 700 "$STACK_DIR"

cat >"$STACK_DIR/bin/config.env" <<EOF
STACK_DIR="$STACK_DIR"
LIB_DIR="$LIB_DIR"
BIND_ADDR="$BIND_ADDR"
CW_PORT="$CW_PORT"
KOSYNC_PORT="$KOSYNC_PORT"
DISTRO="$DISTRO"
EOF

if [ -n "${CF_TUNNEL_TOKEN:-}" ]; then
  umask 077
  printf '%s\n' "$CF_TUNNEL_TOKEN" >"$STACK_DIR/cloudflared.token"
  umask 022
  log "Saved Cloudflare tunnel token"
fi

# ---------------------------------------------------------------------------
# 4. kosync server (KOReader progress sync), written to disk
# ---------------------------------------------------------------------------
cat >"$STACK_DIR/kosync_server.py" <<'PYEOF'
#!/usr/bin/env python3
"""Minimal KOReader-compatible progress sync ("kosync") server.

Endpoints: GET /healthcheck, POST /users/create, GET /users/auth,
           PUT /syncs/progress, GET /syncs/progress/<document>

Usage:
  kosync_server.py serve              run the server (default)
  kosync_server.py adduser [name]     create/replace a user (prompts for password)
  kosync_server.py deluser <name>     delete a user
  kosync_server.py listusers

Registration over HTTP is OFF unless KOSYNC_ALLOW_REGISTRATION=1.
KOReader sends md5(password) as the key; we store a salted PBKDF2 hash of it.
"""
import getpass
import hashlib
import hmac
import os
import secrets
import sqlite3
import sys
import time

from flask import Flask, jsonify, request

DB_PATH = os.environ.get("KOSYNC_DB", "/srv/stack/kosync/kosync.db")
ALLOW_REGISTRATION = os.environ.get("KOSYNC_ALLOW_REGISTRATION", "0") == "1"
PBKDF2_ROUNDS = 100_000
DUMMY_SALT = b"\0" * 16

SCHEMA = """
CREATE TABLE IF NOT EXISTS users (
    username TEXT PRIMARY KEY,
    salt BLOB NOT NULL,
    hash BLOB NOT NULL
);
CREATE TABLE IF NOT EXISTS progress (
    username TEXT NOT NULL,
    document TEXT NOT NULL,
    progress TEXT,
    percentage REAL,
    device TEXT,
    device_id TEXT,
    timestamp INTEGER NOT NULL,
    PRIMARY KEY (username, document)
);
"""


def connect():
    con = sqlite3.connect(DB_PATH, timeout=10)
    con.row_factory = sqlite3.Row
    return con


def init_db():
    os.makedirs(os.path.dirname(DB_PATH) or ".", exist_ok=True)
    con = connect()
    try:
        con.execute("PRAGMA journal_mode=WAL")
        con.executescript(SCHEMA)
        con.commit()
    finally:
        con.close()


def derive(key, salt):
    return hashlib.pbkdf2_hmac("sha256", key.encode("utf-8"), salt, PBKDF2_ROUNDS)


def add_user(username, key):
    salt = secrets.token_bytes(16)
    con = connect()
    try:
        con.execute(
            "INSERT OR REPLACE INTO users (username, salt, hash) VALUES (?, ?, ?)",
            (username, salt, derive(key, salt)),
        )
        con.commit()
    finally:
        con.close()


def user_exists(username):
    con = connect()
    try:
        return con.execute(
            "SELECT 1 FROM users WHERE username = ?", (username,)
        ).fetchone() is not None
    finally:
        con.close()


app = Flask(__name__)
app.config["MAX_CONTENT_LENGTH"] = 64 * 1024
app.json.sort_keys = False


def error(status, code, message):
    return jsonify({"code": code, "message": message}), status


def authenticate():
    user = request.headers.get("x-auth-user", "")
    key = request.headers.get("x-auth-key", "")
    if not user or not key or len(user) > 128 or len(key) > 256:
        return None
    con = connect()
    try:
        row = con.execute(
            "SELECT salt, hash FROM users WHERE username = ?", (user,)
        ).fetchone()
    finally:
        con.close()
    candidate = derive(key, row["salt"] if row else DUMMY_SALT)  # constant-ish time
    if row and hmac.compare_digest(candidate, row["hash"]):
        return user
    return None


@app.get("/healthcheck")
def healthcheck():
    return jsonify({"state": "OK"})


@app.post("/users/create")
def users_create():
    if not ALLOW_REGISTRATION:
        return error(403, 2005, "User registration is disabled")
    data = request.get_json(silent=True) or {}
    username = data.get("username")
    password = data.get("password")
    if not isinstance(username, str) or not isinstance(password, str) \
            or not username or not password or len(username) > 128:
        return error(403, 2003, "Invalid request")
    if user_exists(username):
        return error(402, 2002, "Username is already registered.")
    add_user(username, password)
    return jsonify({"username": username}), 201


@app.get("/users/auth")
def users_auth():
    if authenticate() is None:
        return error(401, 2001, "Unauthorized")
    return jsonify({"authorized": "OK"})


@app.put("/syncs/progress")
def put_progress():
    user = authenticate()
    if user is None:
        return error(401, 2001, "Unauthorized")
    data = request.get_json(silent=True) or {}
    document = data.get("document")
    if not isinstance(document, str) or not document or len(document) > 256:
        return error(403, 2003, "Invalid request")
    try:
        percentage = float(data.get("percentage", 0))
    except (TypeError, ValueError):
        return error(403, 2003, "Invalid request")
    progress = str(data.get("progress", ""))[:1024]
    device = str(data.get("device", ""))[:128]
    device_id = str(data.get("device_id", ""))[:128]
    ts = int(time.time())
    con = connect()
    try:
        con.execute(
            "INSERT OR REPLACE INTO progress "
            "(username, document, progress, percentage, device, device_id, timestamp) "
            "VALUES (?, ?, ?, ?, ?, ?, ?)",
            (user, document, progress, percentage, device, device_id, ts),
        )
        con.commit()
    finally:
        con.close()
    return jsonify({"document": document, "timestamp": ts})


@app.get("/syncs/progress/<path:document>")
def get_progress(document):
    user = authenticate()
    if user is None:
        return error(401, 2001, "Unauthorized")
    con = connect()
    try:
        row = con.execute(
            "SELECT * FROM progress WHERE username = ? AND document = ?",
            (user, document),
        ).fetchone()
    finally:
        con.close()
    if row is None:
        return jsonify({})
    return jsonify({
        "document": row["document"],
        "progress": row["progress"],
        "percentage": row["percentage"],
        "device": row["device"],
        "device_id": row["device_id"],
        "timestamp": row["timestamp"],
    })


def cli_adduser(argv):
    username = argv[0] if argv else input("Username: ").strip()
    if not username:
        sys.exit("Username required.")
    pw = getpass.getpass("Password (min 12 chars; use this same password in KOReader): ")
    if len(pw) < 12:
        sys.exit("Password too short.")
    if pw != getpass.getpass("Repeat: "):
        sys.exit("Passwords do not match.")
    # KOReader sends md5(password) hex as the key
    add_user(username, hashlib.md5(pw.encode("utf-8")).hexdigest())
    print("User '%s' saved." % username)


def main(argv):
    init_db()
    cmd = argv[1] if len(argv) > 1 else "serve"
    if cmd == "serve":
        from waitress import serve
        serve(
            app,
            host=os.environ.get("KOSYNC_BIND", "127.0.0.1"),
            port=int(os.environ.get("KOSYNC_PORT", "8081")),
            threads=4,
        )
    elif cmd == "adduser":
        cli_adduser(argv[2:])
    elif cmd == "deluser" and len(argv) > 2:
        con = connect()
        con.execute("DELETE FROM users WHERE username = ?", (argv[2],))
        con.execute("DELETE FROM progress WHERE username = ?", (argv[2],))
        con.commit()
        con.close()
        print("Deleted '%s' (if present)." % argv[2])
    elif cmd == "listusers":
        con = connect()
        for row in con.execute("SELECT username FROM users ORDER BY username"):
            print(row["username"])
        con.close()
    else:
        sys.exit(__doc__)


if __name__ == "__main__":
    main(sys.argv)
PYEOF

# ---------------------------------------------------------------------------
# 5. Calibre-Web admin password helper (runs inside Ubuntu)
# ---------------------------------------------------------------------------
cat >"$STACK_DIR/set_admin_password.py" <<'PYEOF'
import getpass
import sqlite3
import sys

from werkzeug.security import generate_password_hash

DB = "/srv/stack/calibre-web/app.db"
pw = getpass.getpass("New Calibre-Web admin password (min 12 chars): ")
if len(pw) < 12:
    sys.exit("Password too short.")
if pw != getpass.getpass("Repeat: "):
    sys.exit("Passwords do not match.")
con = sqlite3.connect(DB)
cur = con.execute("UPDATE user SET password = ? WHERE name = 'admin'",
                  (generate_password_hash(pw),))
con.commit()
print("Updated %d user(s)." % cur.rowcount)
PYEOF

# ---------------------------------------------------------------------------
# 6. Script that runs inside Ubuntu
# ---------------------------------------------------------------------------
cat >"$STACK_DIR/inner-setup.sh" <<'INNEREOF'
#!/bin/bash
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive

apt-get update
apt-get install -y --no-install-recommends \
  python3 python3-venv python3-pip build-essential \
  libffi-dev libssl-dev libxml2-dev libxslt1-dev libjpeg-dev zlib1g-dev \
  libmagic1 ca-certificates

if [ ! -x /srv/stack/venv/bin/python ]; then
  python3 -m venv /srv/stack/venv
fi
/srv/stack/venv/bin/pip install --upgrade pip wheel
/srv/stack/venv/bin/pip install --upgrade --prefer-binary calibreweb flask waitress

if [ "${INSTALL_CALIBRE:-0}" = "1" ]; then
  # Large (several hundred MB). Only needed for ebook-convert / metadata tools.
  apt-get install -y --no-install-recommends calibre
fi

echo "Inside-Ubuntu setup finished."
INNEREOF
chmod +x "$STACK_DIR/inner-setup.sh"

# ---------------------------------------------------------------------------
# 7. Helper scripts (run on the Termux side)
# ---------------------------------------------------------------------------
BIN="$STACK_DIR/bin"

cat >"$BIN/lib.sh" <<'EOF'
# shellcheck shell=bash
BIN_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
. "$BIN_DIR/config.env"
RUN_DIR="$STACK_DIR/run"
LOG_DIR="$STACK_DIR/logs"
mkdir -p "$RUN_DIR" "$LOG_DIR"
EOF

cat >"$BIN/in-distro.sh" <<'EOF'
#!/data/data/com.termux/files/usr/bin/bash
# Run a command inside Ubuntu with the stack and library folders mounted.
# shellcheck disable=SC1091
. "$(dirname "$0")/lib.sh"
exec proot-distro login "$DISTRO" \
  --bind "$STACK_DIR:/srv/stack" \
  --bind "$LIB_DIR:/srv/library" \
  -- "$@"
EOF

cat >"$BIN/start-stack.sh" <<'EOF'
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
EOF

cat >"$BIN/stop-stack.sh" <<'EOF'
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
EOF

cat >"$BIN/status.sh" <<'EOF'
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
EOF

cat >"$BIN/kosync-adduser.sh" <<'EOF'
#!/data/data/com.termux/files/usr/bin/bash
# shellcheck disable=SC1091
. "$(dirname "$0")/lib.sh"
exec "$BIN_DIR/in-distro.sh" env KOSYNC_DB=/srv/stack/kosync/kosync.db \
  /srv/stack/venv/bin/python /srv/stack/kosync_server.py adduser "$@"
EOF

cat >"$BIN/set-admin-password.sh" <<'EOF'
#!/data/data/com.termux/files/usr/bin/bash
# shellcheck disable=SC1091
. "$(dirname "$0")/lib.sh"
exec "$BIN_DIR/in-distro.sh" /srv/stack/venv/bin/python /srv/stack/set_admin_password.py
EOF

cat >"$BIN/update.sh" <<'EOF'
#!/data/data/com.termux/files/usr/bin/bash
# Upgrade Calibre-Web and the Python deps inside Ubuntu, then restart.
set -eu
# shellcheck disable=SC1091
. "$(dirname "$0")/lib.sh"
"$BIN_DIR/stop-stack.sh"
"$BIN_DIR/in-distro.sh" /srv/stack/venv/bin/pip install --upgrade calibreweb flask waitress
"$BIN_DIR/start-stack.sh"
EOF

chmod +x "$BIN"/*.sh

# Termux:Boot hook (only takes effect if the Termux:Boot app is installed)
mkdir -p "$HOME/.termux/boot"
cat >"$HOME/.termux/boot/calibre-stack" <<EOF
#!/data/data/com.termux/files/usr/bin/bash
termux-wake-lock
"$BIN/start-stack.sh"
EOF
chmod +x "$HOME/.termux/boot/calibre-stack"

# ---------------------------------------------------------------------------
# 8. Install the Python side inside Ubuntu
# ---------------------------------------------------------------------------
log "Installing Calibre-Web and kosync dependencies inside Ubuntu (this takes a while)"
"$BIN/in-distro.sh" env INSTALL_CALIBRE="$INSTALL_CALIBRE" bash /srv/stack/inner-setup.sh

# ---------------------------------------------------------------------------
# 9. First-run init of Calibre-Web, then set a real admin password
# ---------------------------------------------------------------------------
init_calibre_web() {
  local ok=0 pid
  log "Initialising Calibre-Web (creates its database; default admin login is replaced next)"
  "$BIN/in-distro.sh" env CALIBRE_PORT="$CW_PORT" /srv/stack/venv/bin/cps \
    -p /srv/stack/calibre-web/app.db -g /srv/stack/calibre-web/gdrive.db \
    -i 127.0.0.1 >>"$STACK_DIR/logs/calibre-web-init.log" 2>&1 &
  pid=$!
  for _ in $(seq 1 60); do
    if [ -f "$STACK_DIR/calibre-web/app.db" ] &&
       [ "$(sqlite3 "$STACK_DIR/calibre-web/app.db" \
            "select count(*) from user where name='admin';" 2>/dev/null || echo 0)" = "1" ]; then
      ok=1
      break
    fi
    sleep 2
  done
  kill "$pid" 2>/dev/null || true
  pkill -f "srv/stack/venv/bin/cps" 2>/dev/null || true
  sleep 3
  kill -9 "$pid" 2>/dev/null || true   # don't 'wait': the proot wrapper can linger
  [ "$ok" = "1" ] || die "Calibre-Web did not initialise; see $STACK_DIR/logs/calibre-web-init.log"
}

init_calibre_web

if [ -t 0 ]; then
  log "Set the Calibre-Web admin password now"
  "$BIN/set-admin-password.sh" || warn "Password not changed. Run $BIN/set-admin-password.sh BEFORE starting the stack."
else
  warn "No terminal available. Run $BIN/set-admin-password.sh BEFORE starting the stack."
fi

# ---------------------------------------------------------------------------
# 10. Done
# ---------------------------------------------------------------------------
cat <<EOF

=====================================================================
 Done. Files are in: $STACK_DIR
 Library mirror folder (Termux side): $LIB_DIR  (appears as /srv/library in Ubuntu)

 NEXT STEPS
 1. Sync your Calibre library into $LIB_DIR
      Syncthing GUI (on the phone): http://127.0.0.1:8384
      Make the phone folder "Receive Only"; make the laptop folder "Send Only".
 2. Add a kosync user (registration over HTTP is disabled):
      $BIN/kosync-adduser.sh <username>
 3. Start everything:
      $BIN/start-stack.sh        (stop-stack.sh / status.sh / update.sh also there)
 4. In the phone's browser open http://127.0.0.1:$CW_PORT, log in as admin and:
      - Admin > Edit Basic Configuration > Database: set the Calibre library to
        /srv/library  (that is the path INSIDE Ubuntu, not $LIB_DIR)
      - Feature configuration: turn OFF anonymous browsing, uploads, editing and
        public registration; make sure OPDS is ON.
      - Create a separate read-only user for the e-reader.
 5. Tunnel: in Cloudflare Zero Trust create a tunnel, add two public hostnames
      books.<yourdomain> -> http://localhost:$CW_PORT
      sync.<yourdomain>  -> http://localhost:$KOSYNC_PORT
    then store its token and restart:
      printf '%s\n' 'PASTE_TOKEN' > $STACK_DIR/cloudflared.token
      chmod 600 $STACK_DIR/cloudflared.token
      $BIN/stop-stack.sh && $BIN/start-stack.sh
 6. Keep it alive: install Termux:Boot (F-Droid) and open it once; exempt Termux
    from battery optimisation. On Android 12 also disable phantom-process
    killing (run from a PC with USB debugging):
      adb shell "settings put global settings_enable_monitor_phantom_procs false"
    If that has no effect:
      adb shell "device_config put activity_manager max_phantom_processes 2147483647"

 Servers bind to $BIND_ADDR. With 127.0.0.1 only the tunnel (running on the
 phone) can reach them. Set BIND_ADDR=0.0.0.0 and re-run to serve your LAN too.
=====================================================================
EOF

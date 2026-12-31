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

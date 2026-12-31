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

# Galaxy Note 10 book server: cheat sheet

A home book server on a stock Galaxy Note 10 (no root), using Termux (F-Droid build) and an Ubuntu container inside it.

## 1. What runs where

| Piece | What it does | Port |
|---|---|---|
| Calibre-Web 0.6.28 | Web library, OPDS catalog, downloads | 8083 |
| kosync (custom Python server) | KOReader-style reading-progress sync | 8081 |
| Syncthing | Copies the Calibre library from the Windows laptop | n/a |
| cloudflared | Cloudflare Tunnel for remote access | n/a |

Public addresses:
- `https://books.<your-server.com>` goes to Calibre-Web.
- `https://sync.<your-server.com>` goes to kosync.

## 2. Path map (Termux vs. Ubuntu)

| In Termux | Inside Ubuntu |
|---|---|
| `~/calibre-stack` | `/srv/stack` |
| `~/calibre-library` | `/srv/library` |

Useful files inside Ubuntu:
- `/srv/stack/calibre-web/app.db`: Calibre-Web settings
- `/srv/stack/kosync/kosync.db`: kosync users and progress
- `/srv/stack/venv/bin/`: Python programs, including `cps` (Calibre-Web)

## 3. Everyday commands (run in Termux)

```
~/calibre-stack/bin/status.sh            # shows running/stopped for each service
~/calibre-stack/bin/start-stack.sh       # start everything
~/calibre-stack/bin/stop-stack.sh        # stop everything
~/calibre-stack/bin/update.sh            # upgrade the Python packages
~/calibre-stack/bin/set-admin-password.sh
~/calibre-stack/bin/kosync-adduser.sh USERNAME
~/calibre-stack/bin/in-distro.sh bash    # open a shell inside Ubuntu
```

- To leave Ubuntu, type `exit`. This does not stop the servers.
- The servers stop only if you run `stop-stack.sh` or Android closes Termux. Keep Termux open in the background with the wake lock held.
- `status.sh` should show `calibre-web`, `kosync`, `syncthing` and `cloudflared` as `running`. `kosync health` should show `{"state":"OK"}`.
- A Termux:Boot hook is installed at `~/.termux/boot/calibre-stack`.

## 4. Install and known fixes

Install: `bash ~/setup-calibre-stack.sh`

| Problem | Fix |
|---|---|
| "container 'ubuntu' already exists" | The script's check was outdated. Don't uninstall Ubuntu. Use the latest script, which tests `proot-distro login ubuntu -- true`. |
| "dpkg was interrupted" | `proot-distro login ubuntu -- env DEBIAN_FRONTEND=noninteractive dpkg --configure -a`, then the same with `apt-get -f install -y`, then re-run the script. |
| Script hangs at "Initialising Calibre-Web" | Press Ctrl+C, then run `~/calibre-stack/bin/set-admin-password.sh`. The latest script no longer hangs. |

## 5. Calibre-Web settings

- Library path: `/srv/library`
- Anonymous browsing, public registration and uploads: all **off**
- Use a separate read-only reader account for devices, not `admin`.
- OPDS is always on at `/opds`. There is no setting for it.
- Calibre-Web limits OPDS to 3 requests per minute per user, which can cause errors.
- Admin password reset: `~/calibre-stack/bin/set-admin-password.sh`

## 6. Cloudflare Tunnel

- The token is stored in `~/calibre-stack/cloudflared.token` (mode 600). `start-stack.sh` runs cloudflared only if that file exists.
- Never paste the token into a document or chat. If it was pasted anywhere, delete it there.
- Public hostnames (Cloudflare dashboard → Tunnels → Public Hostnames):
  - `books.pensandpixels.com` → type **HTTP**, `127.0.0.1:8083`
  - `sync.pensandpixels.com` → type **HTTP**, `127.0.0.1:8081`
- The services speak plain HTTP. Setting them to HTTPS gives a 503 and "TLS handshake timeout" in the cloudflared log.
- DNS move to Cloudflare: import the zone file with "Proxy imported DNS records" **unticked**. Then change the nameservers at InMotion.

## 7. Xteink X4 Pro (XT Licorice, v 1226122601)

**OPDS catalog** (Add catalog):
- URL: `https://books.pensandpixels.com/opds` (try a trailing slash if it fails)
- Expand "Account and password (optional)" and use the reader account, then tap Test, then Save.

**KOReader Sync:**
- Sync server: `https://sync.pensandpixels.com`, plus username and password.
- Use **Save account** for an existing user. **Create account** only works while registration is temporarily enabled.
- Check the typed text carefully. A typo in the server, username or password was the cause of the earlier errors, and small e-ink type makes that easy to miss.

**Temporarily enable registration** (only if the reader must create the account):
```
sed -i 's|^  KOSYNC_DB=/srv/stack/kosync/kosync.db \\$|  KOSYNC_DB=/srv/stack/kosync/kosync.db KOSYNC_ALLOW_REGISTRATION=1 \\|' ~/calibre-stack/bin/start-stack.sh
~/calibre-stack/bin/stop-stack.sh
~/calibre-stack/bin/start-stack.sh
```

**Turn registration back off** (do this right after):
```
sed -i 's| KOSYNC_ALLOW_REGISTRATION=1 \\$| \\|' ~/calibre-stack/bin/start-stack.sh
~/calibre-stack/bin/stop-stack.sh
~/calibre-stack/bin/start-stack.sh
```

If the device still can't connect, check Cloudflare dashboard → Security → Events for blocked requests.

## 8. kosync endpoints

- `/healthcheck` works in a browser and returns `{"state":"OK"}`.
- `/users/create` is disabled unless registration is on.
- `/users/auth`, `PUT /syncs/progress` and `GET /syncs/progress/<doc>` need the headers `x-auth-user` and `x-auth-key` (the MD5 hex of the password).
- Check saved progress:
  ```
  curl -s https://sync.pensandpixels.com/syncs/progress/BOOKID -H "x-auth-user: USER" -H "x-auth-key: KEY"
  ```

## 9. Syncthing

- The laptop's Calibre library folder is **Send Only**.
- The phone's folder (`~/calibre-library`) is **Receive Only**.

## 10. Themes and custom CSS

- Built-in themes are Standard and caliBlur. Change the theme under Admin → Edit UI Configuration → View Configuration → Theme.
- Stock Calibre-Web has no custom CSS box. To use your own CSS, keep it in `~/calibre-stack/my-theme.css` and apply it (and re-apply after any upgrade):
  ```
  ~/calibre-stack/bin/in-distro.sh sh -c 'F=$(find /srv/stack/venv -name caliBlur_override.css | head -1); sed -i "/MY-THEME-START/,/MY-THEME-END/d" "$F"; { echo "/* MY-THEME-START */"; cat /srv/stack/my-theme.css; echo "/* MY-THEME-END */"; } >> "$F"; echo patched "$F"'
  ```
- Undo it:
  ```
  ~/calibre-stack/bin/in-distro.sh sh -c 'F=$(find /srv/stack/venv -name caliBlur_override.css | head -1); sed -i "/MY-THEME-START/,/MY-THEME-END/d" "$F"; echo reverted "$F"'
  ```
- Set the theme to caliBlur and hard-refresh the page. If you don't see a change, restart with `stop-stack.sh` and `start-stack.sh`.
- Community option: theme.park re-skins caliBlur, but its setup is written for Docker and its "Trusted Hosts" step wasn't found in this version.

## 11. Cautions

- Termux and Ubuntu are separate shells. Commands starting with `~/calibre-stack/bin/` run in Termux. Commands inside `in-distro.sh bash` run in Ubuntu.
- Keep registration off, and anonymous browsing off, since the server is reachable from the internet.
- Claude can't reach Termux. Paste command output into the chat when you need help.

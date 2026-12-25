# Security

[← Back to README](../README.md)

These scripts run as root on a production server, so you should be able to check what
they do instead of trusting them. This page lists every system-wide change, every
external download and how it is verified, what the toolkit never does, and what it
does **not** protect against.

- [Verify before you run](#verify-before-you-run)
- [What the installer changes on your server](#what-the-installer-changes-on-your-server)
- [External downloads](#external-downloads)
- [What the toolkit never does](#what-the-toolkit-never-does)
- [What it protects, and what it does not](#what-it-protects-and-what-it-does-not)
- [Reporting a vulnerability](#reporting-a-vulnerability)
- [Isolation](#isolation)
- [Master password](#master-password)
- [Network exposure](#network-exposure)
- [Nginx hardening](#nginx-hardening)
- [Database manager, list_db and dbfilter](#database-manager-list_db-and-dbfilter)
- [Production checklist](#production-checklist)

---

## Verify before you run

1. **Use a tagged release**, not the moving `main` branch, and check the files
   against the release's `SHA256SUMS`:

   ```bash
   git clone --branch 3.3.2 https://github.com/IbrahimAljuhani/InstallOdooScript.git
   cd InstallOdooScript
   sha256sum -c SHA256SUMS            # every line must say OK
   git verify-tag 3.3.2               # if the tag is signed (shows "Good signature")
   ```

2. **Read the scripts.** They are plain Bash, with no compiled or obfuscated parts and
   no code downloaded from the project at run time.
3. **Preview with `--dry-run`.** It shows every step without changing anything:

   ```bash
   sudo ./install_odoo.sh --dry-run
   sudo ./delete_odoo.sh --instance <name> --dry-run
   ```

4. **Try it on a disposable server first**, as you would with any tool that runs as
   root.

Never pipe these scripts from the internet into a shell (`curl … | bash`).

## What the installer changes on your server

Files that belong to one instance are listed in
[reference.md](reference.md#file-locations) and are removed by `delete_odoo.sh`.
These changes are **server-wide**:

| Area | Change | Reverted by `delete_odoo.sh` |
|---|---|---|
| Packages | `apt-get update`, `full-upgrade` and `autoremove` of the whole system, then build tools, fonts and libraries for Odoo | No |
| APT sources | PostgreSQL (PGDG) repository with its signing key in `/usr/share/keyrings/postgresql.gpg`; NodeSource repository for Node.js 22 | No |
| PostgreSQL | PostgreSQL 16 installed if missing. Default configuration: local connections only | No |
| Node.js | `rtlcss` installed globally with npm (Odoo needs it for right-to-left languages) | No |
| wkhtmltopdf | Package `wkhtmltox` (shared by all instances) | No |
| Nginx *(with `--nginx`)* | Installed if missing. In `nginx.conf`: `server_tokens off` and `client_max_body_size 1G`. Ubuntu's `default` site is disabled and replaced by `000-default-block`. Shared files in `conf.d/` (see [reference.md](reference.md#file-locations)) | The instance's site; `ws_upgrade_map.conf` when no instance is left. The other shared files and `nginx.conf` settings stay |
| UFW *(with `--nginx`)* | Your SSH port(s) are allowed first, then UFW is enabled. 80/443 are opened (or limited to Cloudflare), and the Odoo port is denied | The instance's port rule |
| UFW *(without `--nginx`)* | Only if UFW is already active: the instance's HTTP port is allowed *(from 3.3.1)*. UFW is never turned on | The instance's port rule |
| Certbot *(with `--ssl`)* | Certificate for the domain; renewal by Certbot's own systemd timer | The certificate, unless `--keep-db` is used or another site uses it. Certbot itself stays |
| Tools | `/usr/local/lib/odoo-manage/` and the command `/usr/local/sbin/odoo-manage` | No |
| Root files | `/root/odoo-secrets.txt`, `/root/odoo-installs/`, `/root/odoo-backups/` (all root-only) | Kept on purpose |

It does **not** change SSH settings, users other than the instance user, the kernel,
or other Nginx sites.

`full-upgrade` updates every package on the server. If other services run on the same
server, update it yourself first and review what will change.

## External downloads

| Source | What | How it is verified |
|---|---|---|
| Ubuntu archive | System packages | APT signatures (Ubuntu keys) |
| `apt.postgresql.org` | PostgreSQL 16 | APT signatures (PGDG key from `postgresql.org`, over HTTPS) |
| `deb.nodesource.com` | Node.js 22 | APT signatures. The NodeSource key is downloaded over HTTPS and **its fingerprint is pinned in the script** (`6F71F525…9B1BE0B4`): another key is refused. It is kept in its own keyring. No setup script runs *(from 3.3.1)* |
| `registry.npmjs.org` | `rtlcss` | HTTPS and npm's integrity checks |
| `github.com/wkhtmltopdf` | wkhtmltopdf 0.12.6.1-3 | **sha256 pinned in the script**: a different file is refused |
| `github.com/odoo/odoo` | Odoo source (branch of the chosen version) | HTTPS (official repository) |
| `github.com/OCA/queue` | `queue_job` *(optional)* | HTTPS (official OCA repository) |
| `pypi.org` | Python packages from Odoo's `requirements.txt` (exact versions) | HTTPS and pip's checks |
| `cloudflare.com/ips-v4`, `ips-v6` | Cloudflare ranges *(Cloudflare lock only)* | Each line must be a valid CIDR; an incomplete list is refused |
| Let's Encrypt | Certificate *(with `--ssl`)* | ACME protocol |
| `odoo.ia.sa/news.json` | Odoo security alerts *(only when you run `odoo-manage alerts`)* | HTTPS. Read as data and never executed: texts are stripped of control characters, links outside `odoo.ia.sa` are not shown, and the fix command is built by the tool, not taken from the file |

## What the toolkit never does

- **No telemetry.** It sends nothing about you or your server to the project or to
  anyone else. The only outbound connections are the downloads above. Reading the
  alerts is a plain download, the same as opening the page in a browser: the website
  sees your server's IP address and nothing else, and it happens only when you ask.
- **Passwords stay on the server.** They are written only to root-only files and
  shown once on screen.
- **No remote control.** No extra SSH keys, users, cron jobs or services beyond
  those listed on this page and in [reference.md](reference.md).
- **Nothing outside its own instances is deleted.** Deletion requires four files
  created by the installer, and system folder names are refused.

## What it protects, and what it does not

**Protected:**

- The server's IP behind Cloudflare (80/443 only from Cloudflare's ranges, with the
  lock).
- The Odoo database manager blocked from the internet; the Odoo port not reachable
  from outside.
- Instances isolated from each other (users, database roles, files).
- Restore without risk to the current database; deletion only of the toolkit's own
  instances.
- The real visitor IP for logs and Odoo's login protection.

**Not protected (your responsibility):**

- **Odoo updates.** The source stays at the commit cloned at installation. Odoo
  publishes security fixes on each branch; check regularly with
  `sudo odoo-manage update-odoo --instance <name>`
  ([details](odoo-manage.md#odoo-itself)).
- **Off-site backups.** `odoo-manage` backups are stored on the same server. Copy them
  elsewhere: a disk failure or a compromised server loses both.
- **Weak user passwords, third-party modules and Odoo's own vulnerabilities.**
- **The operating system and SSH.** Automatic security updates, SSH keys, fail2ban
  and swap: see [Preparing a new server](server-preparation.md).
- **Brute force on the login page** beyond Odoo's built-in cooldown. Cloudflare rate
  limiting rules can add a layer.
- **The master password** is stored in plain text in the instance config, which is
  readable by root and the instance user.

## Reporting a vulnerability

Please do not open a public issue. See [SECURITY.md](../SECURITY.md).

## Isolation

Each instance gets its own:

- **Linux user** (a system account without a password, home `/<instance>`);
- **PostgreSQL role**, which owns only its own databases;
- **Python venv**, Odoo source and custom addons folder;
- **config** (`/etc/<instance>-server.conf`, mode `640`, readable only by root and
  the instance), **service**, log folder and Nginx site.

A compromised or broken instance cannot read another instance's files or databases.

The installer and `delete_odoo.sh` act only on names confirmed to be Odoo instances
created by this toolkit (four files must exist; see
[deleting.md](deleting.md#safety-checks)). An unrelated system user is never deleted.

## Master password

The master password protects Odoo's database manager (create, duplicate, drop,
restore databases).

- A random 20-character password is generated for each instance.
- It is shown once at the end of installation and appended to `/root/odoo-secrets.txt`
  (mode `600`). It is **not** stored in the manifest.
- If you saved the installer output (for example with `| tee install.log`), delete
  that file: it contains the password.
- **Stored hashed in the config** *(from 3.3.0)*. `admin_passwd` holds a
  `pbkdf2-sha512` hash, the format Odoo writes itself when you change the password in
  the database manager. Reading `/etc/<instance>-server.conf` (for example from a
  config backup) does not reveal the password. You still type the normal password
  in the database manager.
- **Older servers:** `sudo odoo-manage master-password --instance <name> --hash`
  stores the current password hashed, without changing it. The security report warns
  while it is in plain text.
- Rotate it with `sudo odoo-manage master-password --instance <name>`. The new one is
  also stored hashed.

`odoo-manage create-db` also replaces the default `admin/admin` user password with a
random one, saved in the same file.

## Network exposure

| Layer | Setting |
|---|---|
| Odoo | `http_interface = 127.0.0.1` behind Nginx (`0.0.0.0` without Nginx) |
| UFW | The Odoo port is denied when Nginx is used |
| UFW | Your real SSH port(s) are detected (`sshd -T`, `ss`, `ssh.socket`) and allowed before the firewall is enabled |
| UFW | With the Cloudflare lock, 80/443 accept only Cloudflare's ranges; see [cloudflare-ssl.md](cloudflare-ssl.md) |
| Nginx | A default site answers any request for an unknown host or the bare IP with `444` (connection closed) |
| Nginx | Behind Cloudflare, the real visitor IP is taken from `CF-Connecting-IP`, trusted only from Cloudflare's ranges. Logs and Odoo's login protection see the real client. |

Instance names that are system folders (`var`, `opt`, `home` …), or whose `/<name>`
already exists, are refused by all three scripts. The home folder `/<name>` is
re-owned and later deleted with the instance, so such a name would damage the system.

## Nginx hardening

The generated site and the global Nginx settings include:

- **Version hidden.** `server_tokens off`. The `Server` header is removed entirely
  when the `headers-more` module is available. Error pages for blocked paths and for
  Odoo being down are plain text, without the Nginx signature.
- **Database manager blocked:** `location ~* ^/web/database { return 403; }` covers
  `/web/database/manager`, `/selector`, `/create`, `/backup` …
- **Sensitive files blocked:** `.env`, `.git`, `.sql`, `.conf`, `.bak`, `.log`,
  `.sh` … return `404`.
- **Host check.** Requests with another `Host` header are dropped (`444`).
- **Login rate limit** *(from 3.3.0)*. Each visitor IP may send 10 login attempts
  at once, then 10 per minute. After that it gets `429` (plain text) for a few seconds.
  - **Covered:** login, the 2FA code, sign-up, password reset, `/web/session/authenticate`
    and `/xmlrpc/2/common` (also its older form `/xmlrpc/common`).
  - **Only POSTs count**, so opening pages is never limited.
  - **Not covered:** `/xmlrpc/2/object` and `/jsonrpc`, which integrations call many
    times a minute; limiting them would break integrations.
  - **Change or remove it:** `odoo-manage login-limit --rate R` or `--off`. Servers
    installed before 3.3.0 get it with `sudo odoo-manage login-limit --instance <name>`.
  - **Behind Cloudflare** it needs the real visitor IP: use the Cloudflare lock, or
    run `cf-refresh`. Otherwise every visitor shares Cloudflare's addresses and the
    same limit.
  - **One office, one IP:** colleagues behind one IP share the limit. If many of them
    log in within the same minute, raise it with `--rate 30`.
- **Security headers.** Each appears once, including on static files:
  - `X-Frame-Options: SAMEORIGIN`
  - `X-Content-Type-Options: nosniff`
  - `Referrer-Policy: strict-origin-when-cross-origin`
  - `Strict-Transport-Security` (after the certificate is issued)
- **Proxy settings.** `proxy_mode = True` is set in Odoo, so the real client IP and
  scheme are used. `X-Powered-By` is hidden.

Check:

```bash
curl -s -o /dev/null -w '%{http_code}\n' https://erp.example.com/web/database/manager   # 403
curl -sI https://erp.example.com/web/login | grep -iE '^(server|strict-transport)'
# login limit: the last attempts return 429
for i in $(seq 1 15); do curl -s -o /dev/null -w '%{http_code} ' -X POST https://erp.example.com/web/login; done; echo
```

## Database manager, list_db and dbfilter

Nginx already blocks the database manager from the internet. For defence in depth:

```bash
sudo odoo-manage list-db  --instance prod --off                 # list_db = False
sudo odoo-manage dbfilter --instance prod --value '^mycompany$' # serve one database
```

- With `list_db = False` Odoo hides the database selector and manager.
- With one database per instance, `dbfilter = ^<database_name>$` makes Odoo ignore
  any other database. Use the **database** name, not the instance name.
- For one database per domain, `^%d$` matches the domain's first label
  (`erp.example.com` → database `erp`).

Create, copy, import and export databases with `odoo-manage` instead of the web
manager. If you need the web manager, `odoo-manage db-manager --open` opens it for
your IP only and closes it again automatically
([details](odoo-manage.md#web-database-manager-temporarily)).

## Production checklist

```
[ ] HTTPS works and the certificate renews
      sudo certbot renew --dry-run
[ ] Cloudflare proxy ON and SSL mode Full (strict)          (if using Cloudflare)
[ ] Database manager returns 403
      curl -s -o /dev/null -w '%{http_code}' https://<domain>/web/database/manager
[ ] list_db off and dbfilter set
      sudo odoo-manage security --instance <name>
[ ] Odoo port not reachable from outside
      sudo ufw status | grep <port>            → DENY
[ ] admin password changed after the first login
[ ] Master password stored safely; installer output files deleted
[ ] Automatic backups scheduled, and copied off the server
      sudo odoo-manage schedule --instance <name> --daily
[ ] Automatic OS security updates, and no daily "apt upgrade && reboot" cron job
      sudo dpkg-reconfigure unattended-upgrades
[ ] SSH: keys only, no root login; fail2ban running; swap present
      see server-preparation.md
[ ] Firewall reviewed
      sudo ufw status verbose
```

`sudo odoo-manage security --instance <name>` checks most of these in one report:
the instance first, then the server (SSH, fail2ban, updates, reboot, swap). The
server checks only report; fix them with [Preparing a new server](server-preparation.md).

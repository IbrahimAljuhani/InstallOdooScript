# Changelog

## 3.3.2 — 2026-12-25

Two hardening fixes; no new features.

**Existing servers:** copy the new `odoo_manage.sh` into place (see
[odoo-manage → Installation](docs/odoo-manage.md#installation)). Nothing changes on
running instances. The installer change applies to new instances.

### Security
- **The installer checks the Cloudflare IP lists it downloads.** Every entry must be an
  address range, and the list must be complete enough; otherwise the built-in IPv4 list
  is used and IPv6 rules are skipped, as when the download fails. Before, the lists went
  unchecked into the firewall rules, the Nginx real-IP config and a Python check.
  `odoo-manage cf-refresh` already checked them this way. The Python check now reads
  the ranges from its environment, never from its own code.
- **odoo-manage creates the secrets file as root-only before writing to it.**
  `create-db` and `master-password` first create `/root/odoo-secrets.txt` with mode 600,
  as the installer does, instead of writing it and then changing its mode.

### Changed
- `ODOO-ASSISTANT.md`: day-to-day tasks (path D) start by checking that the user is
  logged in to the server, and give the `ssh` command first when not.

## 3.3.1 — 2026-12-25

Fixes and hardening; no new features.

**Existing servers:** copy the new `odoo_manage.sh` and `delete_odoo.sh` into place (see
[odoo-manage → Installation](docs/odoo-manage.md#installation)). Nothing changes on
running instances. The installer changes apply to new instances.

### Security
- **Node.js is installed from NodeSource's APT repository with its own signing key.**
  The installer no longer runs NodeSource's setup script as root
  (`curl … | sudo -E bash -`). The key goes in `/etc/apt/keyrings/nodesource.gpg`
  and is used for this repository only. Its fingerprint is pinned in the installer:
  a different key is refused and nothing is added. A
  `nodesource.list` left by the old script is replaced. When Node.js 22 and `rtlcss`
  are already installed (a second instance), the step is skipped.
- `rm -rf` on a variable now always stops on an empty value (`${var:?}`) in the three
  scripts, for example the instance's home and log folders in `delete_odoo.sh`.

### Fixed
- **Checks that read a command's output could give a wrong answer.** Under
  `pipefail`, `cmd | grep -q` fails when `grep` stops reading early and the command
  gets SIGPIPE, which happens with long outputs. This was the same bug as the
  instance count in the 3.3.0 delete dry-run. 14 such checks are fixed, among them:
  - whether an instance already exists (`systemctl list-unit-files`);
  - whether a port is in use (`ss`);
  - whether UFW is active and whether the Cloudflare lock is on.
- **The gevent/WebSocket port (HTTP port + 3) could collide with another instance.**
  The installer only warned and went on, so live chat and notifications broke on one
  of the two instances. Now both ports must be free, also against the ports in the
  configs of stopped instances, or the installer asks for another port
  (non-interactive: it stops before changing anything).
- **The interactive port question ignored the second answer.** After "Port … is
  already in use", the port typed at "Enter a different port" was asked for again.
- **An instance installed without Nginx was unreachable when UFW was active** (for
  example turned on by another instance with Nginx). The installer now allows the
  instance's HTTP port in that case. It still never turns UFW on by itself.
  `delete_odoo.sh` removes that rule with the instance.
- Removed unused code (`BACKUP_DIR` in the installer, `f2b` in the security report).

## 3.3.0 — 2026-12-16

Security, error logs, optional modules and AI assistants. Tested on Ubuntu 24.04 with
Odoo 18 and 19.

**Existing servers:** copy the new `odoo_manage.sh` and `delete_odoo.sh` into place (see
[odoo-manage → Installation](docs/odoo-manage.md#installation)). New installs get the
login limit and the hashed master password automatically. On instances installed
before 3.3.0, turn them on once:

```bash
sudo odoo-manage login-limit --instance prod
sudo odoo-manage master-password --instance prod --hash
```

### Added
- **`odoo-manage alerts`** (and **Security → Odoo security alerts** in the menu). It
  shows the active Odoo security alerts published on
  [odoo.ia.sa/en/news](https://odoo.ia.sa/en/news/) and marks each one:
  - ❌ affects an instance on this server, with the command that fixes it;
  - ✅ concerns other Odoo versions;
  - ⚠️ concerns an optional tool, so it matters only if you use it.

  It connects only when you run it. The file is read as data, never executed, and
  nothing about the server is sent. The security report reminds you of the command.
- **`odoo-manage logs --instance N [--errors] [--lines L]`** (and **Service control →
  Log errors only**). With `--errors` it shows only the errors from the last 5000
  lines of Odoo's log, each with its traceback. Identical errors are grouped with
  their count, first and last time, and databases. The health check points to it when
  it finds errors.
- **Login rate limit in Nginx**, on by default for new installs. Each visitor IP may
  send 10 login attempts at once, then 10 per minute; after that it gets HTTP 429 for
  a few seconds.
  - It covers login, the 2FA code, sign-up, password reset and API login.
  - Only POSTs count, so browsing is never slowed.
  - `odoo-manage login-limit --instance N [--rate R | --off]` adds it to existing
    servers or changes it (also **Security → Login rate limit** in the menu).
  - The security report shows whether it is on.
- **Master password stored hashed** (`pbkdf2-sha512`, Odoo's own format) in
  `/etc/<instance>-server.conf`. New installs and `master-password` do it
  automatically. `master-password --hash` (also **Security → 8** in the menu) converts
  an existing password without changing it. The plain text stays only in the root-only
  secrets file.
- **Optional modules from [odoo-addons](https://github.com/IbrahimAljuhani/odoo-addons)**
  (`odoo-manage addons`, also **Modules & Updates → 4 and 5** in the menu). odoo-addons
  is a separate repository of open-source modules, one branch per Odoo version. It is
  optional: nothing is downloaded until you open the list, and nothing is installed
  until you choose.
  - **The list:** the modules for the instance's Odoo version, where each one is
    installed, and whether an update is available.
  - **Install:** pick by number in the menu, or `--install NAME --db DB|--all`. It
    checks the Python packages and programs the module needs, backs up the database,
    installs, checks that the module really is installed, and rolls back if anything
    fails.
  - **Update:** `--update` shows what changed; with `--yes` it updates the installed
    modules with a backup and rollback.
- **Use it with an AI assistant** ([README → Using it with an AI assistant](README.md#using-it-with-an-ai-assistant)).
  - **The skill:** an agent skill, `skills/odoo-server-manager/SKILL.md`, that works
    in Claude Code, Codex and other assistants.
  - **What it teaches the assistant:** the toolkit's own command for each task, and
    its safety rules. The assistant looks at the server first and previews changes. It
    backs up before risky steps, asks before anything that cannot be undone, and never
    shows passwords.
  - **sudo:** the README explains the choice between running the commands yourself and
    allowing only `odoo-manage` without a password, with what that rule permits and how
    to remove it.
  - **On the website:** an index for AI tools at
    [odoo.ia.sa/llms.txt](https://odoo.ia.sa/llms.txt).
  - **In the release:** the skill is part of the release files from this version on.
- **`alerts` knows when you are already fixed.** An alert can give the time its fix
  reached each Odoo branch (`fixed_in`). Instances whose Odoo code is newer are shown
  as ✅ **Fixed**.

### Fixed
- **The installer no longer stops silently.** A failed command inside a step used
  to end the script with no message. It now says which step stopped.
- **A temporary Ubuntu mirror problem no longer ends the install at once.** This is
  the case where an update is listed but its file returns `404 Not Found`, which
  is often seen only over IPv6. The installer retries once over IPv4 after 60
  seconds. If that also fails, it explains that the mirror is being updated and
  that nothing of Odoo was installed yet.
- `delete_odoo.sh --dry-run` counted the instance being deleted among the "other
  instances still active".
- Log lines shown by the health check and the menu no longer pass terminal control
  characters through. A visitor could put them in a request path to change what the
  admin's terminal shows.
- The installer's **Production Hardening Checklist** no longer asks you to enable
  automatic OS updates when they are already on (the Ubuntu default). It checks
  `unattended-upgrades` the same way the security report does. When updates are off,
  it shows the right command: `apt install` if the package is missing, or
  `dpkg-reconfigure` if it is installed but turned off.
- **Boxes no longer cut long text.** Before, a line longer than the box ended in
  `...`. This happened to the path of the password file in the installer's
  **SECURITY REMINDER**, and could happen to the log path or domain of an instance
  with a long name, which then could not be copied. Now a long value moves to its own
  line below the label, and long text wraps at a space. This applies to
  `install_odoo.sh` and `delete_odoo.sh`.

## 3.2.0 — 2026-12-13

Updates, database tools and server checks in `odoo-manage`. Tested on Ubuntu 24.04
with Odoo 18. `install_odoo.sh` and `delete_odoo.sh` only change their version number.

Existing servers: copy the new `odoo_manage.sh` into place (see
[odoo-manage → Installation](docs/odoo-manage.md#installation)). Instances need no
change.

### Added
- **Safe updates in `odoo-manage`** (menu 5 and commands). They replace the usual
  manual commands, which ran the update while the service was up, without `-c` and
  without a backup.
  - `update-modules --db NAME|--all --modules LIST|all`: backs up the database(s),
    stops the service, updates with the instance's config file, starts the service
    and checks that Odoo answers.
  - `update-odoo`: shows the new commits of the Odoo branch and changes nothing.
    With `--yes` it backs up every database, moves the source to the latest commit
    (and the Python packages if `requirements.txt` changed), runs `-u all` and
    starts the service again.
  - On any failure the source goes back to the previous commit and the databases are
    restored from the backups taken just before.
- **Database tools in `odoo-manage`**, so Odoo's web database manager can stay blocked
  (menu 3 and commands):
  - `duplicate`: a copy of a database and its filestore while the original stays
    online, optionally neutralized.
  - `rename-db`: renames the database and its filestore and updates a `dbfilter`
    that named it.
  - `drop-db`: deletes a database and its filestore after typing its name, with a
    backup first by default.
  - `import`: loads an Odoo backup `.zip` (database manager / Odoo.sh) or a `.dump`.
    It refuses another Odoo major version and warns about Enterprise databases on a
    Community instance. With `--overwrite` it loads into a temporary database first.
  - `export`: writes an Odoo `.zip` with filestore into the admin's home, ready to
    download with `scp`.
  - `db-manager --open`: opens `/web/database` for your IP only, for 5–120 minutes.
    It closes automatically, also after a reboot.
- **Server checks in `odoo-manage security`.** A new **Server** section reports SSH
  password and root login, fail2ban, automatic security updates, cron jobs that
  upgrade or reboot the server, pending reboots, swap and the time zone. It only
  reports and never changes SSH settings.
- **New guide [Preparing a new server](docs/server-preparation.md):** admin user, SSH
  keys from Windows and Linux, turning off password and root login (and why the file
  is named `00-`), fail2ban, automatic updates instead of a reboot cron job, time zone
  and swap.

### Fixed
- A restore stopped by an error or Ctrl+C no longer leaves an incomplete temporary
  database behind; it is removed automatically.
- If the filestore cannot be unpacked during a restore (disk full), the restored
  database is kept and a warning is shown, instead of stopping with the service down.
- `odoo-manage --help` and `odoo-manage -h` show the help. Before, they stopped with
  "Unknown command" (only `odoo-manage help` worked).

## 3.1.1 — 2026-12-13

Bug fixes. Tested on Ubuntu 24.04 with Odoo 18, 19 and 20.

**Existing instances are not changed.** An instance installed with 3.1.0 keeps
`db_maxconn = 16`. On a large server (many workers) either reinstall it
(`delete_odoo.sh --keep-db`, then `install_odoo.sh` with the same name) or edit
`/etc/<instance>-server.conf` so that `(workers + 1) × db_maxconn + db_maxconn_gevent`
stays below PostgreSQL's `max_connections − 15` (100 − 15 = 85 by default), for
example `db_maxconn = 4` and `db_maxconn_gevent = 16` with up to 16 workers, then
restart the service. See [Database connections](docs/installation.md#database-connections).

### Fixed
- **PostgreSQL connections on large servers.** Each worker could keep up to 16
  connections, so a 16-CPU server (33 workers) could ask for about 560 connections
  while PostgreSQL accepts 100, and fail with "too many connections" under load.
  The installer now gives each instance a share of `max_connections` (minus 15 kept
  free) and sets `db_maxconn` (4–16) and `db_maxconn_gevent` (8–32) to fit it.
  In `auto` mode the worker count is lowered when needed (at most 15 for one
  instance with PostgreSQL's default). Threaded mode also gets a `db_maxconn`.
  The summary shows the result as **DB Connections**.
  Tested with 200 requests (50 at a time): all succeeded, with 14 connections in use.
- `odoo-manage` mistook the installer's self-signed placeholder certificate (present
  on every Nginx site until Let's Encrypt replaces it) for real SSL: `create-db`
  printed an `https://` link and `status` showed "HTTPS enabled" and a certificate
  expiry date on instances without SSL. Only a real certificate counts now.
  `delete_odoo.sh` showed "SSL Enabled: Yes" for the same reason.
- Ctrl+C during the installation printed misleading errors ("Failed to clone Odoo —
  the branch may not exist", "[FATAL] Script aborted unexpectedly"). It now says
  **Installation interrupted (Ctrl+C) during: <step>**. A failed clone no longer
  leaves a partial source folder that the next run would skip.
- Two installations started at the same time could fight over apt, ports and the
  connection budget. A second run now stops with "Another installation is already
  running".

### Changed
- `delete_odoo.sh --backup` no longer archives the Odoo source, the Python venv and
  the pip cache (often 1–2 GB that `install_odoo.sh` re-creates). `home.tar.gz` now
  holds the filestore and custom addons; the Odoo branch and commit are recorded in
  `source.txt`.
- `delete_odoo.sh` deletes the instance's Let's Encrypt certificate (`certbot
  delete`). It is kept with `--keep-db`, because a reinstall uses it again, and when
  another site uses the same certificate.
- The DRY-RUN and WARNING boxes of `delete_odoo.sh` use the same aligned frames as the
  rest; the warning now says what `--keep-db` keeps.

## 3.1.0 — 2026-12-09

### Added
- **Odoo 20.0** support (Community). Supported versions: 17.0, 18.0, 19.0, 20.0.
- Odoo ↔ Python compatibility check (from each branch's `release.py`):
  17/18/19 need Python 3.10+, 20 needs Python 3.12+ (Ubuntu 24.04+).
  Interactive mode re-prompts; non-interactive mode stops with a clear error.
  Warning on Python 3.14+ (possible source builds).
- `--no-cloudflare` / `--cloudflare` flags. Cloudflare-only firewall lock is now
  applied **only when a real domain is used**; raw-IP installs open 80/443 normally.
  Interactive mode asks whether the domain is proxied through Cloudflare.
- Warning before opening 80/443 when another instance already locked them to Cloudflare.
- Cloudflare lock is now applied **after** the Let's Encrypt certificate, so the
  certificate is issued whether the orange cloud is ON or temporarily OFF during
  setup. Proxy OFF at install is no longer treated as an error: the script prints a
  reminder to turn the orange cloud ON after installation. Renewals run with the
  proxy ON (from Cloudflare IPs), which the lock allows.
- `--no-wkhtmltopdf` flag.
- Domain validation (hostname or IP) before it reaches the Nginx config.
- **Odoo workers (prefork mode)** — `--workers auto|0|N`. `auto` (default) sizes
  workers from CPU (2×CPU+1) and RAM (~350 MB per worker after 1 GB reserved), shared
  with the other Odoo instances on the server; falls back to 0 (threaded) on small
  servers and always without Nginx. Prefork also sets `max_cron_threads = 1`,
  `limit_time_cpu = 600`, `limit_time_real = 1200` (Odoo's 60/120 s defaults kill
  large PDF reports and imports). Shown in the summary and the manifest.
- Manifest fields: `workers`, `gevent_port`, `cloudflare_lock`, `wkhtmltopdf`, `script_version`.
- **`odoo_manage.sh` — instance manager** (installed as `sudo odoo-manage`). Running it
  without arguments opens a numbered menu, and the same actions are available as
  commands for cron. Phase 1 covers:
  - **Status and health.** Service, port, HTTP response, RAM and disk, databases and
    filestore, SSL expiry, age of the last backup, recent log errors.
  - **Service control.** Start, stop and restart, plus the live log.
  - **Databases.** List them, or create one with `queue_job` added automatically. The
    service is stopped while a database is created. Demo data is skipped, and the
    `admin/admin` password is replaced with a random one, saved in
    `/root/odoo-secrets.txt`.
  - **Backup.** One `pg_dump -Fc` per database plus its filestore, with sha256
    checksums, a free-space check and rotation (`--keep`). Backups are stored under
    `/root/odoo-backups/<instance>/<db>/<timestamp>/`.
  - **Restore.**
    - Restores under a new name or over an existing database. Overwriting requires
      typing the name, and a safety backup is offered first.
    - Refuses a backup from a different Odoo major version.
    - A copy under a new name gets a new `database.uuid`.
    - Optional `neutralize` for test copies.
  - **Automatic backups.** A daily or weekly systemd timer per instance.
  - **Security.** A security report, `list_db` on/off, `dbfilter`, a new master
    password, and Cloudflare refresh. The refresh adds newly published Cloudflare
    ranges to the 80/443 lock; stale ranges are removed only on request.
  - **Delete.** Delegates to `delete_odoo.sh`, and also removes the instance's backup
    schedule.
- `install_odoo.sh` installs the manager and lists `odoo-manage` commands, including
  first-database creation, under "Quick commands".

### Fixed
- **Critical — dangerous instance names.** The instance home is `/<name>`. A name such
  as `var`, `opt`, `home` or `srv` passed validation:
  - the installer then ran `chown -R` on that system directory (breaking PostgreSQL
    and the whole server);
  - `delete_odoo.sh` would later have run `rm -rf` on it.

  System directory names, and any name whose `/<name>` already exists, are now refused
  by all three scripts.
- **Failed installations can be cleaned up.** An installation that stopped halfway
  left a user and a role, but no config. It could be neither reinstalled ("user
  exists") nor deleted ("not an instance"). The installer now marks unfinished
  installations, so:
  - `delete_odoo.sh` cleans them up;
  - the interactive installer offers to clean up and install again;
  - a failed run prints the cleanup command.
- **Real visitor IP behind Cloudflare.** Nginx and Odoo saw Cloudflare's IP for every
  request, so the logs were useless. Odoo's per-IP login protection could also lock
  out real users who shared a Cloudflare edge with an attacker.
  - `/etc/nginx/conf.d/cloudflare_realip.conf` now takes the IP from `CF-Connecting-IP`,
    trusted only from Cloudflare's ranges.
  - `odoo-manage cf-refresh` keeps the list current and adds it to existing servers.
  - The security report checks it.
- **`odoo-manage restore --overwrite` no longer drops the database first.** The backup
  is restored into a temporary database and verified, and only then swapped in. A
  failed restore leaves the current database untouched.
  - The filestore is replaced the same way.
  - It is extracted on the same disk, no longer in `/tmp`.
- **Restore verification.** Any `pg_restore` error other than the harmless extension
  comment now fails the restore. Previously, a partial restore could pass as long as
  the `base` module row existed.
- **Prefork memory and connection limits.**
  - Odoo's default memory limits (2 GB soft / 2.5 GB hard **per worker**) did not
    match the worker sizing, and could exhaust the RAM.
  - `db_maxconn` 64 × every process far exceeded PostgreSQL's
    `max_connections = 100`.
  - Now `limit_memory_soft = 600 MB`, `limit_memory_hard = 1.6 GB` (Odoo's
    documented values) and `db_maxconn = 16`.
- `delete_odoo.sh` no longer clears the screen when called by the installer or
  `odoo-manage`.
- **wkhtmltopdf package is verified.** Its sha256 is pinned (the 0.12.6.1-3 release is
  final). A replaced or corrupted download is not installed as root.
- **No predictable paths in `/tmp`.** The installer now keeps its temporary files
  (requirements, the wkhtmltopdf package, the queue_job clone) in a private,
  randomly named directory, removed on exit, also when the installation fails.
- The installer now waits until Odoo really accepts connections before reporting
  success. "Service active" only meant the process had started; on the first start
  Odoo still compiles its source tree for several seconds.
- `odoo-manage dbfilter`: values with a backslash (for example `^shop\.example$`, which
  the menu creates for database names with a dot) were written without it.
- `longpolling_port` → `gevent_port` (the alias was removed in Odoo 18, so every
  instance silently fell back to port 8072).
- `http_interface` is now always written: `127.0.0.1` behind Nginx, `0.0.0.0` without
  (Odoo 20 defaults to `127.0.0.1`, which made non-Nginx installs unreachable).
- queue_job `server_wide_modules` kept the version defaults; on 19/20 it now includes
  `rpc` (previously the external XML-RPC/JSON-RPC API was disabled).
- Python 3.10 pip fixes (gevent/greenlet/cbor2) now target only the exact Python 3.10
  pinned lines and keep environment markers — official pins on Python 3.12+ are untouched.
  Also applies to Odoo 19 on Ubuntu 22.04 (was missing before).
- wkhtmltopdf: the "built-in PDF renderer" claim was wrong — wkhtmltopdf is the only PDF
  engine in Odoo 17–20. Now installed by default, also on Ubuntu 24.04 (jammy build via
  `apt-get install ./pkg.deb`, gdebi no longer needed). Skipped if already installed.
- Non-interactive mode no longer overwrites an existing instance (config + master
  password) and fails if the HTTP port is in use.
- Unknown CLI options and options missing their value now fail with a clear message
  instead of being silently ignored.
- `--ssl` with an IP address is rejected (Let's Encrypt cannot issue for IPs).
- UFW no longer risks an SSH lockout: the real SSH port(s) are detected
  (`sshd -T`, `ss`, `ssh.socket`) and allowed before the firewall is enabled or changed
  (previously only port 22 was allowed).
- Dry-run no longer prints a fake "Installation Complete" box with an empty master
  password — it ends with a "DRY RUN COMPLETE" notice.
- Master password row no longer breaks the summary box; reminder now says to delete
  any saved copy of the output (e.g. `| tee` log files).
- `apt` → `apt-get` in all scripted calls (no more "unstable CLI" warnings).
- Extra pip packages (qifparse, python-escpos) installed after Odoo's requirements, so
  Odoo's pinned Pillow/qrcode are not installed-then-downgraded.
- **Databases are found by owner, not by name.** Odoo databases get any name from the
  web UI; previously only a database named after the instance was backed up/dropped, so
  real databases were silently skipped and the PostgreSQL role was left behind.
  `delete_odoo.sh` now backs up (`pg_dump -Fc`, one `db_<name>.dump` per database) and
  drops every database owned by the instance role, then drops the role.
- `delete_odoo.sh` aborts the deletion if the requested backup failed.
- Backup directory permissions: 700 for the directory, 600 for files (was `chmod -R 600`).
- UFW: no more "Could not delete non-existent rule" noise / false "rule removed" report.
- `delete_odoo.sh`: new `--keep-db` (keeps role, databases and moves the filestore aside;
  `install_odoo.sh` restores it on reinstall). Unknown options now fail.
- Reinstall flow in `install_odoo.sh` now calls `delete_odoo.sh` instead of a duplicated
  (and buggy) copy of the deletion logic.
- **Nginx version was exposed**: Ubuntu's `nginx.conf` contains `# server_tokens off;`
  (commented) and the grep matched the comment, so the directive was never enabled.
  Now uncommented/added correctly. The `Server` header is removed with the
  headers-more module when available, and blocked paths / 50x errors return
  plain-text bodies without the Nginx signature.
- `delete_odoo.sh`: "integer expression expected" when removing the last instance
  (`grep -c … || echo 0` printed `0` twice).
- `delete_odoo.sh`: `/root/odoo-backups` itself is now `700` as well.
- Nginx: `/websocket` goes to the gevent port in prefork mode (the main port cannot
  serve it there) and to the main port in threaded mode. The obsolete `/longpolling`
  location was removed (replaced by `/websocket` since Odoo 16). The HTTP-only server
  block now proxies `/websocket` too (live features failed on Nginx installs without SSL).
- `delete_odoo.sh` reads `gevent_port` (falls back to `longpolling_port` for old installs).
- Hardening checklist suggested `dbfilter = ^<instance>$`. Databases can have any name,
  so following it literally hid the real database. It now says `^<database_name>$`.
- Nginx: `X-Frame-Options` and `X-Content-Type-Options` were sent twice (once by Odoo,
  once by Nginx). Odoo's copy is now hidden so each header appears once.
- `ufw deny <port>` no longer prints stray "Rule added" lines during install.
- "Quick commands": the log command now points to the Odoo log file. The old
  `journalctl` command showed almost nothing, because Odoo logs to the file.

### Changed
- **Security transparency:**
  - `docs/security.md` now lists every server-wide change, every external download and
    how it is verified, what the toolkit never does, and what it does not protect
    against.
  - New `SECURITY.md` with private vulnerability reporting.
  - Releases ship a `SHA256SUMS` file, and README explains how to verify a release
    before running it.
  - `.gitattributes` keeps the scripts LF on every checkout.
  - "Professional Edition" removed from the banners.
- Summary boxes are drawn by shared helpers. Rows, titles and borders now line up
  (the right border was off by one or two characters), and long values are shortened
  instead of breaking the frame.
- New colour theme matching Odoo: purple frames and steps, teal for success, grey
  labels. The old dark blue was hard to read on dark terminals.
- Colours are turned off automatically when the output is not a terminal (`| tee`,
  systemd timers), so saved logs have no escape codes. `NO_COLOR` turns them off
  everywhere ([no-color.org](https://no-color.org)).
- Documentation:
  - README shortened to an overview and a quick start.
  - Details moved to `docs/`: installation, Cloudflare & SSL, odoo-manage, deleting,
    security, queue_job & PDF, operations, troubleshooting, reference, ZATCA.
  - Outdated content was corrected, such as the "built-in PDF renderer", "19.0 beta",
    the old backup layout and `journalctl` for logs.
- Node.js 20 (EOL April 2026) → Node.js 22 LTS.
- Python requirements are read from the cloned source tree instead of a second download.
- queue_job: installs its Python deps (`requests`, `openupgradelib`).
- System packages: added `libmagic1` (python-magic, Odoo 19+), `libxml2-dev`,
  `libffi-dev`, `libssl-dev`; fonts from Odoo's `debian/control` (`fonts-noto-core`
  for Arabic PDFs, `fonts-inconsolata`, `gsfonts`) installed when available;
  removed `gdebi`, `lsb-base`, `apt-transport-https`.
- Removed the "19.0 is a development branch" warning.

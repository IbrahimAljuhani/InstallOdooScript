# odoo-manage — instance manager

[← Back to README](../README.md)

- [Installation](#installation)
- [The menu](#the-menu)
- [Commands](#commands)
- [Health check](#health-check)
- [Databases](#databases)
- [Updates](#updates)
- [Backups](#backups)
- [Restore](#restore)
- [Automatic backups](#automatic-backups)
- [Security](#security)
- [Security alerts](#security-alerts)
- [Deleting an instance](#deleting-an-instance)
- [Logs](#logs)

---

## Installation

`install_odoo.sh` installs the manager automatically when `odoo_manage.sh` sits next
to it:

| Path | Content |
|---|---|
| `/usr/local/sbin/odoo-manage` | The command (symlink) |
| `/usr/local/lib/odoo-manage/` | `odoo_manage.sh` and `delete_odoo.sh` |

To update the manager after downloading a new version:

```bash
sudo install -m 755 odoo_manage.sh /usr/local/lib/odoo-manage/odoo_manage.sh
sudo install -m 755 delete_odoo.sh /usr/local/lib/odoo-manage/delete_odoo.sh
```

Everything runs as root (`sudo`).

## The menu

```bash
sudo odoo-manage
```

Pick an instance, then:

```
   1) Status & Health check
   2) Service control
   3) Databases
   4) Backup & Restore
   5) Modules & Updates
   6) Security
   7) Nginx & SSL                 (coming in a later version)
   8) Performance                 (coming in a later version)
   9) Delete instance
   s) Switch instance     0) Exit
```

| Menu | Actions |
|---|---|
| 2 Service control | status, start, stop, restart, live log, last 100 log lines, log errors only |
| 3 Databases | list, create, duplicate, rename, delete, import (.zip / .dump), export (.zip), open the web database manager temporarily |
| 4 Backup & Restore | back up now (one or all databases), restore, list backups, schedule, clean old backups |
| 5 Modules & Updates | update modules in one or all databases, update Odoo's source, add or update modules from odoo-addons (optional) |
| 6 Security | security report, `list_db`, `dbfilter`, new master password, refresh Cloudflare ranges, Odoo security alerts, login rate limit |
| 9 Delete instance | delete, with optional backup and `--keep-db` |

## Commands

Every menu action is also a command, for scripts and cron:

```
sudo odoo-manage list
sudo odoo-manage status     --instance N
sudo odoo-manage start|stop|restart --instance N
sudo odoo-manage logs       --instance N [--errors] [--lines L]
sudo odoo-manage dbs        --instance N
sudo odoo-manage create-db  --instance N --db NAME [--login LOGIN]
sudo odoo-manage duplicate  --instance N --db NAME --to NEW [--neutralize]
sudo odoo-manage rename-db  --instance N --db NAME --to NEW
sudo odoo-manage drop-db    --instance N --db NAME [--no-backup] [--yes]
sudo odoo-manage import     --instance N --file FILE [--db NAME] [--overwrite] [--neutralize] [--yes]
sudo odoo-manage export     --instance N --db NAME
sudo odoo-manage db-manager --instance N (--open [--minutes M] [--ip IP] | --close | --status)
sudo odoo-manage update-modules --instance N (--db NAME | --all) --modules LIST|all
sudo odoo-manage update-odoo    --instance N [--yes]
sudo odoo-manage addons     --instance N [--install NAME[,NAME] (--db NAME | --all) | --update [--yes]]
sudo odoo-manage backup     --instance N (--db NAME | --all) [--keep K]
sudo odoo-manage backups    --instance N
sudo odoo-manage restore    --instance N --file DIR [--db NAME] [--overwrite] [--neutralize] [--yes]
sudo odoo-manage schedule   --instance N (--daily | --weekly | --off) [--keep K] [--time HH:MM]
sudo odoo-manage security   --instance N
sudo odoo-manage list-db    --instance N (--on | --off)
sudo odoo-manage dbfilter   --instance N (--value REGEX | --clear)
sudo odoo-manage master-password --instance N [--hash]
sudo odoo-manage cf-refresh [--prune]
sudo odoo-manage alerts     [--instance N]
sudo odoo-manage login-limit --instance N [--rate R | --off]
sudo odoo-manage delete     --instance N [--backup] [--keep-db] [--force] [--dry-run]
sudo odoo-manage help
```

## Health check

```bash
sudo odoo-manage status --instance prod
```

The check covers:

- service state and start-on-boot;
- HTTP port and web response;
- memory used by Odoo and the number of workers;
- available server RAM and disk usage;
- databases, their size, and the filestore size;
- days left on the SSL certificate;
- age of the last backup, and whether automatic backups are scheduled;
- errors in the last 2000 log lines.

## Databases

```bash
sudo odoo-manage create-db --instance prod --db mycompany
```

Creating a database:

1. stops the service while the database is created;
2. installs `base`, plus `queue_job` when the instance has it;
3. skips demo data;
4. replaces the default `admin/admin` password with a random one, prints it and saves
   it in `/root/odoo-secrets.txt`;
5. starts the service again.

Use `--login` to choose another administrator login. Change the password after the
first login.

Every database task below works from the server, so Odoo's web database manager can
stay blocked.

### Duplicate, rename, delete

```bash
# Test copy of the live database: no e-mails, no scheduled actions
sudo odoo-manage duplicate --instance prod --db mycompany --to mycompany_test --neutralize

sudo odoo-manage rename-db --instance prod --db mycompany_test --to staging
sudo odoo-manage drop-db   --instance prod --db staging
```

| Command | What it does |
|---|---|
| `duplicate` | Copies the database and its filestore while the original stays online. The copy gets a new `database.uuid`. |
| `rename-db` | Stops the service for a moment, renames the database and its filestore, and updates a `dbfilter` that named the old database. Users log in again. |
| `drop-db` | Asks you to type the name, backs the database up first (skip with `--no-backup`), then deletes the database and its filestore. |

### Import and export (Odoo .zip)

The `.zip` format is the one Odoo's database manager uses (`dump.sql`, `filestore/`,
`manifest.json`). Use it to move a database between servers, or from Odoo.sh.

```bash
# On your computer: copy the file to the server
scp mycompany.zip admin@203.0.113.10:~/

# On the server
sudo odoo-manage import --instance prod --file ~/mycompany.zip
sudo odoo-manage export --instance prod --db mycompany
```

Import:

- accepts a `.zip` (with filestore) or a `.dump` (pg_dump custom format, without
  filestore);
- refuses a backup from another Odoo major version, as `restore` does;
- warns when the database uses Odoo Enterprise and the instance has no enterprise
  addons;
- names the database as inside the backup, unless you give `--db`;
- replaces an existing database only with `--overwrite`, which loads into a temporary
  database first, so a failed import never changes the original;
- keeps the database identity (`database.uuid`), because an import is usually a move.
  With `--neutralize` it becomes a test copy with a new identity.

Export writes `<database>_<date>.zip` to `~/odoo-exports/` of the admin who ran
`sudo`, ready for `scp`, and prints the command to download it. The file contains all
the data, including password hashes: keep it private and delete it when done.

### Web database manager, temporarily

If you need Odoo's database manager in the browser, open it for your IP only:

```bash
sudo odoo-manage db-manager --instance prod --open            # 15 minutes
sudo odoo-manage db-manager --instance prod --open --minutes 30 --ip 198.51.100.7
sudo odoo-manage db-manager --instance prod --close
```

- Only your IP gets through. By default this is the IP of your SSH session. If the
  browser gets **403 Forbidden**, it uses another address (often IPv6): pass that one
  with `--ip`.
- It closes by itself when the time is up, even after a reboot. If `list_db` was off,
  it is switched on while the manager is open and off again afterwards.
- It needs Nginx. Behind the Cloudflare lock it needs the real-IP configuration
  (`sudo odoo-manage cf-refresh`).
- Cloudflare stops uploads above 100 MB, so use `import` for large backups.
- Without SSL the master password travels unencrypted. Use it only from a trusted
  network.

## Updates

### Modules

After you copy a new version of a module into `/<instance>/custom/addons`, update it:

```bash
sudo odoo-manage update-modules --instance prod --db mycompany --modules my_module
sudo odoo-manage update-modules --instance prod --all --modules sale,stock
sudo odoo-manage update-modules --instance prod --db mycompany --modules all
```

The steps, in order:

1. Checks that every module is installed in the database. New modules are installed
   from **Apps** (run **Update Apps List** first; it only shows in developer mode,
   `?debug=1`).
2. Backs up each database (refuses to continue if a backup fails).
3. Stops the service, so no user works on the database during the update.
4. Runs Odoo with the instance's config file (`-c`), so custom addons are found.
5. Starts the service and checks that Odoo answers.

If Odoo fails during the update, or does not start afterwards, every database is
restored from the backup taken in step 2 and the service is started again.

Installing an app from **Apps** needs no update command. Update only the modules
whose code changed; `all` takes much longer.

### Odoo itself

Odoo publishes fixes on the same version branch (for example `18.0`) almost every
day. Check what is new:

```bash
sudo odoo-manage update-odoo --instance prod
```

This shows the installed and the available commit, their dates, and a GitHub link
to the changes. It changes nothing. To apply:

```bash
sudo odoo-manage update-odoo --instance prod --yes
```

1. Backs up every database.
2. Stops the service and moves the source to the new commit. If `requirements.txt`
   changed, the Python packages are updated too.
3. Runs `-u all` on every database.
4. Starts the service and checks that Odoo answers.

If a step fails, the source goes back to the previous commit, the databases are
restored from the backups, and the service is started again.

The update refuses to run if files in the Odoo source were changed by hand, because
it would overwrite them. Keep your own modules in `/<instance>/custom/addons`. This
is a minor update on the same version; moving to a new major version (17 → 18) is a
migration and is not done here.

Only the Odoo Community source (`/<instance>/<instance>-server`) is updated. Enterprise
addons and your custom modules are updated by copying their new version, then
`update-modules`.

### Modules from odoo-addons (optional)

[odoo-addons](https://github.com/IbrahimAljuhani/odoo-addons) is a separate repository of
open-source Odoo modules by the author of this toolkit, with one branch per Odoo version
(17.0–20.0). **It is optional:** the toolkit works fully without it. Nothing is
downloaded until you open the list, and nothing is installed until you choose a module.

In the menu: **Modules & Updates → 4) Add modules from odoo-addons**. It shows the
modules for the instance's Odoo version and asks for the numbers to install and the
database. The same as commands:

```bash
sudo odoo-manage addons --instance prod                                   # list
sudo odoo-manage addons --instance prod --install module_a --db mycompany # install
sudo odoo-manage addons --instance prod --install module_a,module_b --all
sudo odoo-manage addons --instance prod --update                          # show what is new
sudo odoo-manage addons --instance prod --update --yes                    # apply
```

**The list:**
- The first time, the branch of your Odoo version is downloaded into
  `/<instance>/custom/odoo-addons`, as the instance user.
- Each module shows its name, version and short description, and where it is
  installed. **(update available)** marks an installed module that has a newer version.
- Listing only checks GitHub. The files Odoo uses change only during an install or an
  update.
- The module descriptions are read as data and never run.

**Install:**
1. Checks that the module exists for your Odoo version, and that the Python packages
   and programs it needs are on the server. If one is missing, it stops and shows the
   command that installs it.
2. Skips the databases where the module is already installed.
3. Backs up each database, then stops the service.
4. Adds `/<instance>/custom/odoo-addons` to `addons_path` (once).
5. Installs the module with Odoo (`-i`), and checks that it really is installed.
6. Starts the service and checks that Odoo answers.

If a step fails, the databases are restored from the backups and the service is
started again. After the install the module is in Odoo under **Apps**, like any other.
Its dependencies from Odoo itself (for example `sale`) are installed with it.

**Update:**
- Without `--yes` it shows the version on the server and the newest one, the changed
  modules, and the databases that use them. It changes nothing.
- With `--yes` it backs up those databases, moves the files to the newest version and
  updates the changed modules where they are installed, with the same rollback.
- It refuses if a module installed in a database was removed from the repository:
  uninstall it in Odoo first.

The modules run inside Odoo with its permissions, like any module. Install only the
ones you need.

### During an update

- Odoo is unavailable while the update runs (minutes for `all` on a large database).
  Run it outside working hours.
- Press **Ctrl+C** only if you must: the update stops and the same rollback runs.
  Ctrl+C is ignored while the rollback itself runs.
- Every update and rollback is written to `/var/log/odoo-manage.log`. The backups
  taken before the update are kept in `/root/odoo-backups/<instance>/`.

## Backups

```bash
sudo odoo-manage backup --instance prod --all
sudo odoo-manage backup --instance prod --db mycompany --keep 7
```

Each backup is a folder (root only, `700`/`600`):

```
/root/odoo-backups/<instance>/<database>/<YYYYmmdd_HHMMSS>/
├── dump.pgc            # pg_dump -Fc (compressed custom format)
├── filestore.tar.gz    # attachments
└── info.txt            # instance, database, Odoo version, date, sha256 checksums
```

- The free disk space is checked before starting.
- `--keep K` keeps the newest K backups of that database and deletes older ones. With
  no `--keep`, nothing is deleted.
- List backups with `sudo odoo-manage backups --instance prod`.

> Backups stay on the same server. Copy them to another location (rsync, rclone,
> object storage) to survive a server loss.

## Restore

```bash
# As a new database (test copy), neutralized
sudo odoo-manage restore --instance prod \
  --file /root/odoo-backups/prod/mycompany/20260101_023000 \
  --db mycompany_test --neutralize

# Over the original database
sudo odoo-manage restore --instance prod \
  --file /root/odoo-backups/prod/mycompany/20260101_023000 --overwrite
```

What the restore does:

- **Verifies checksums** and refuses a backup made with a different Odoo major version.
- **Without `--db`** it restores under the original database name.
- **`--overwrite`** is required to replace an existing database. The service is
  stopped during the restore.
  - The backup is first restored into a temporary database and verified. The
    current database is replaced only after that succeeds, so a failed restore
    leaves it untouched.
  - In the menu you must confirm, and a safety backup of the current database is
    offered first.
- **Verification**: any `pg_restore` error other than the harmless extension comment
  fails the restore, and Odoo's module table must be present.
- **A copy under a new name** gets a new `database.uuid`, so it does not clash with
  the original (for example with Odoo's services or IAP).
- **`--neutralize`** runs Odoo's `neutralize`: outgoing mail servers, crons and
  payment providers are disabled. Use it for test copies.
- **`--yes`** skips confirmations (for scripts).
- If the restore fails, the half-restored database is dropped.

Backups made by `delete_odoo.sh --backup` use a different format; see
[deleting.md](deleting.md#restoring-a-deletion-backup).

## Automatic backups

```bash
sudo odoo-manage schedule --instance prod --daily --time 02:30 --keep 7
sudo odoo-manage schedule --instance prod --weekly          # Sundays
sudo odoo-manage schedule --instance prod --off
```

- Creates the systemd units `odoo-backup-<instance>.service` and `.timer`. Each run
  backs up all databases of the instance and keeps the newest K per database
  (default 7).
- `Persistent=true`: a run missed while the server was off happens at the next boot.
  A random delay of up to 10 minutes avoids every instance starting at the same time.
- Check the next run with `systemctl list-timers 'odoo-backup-*'`.

## Security

```bash
sudo odoo-manage security --instance prod
```

The report checks:

- config file permissions and master password strength;
- whether the database manager is blocked, or temporarily open;
- `dbfilter`;
- whether the Odoo port is exposed;
- whether the Nginx version is hidden, plus HTTPS and UFW;
- the Cloudflare lock.

Under **Server** it also checks the whole machine:

| Check | Good |
|---|---|
| SSH login | keys only, passwords refused |
| SSH root login | refused, or keys only |
| fail2ban | running, with the `sshd` jail |
| Security updates | automatic (`unattended-upgrades`) |
| Cron upgrade/reboot | no cron job running `apt upgrade` or `reboot` |
| Reboot needed | no updates waiting for a reboot |
| Swap | present |
| Timezone | shown for information |

These checks only report; nothing is changed. How to fix each one:
[Preparing a new server](server-preparation.md).

| Command | Effect |
|---|---|
| `list-db --off` | Hides the database list and manager in Odoo (`list_db = False`) |
| `dbfilter --value '^mycompany$'` | Serves only that database |
| `dbfilter --value '^%d$'` | Database named after the domain's first label (`erp.example.com` → `erp`) |
| `dbfilter --clear` | Removes the filter |
| `master-password` | New random master password, saved in `/root/odoo-secrets.txt` and stored hashed in the config; restarts the service |
| `master-password --hash` | Keeps the current master password and stores it hashed instead of in plain text; restarts the service |
| `cf-refresh [--prune]` | Updates the Cloudflare ranges on 80/443 and the Nginx real-IP list (server-wide) |
| `login-limit [--rate R]` | Limits login attempts in Nginx: 10 at once, then R per minute per visitor IP (default 10). Page loads are not counted. On by default from 3.3.0; run it once on older servers |
| `login-limit --off` | Removes the limit |

Config changes keep a `.bak` copy of `/etc/<instance>-server.conf` and restart the
service.

## Security alerts

```bash
sudo odoo-manage alerts                  # all instances on the server
sudo odoo-manage alerts --instance prod
```

Shows the active Odoo security alerts published on
[odoo.ia.sa/en/news](https://odoo.ia.sa/en/news/) and compares each one with the Odoo
version of your instances. Also in the menu: **Security → Odoo security alerts**.

| Mark | Meaning |
|---|---|
| ❌ | The alert affects an instance on this server. It shows the command that fixes it, for example `update-odoo`, which first shows what is new and changes nothing until you add `--yes` |
| ✅ | The alert concerns other Odoo versions, or your instance already has the fix (**Fixed:** line) |
| ⚠️ | The alert is about an optional tool or module: it affects you only if you use it |

- **Only when you ask.** The alerts are read only when you run this command. `status`,
  the security report and scheduled backups never connect to the website.
- **Nothing is sent.** It is a plain download of
  [news.json](https://odoo.ia.sa/news.json), like opening the page in a browser.
- **Nothing is run.** The file is read as data:
  - control characters are removed from its texts;
  - links outside `odoo.ia.sa` are not shown;
  - the fix command is written by the tool, never copied from the file.
- **Already fixed?** When an alert gives the time its fix reached each Odoo branch
  (`fixed_in`), the command compares it with the newest commit in the instance's
  Odoo source. An instance updated after that time is shown as **Fixed**. Without
  `fixed_in`, every instance on an affected version is shown as affected.
- **Expired and resolved alerts are hidden.**
- **Without internet** the command stops with a message and changes nothing.

## Deleting an instance

```bash
sudo odoo-manage delete --instance prod --backup
```

This delegates to `delete_odoo.sh` (same options) and also removes the instance's
backup timer. Existing backups in `/root/odoo-backups/<instance>/` are kept. See
[deleting.md](deleting.md).

## Logs

Odoo's own log, without reading it all:

```bash
sudo odoo-manage logs --instance prod                  # last 100 lines (--lines L for more)
sudo odoo-manage logs --instance prod --errors         # only errors, with tracebacks
sudo odoo-manage logs --instance prod --errors --lines 50000
```

`--errors`:

- reads the last 5000 lines and keeps only ERROR and CRITICAL entries, each with its
  traceback;
- groups identical errors (numbers ignored), showing how many times each happened,
  when it was first and last seen, and in which databases;
- shows the 10 most recent kinds, newest at the bottom, and keeps the end of long
  tracebacks, where the cause is;
- removes control characters, because log lines can contain text sent by visitors.

The health check counts the errors and points to this command. In the menu:
**Service control → Log errors only**.

Every action of `odoo-manage` itself is logged with time and instance in
`/var/log/odoo-manage.log`.

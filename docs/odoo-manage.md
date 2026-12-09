# odoo-manage — instance manager

[← Back to README](../README.md)

- [Installation](#installation)
- [The menu](#the-menu)
- [Commands](#commands)
- [Health check](#health-check)
- [Databases](#databases)
- [Backups](#backups)
- [Restore](#restore)
- [Automatic backups](#automatic-backups)
- [Security](#security)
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
   5) Modules & Updates           (coming in a later version)
   6) Security
   7) Nginx & SSL                 (coming in a later version)
   8) Performance                 (coming in a later version)
   9) Delete instance
   s) Switch instance     0) Exit
```

| Menu | Actions |
|---|---|
| 2 Service control | status, start, stop, restart, live log, last 100 log lines |
| 3 Databases | list, create |
| 4 Backup & Restore | back up now (one or all databases), restore, list backups, schedule, clean old backups |
| 6 Security | security report, `list_db`, `dbfilter`, new master password, refresh Cloudflare ranges |
| 9 Delete instance | delete, with optional backup and `--keep-db` |

## Commands

Every menu action is also a command, for scripts and cron:

```
sudo odoo-manage list
sudo odoo-manage status     --instance N
sudo odoo-manage start|stop|restart --instance N
sudo odoo-manage dbs        --instance N
sudo odoo-manage create-db  --instance N --db NAME [--login LOGIN]
sudo odoo-manage backup     --instance N (--db NAME | --all) [--keep K]
sudo odoo-manage backups    --instance N
sudo odoo-manage restore    --instance N --file DIR [--db NAME] [--overwrite] [--neutralize] [--yes]
sudo odoo-manage schedule   --instance N (--daily | --weekly | --off) [--keep K] [--time HH:MM]
sudo odoo-manage security   --instance N
sudo odoo-manage list-db    --instance N (--on | --off)
sudo odoo-manage dbfilter   --instance N (--value REGEX | --clear)
sudo odoo-manage master-password --instance N
sudo odoo-manage cf-refresh [--prune]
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

You can also create databases from Odoo's web database manager, if `list_db` is on
and Nginx allows it. The tool's way is safer, because the manager stays blocked.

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
- whether the database manager is blocked;
- `dbfilter`;
- whether the Odoo port is exposed;
- whether the Nginx version is hidden, plus HTTPS and UFW;
- the Cloudflare lock.

| Command | Effect |
|---|---|
| `list-db --off` | Hides the database list and manager in Odoo (`list_db = False`) |
| `dbfilter --value '^mycompany$'` | Serves only that database |
| `dbfilter --value '^%d$'` | Database named after the domain's first label (`erp.example.com` → `erp`) |
| `dbfilter --clear` | Removes the filter |
| `master-password` | New random master password, saved in `/root/odoo-secrets.txt`; restarts the service |
| `cf-refresh [--prune]` | Updates the Cloudflare ranges on 80/443 and the Nginx real-IP list (server-wide) |

Config changes keep a `.bak` copy of `/etc/<instance>-server.conf` and restart the
service.

## Deleting an instance

```bash
sudo odoo-manage delete --instance prod --backup
```

This delegates to `delete_odoo.sh` (same options) and also removes the instance's
backup timer. Existing backups in `/root/odoo-backups/<instance>/` are kept. See
[deleting.md](deleting.md).

## Logs

Every action is logged with time and instance in `/var/log/odoo-manage.log`.

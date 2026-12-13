# Deleting instances

[← Back to README](../README.md)

- [Usage](#usage)
- [Options](#options)
- [Safety checks](#safety-checks)
- [What is removed](#what-is-removed)
- [Backup before deletion](#backup-before-deletion)
- [Keeping the databases (`--keep-db`)](#keeping-the-databases---keep-db)
- [Restoring a deletion backup](#restoring-a-deletion-backup)

---

## Usage

```bash
# Interactive: numbered list of detected instances
sudo ./delete_odoo.sh

# Non-interactive
sudo ./delete_odoo.sh --instance prod --backup --force

# Preview only, nothing is changed
sudo ./delete_odoo.sh --instance prod --dry-run
```

The same is available as `sudo odoo-manage delete --instance prod …` or in the menu
(**9 Delete instance**). That route also removes the instance's backup timer.

## Options

| Option | Description |
|---|---|
| *(none)* | Interactive instance selector |
| `--instance <name>` | Instance to delete |
| `--backup` | Full backup before deletion; the deletion is aborted if the backup fails |
| `--keep-db` | Keep the PostgreSQL role, its databases and the filestore |
| `--force` | No confirmation prompt |
| `--dry-run` | Show what would be removed (implies `--force`) |
| `--help`, `-h` | Show help |

## Safety checks

A name is treated as an Odoo instance only if all four files created by the installer
exist:

```
/etc/<instance>-server.conf
/etc/systemd/system/<instance>-server.service
/<instance>/<instance>-server/            (directory)
/<instance>/<instance>-server/odoo-bin    (file)
```

Otherwise the script refuses to run. An unrelated system user with the same name
(for example `backup` or `deploy`) is never touched, and names of system folders
(`var`, `opt`, `home` …) are always refused.

**Failed installations** are the one exception. `install_odoo.sh` marks an
installation as unfinished until its last step (`/root/odoo-installs/.installing_<name>`).
`delete_odoo.sh` accepts such a name and removes whatever was created.

## What is removed

| Component | Action |
|---|---|
| Service | Stopped (graceful, then forced), disabled, unit file removed |
| Config | `/etc/<instance>-server.conf` removed |
| Firewall | The `DENY` rule for the Odoo port removed |
| System user and home | `userdel -r`, `/<instance>` removed (source, venv, filestore) |
| Logs | `/var/log/<instance>` and `/etc/logrotate.d/<instance>-odoo` removed |
| PostgreSQL | **Every database owned by the instance role** dropped, then the role (skipped with `--keep-db`) |
| Nginx | Site config removed, Nginx reloaded; static cache `/var/cache/nginx/odoo_static_<instance>` removed |
| SSL certificate | The site's Let's Encrypt certificate deleted (`certbot delete`), unless `--keep-db` is used or another site uses the same certificate |
| WebSocket map | `/etc/nginx/conf.d/ws_upgrade_map.conf` removed only with the last instance |
| Manifests | `/root/odoo-installs/<instance>_*_manifest.json` removed |

**Not removed:**

- the server-wide Cloudflare firewall rules;
- backups in `/root/odoo-backups/`;
- the entries in `/root/odoo-secrets.txt`.

Every deletion is appended to `/root/odoo-deletion-log.txt`.

## Backup before deletion

`--backup` creates `/root/odoo-backups/<instance>_<YYYYmmdd_HHMMSS>/` (root only):

| File | Content |
|---|---|
| `home.tar.gz` | `/<instance>` without the Odoo source, the venv and the pip cache: the **filestore** and **custom addons** |
| `source.txt` | Odoo branch and commit of the deleted source (the source itself is re-created by `install_odoo.sh`) |
| `db_<database>.dump` | One `pg_dump -Fc` per database owned by the instance |
| `<instance>-server.conf` | Odoo config (includes the master password) |
| `<instance>-server.service` | systemd unit |
| `nginx_<instance>` | Nginx site config |
| `<instance>_*_manifest.json` | Installation manifest(s) |

## Keeping the databases (`--keep-db`)

Use this to rebuild an instance (new venv, fresh source, changed options) without
touching the data:

```bash
sudo ./delete_odoo.sh --instance prod --keep-db --backup
sudo ./install_odoo.sh --non-interactive --instance prod --version 18.0 --port 8069 ...
```

- The PostgreSQL role and all its databases stay.
- The filestore is moved to `/root/odoo-kept-filestore/<instance>`.
- The SSL certificate stays, so the reinstall uses it again (Let's Encrypt limits how
  often the same certificate can be issued).
- Reinstalling with the **same name** moves the filestore back automatically and fixes
  its ownership.

Use the same Odoo major version; a database cannot be opened by another version
without a migration.

## Restoring a deletion backup

Reinstall an instance (same name), then restore each database and its filestore.
Example for instance `prod`, database `mycompany`:

```bash
B=/root/odoo-backups/prod_20260101_120000
sudo systemctl stop prod-server

sudo -u postgres createdb -O prod -E UTF8 -T template0 mycompany
sudo -u postgres pg_restore --no-owner --no-privileges --role=prod -d mycompany < "$B/db_mycompany.dump"

sudo mkdir -p /prod/.local/share/Odoo/filestore
sudo tar -xzf "$B/home.tar.gz" -C / prod/.local/share/Odoo/filestore/mycompany
sudo chown -R prod:prod /prod/.local/share/Odoo

# Custom addons, if you had any:
sudo tar -xzf "$B/home.tar.gz" -C / prod/custom/addons
sudo chown -R prod:prod /prod/custom

sudo systemctl start prod-server
```

Backups made by `odoo-manage` are restored with one command instead; see
[odoo-manage.md](odoo-manage.md#restore).

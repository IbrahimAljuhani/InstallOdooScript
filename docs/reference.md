# Reference

[← Back to README](../README.md)

- [How the installer works](#how-the-installer-works)
- [File layout](#file-layout)
- [File locations](#file-locations)
- [Manifest](#manifest)
- [Nginx layout](#nginx-layout)

---

## How the installer works

`install_odoo.sh` follows a **configuration-first** pattern: every answer is collected
and validated before anything is changed, so an installation does not stop halfway
because of a bad input.

```
Phase 1: Gather            Phase 2: Validate          Phase 3: Execute
───────────────            ─────────────────          ────────────────
instance name        →     Python / Odoo match   →    tools, Ubuntu check, apt packages
Odoo version               port conflicts             Node.js 22, wkhtmltopdf
HTTP port                  domain / IP checks         PostgreSQL 16 + role
Nginx, domain              Cloudflare lock decision   system user, log dir + logrotate
Cloudflare, SSL            workers sizing             Odoo clone, custom addons, kept filestore
wkhtmltopdf                summary + confirmation     queue_job (optional)
queue_job                                             venv + Python requirements
                                                      config, systemd service, start
                                                      Nginx, SSL, Cloudflare lock (optional)
                                                      manifest, cleanup, odoo-manage
```

## File layout

For an instance named `prod`:

```
/prod/                                   # home of the 'prod' system user
├── prod-server/                         # Odoo source (shallow clone)
│   └── odoo-bin
├── custom/addons/                       # your modules
│   └── queue_job/                       # with --queue-job
├── venv/                                # Python virtual environment
└── .local/share/Odoo/filestore/<db>/    # attachments of each database

/etc/prod-server.conf                    # Odoo config (640, root:prod)
/etc/systemd/system/prod-server.service
/etc/logrotate.d/prod-odoo               # daily, 14 days
/var/log/prod/prod-server.log

/etc/nginx/sites-available/prod          # + symlink in sites-enabled/
/var/cache/nginx/odoo_static_prod/       # static file cache (max 2 GB)

/root/odoo-secrets.txt                   # master and admin passwords (600)
/root/odoo-installs/prod_<date>_manifest.json
/root/odoo-backups/prod/<db>/<timestamp>/    # odoo-manage backups
```

## File locations

| Path | Purpose | Access |
|---|---|---|
| `/etc/<instance>-server.conf` | Odoo configuration | `640` |
| `/etc/systemd/system/<instance>-server.service` | systemd service | `644` |
| `/<instance>/<instance>-server/` | Odoo source | instance user |
| `/<instance>/custom/addons/` | Custom modules | instance user |
| `/<instance>/venv/` | Python venv | instance user |
| `/<instance>/.local/share/Odoo/filestore/` | Attachments | instance user |
| `/var/log/<instance>/` | Odoo log | instance user |
| `/etc/nginx/sites-available/<instance>` | Nginx site | `644` |
| `/etc/nginx/sites-available/000-default-block` | Rejects unknown hosts / bare IP (`444`) | `644` |
| `/etc/nginx/conf.d/ws_upgrade_map.conf` | WebSocket map (shared) | `644` |
| `/etc/nginx/conf.d/hide_server_header.conf` | Removes the `Server` header (shared) | `644` |
| `/etc/nginx/conf.d/cloudflare_realip.conf` | Real visitor IP behind Cloudflare (shared) | `644` |
| `/root/odoo-secrets.txt` | Passwords | `600` |
| `/root/odoo-installs/` | Manifests | `600` each |
| `/root/odoo-backups/` | Backups (odoo-manage and delete_odoo.sh) | `700` / `600` |
| `/root/odoo-kept-filestore/` | Filestores kept by `--keep-db` | `700` |
| `/root/odoo-deletion-log.txt` | Deletion log | root |
| `/var/log/odoo-manage.log` | odoo-manage action log | root |
| `/usr/local/sbin/odoo-manage` | Manager command | `755` |
| `/etc/systemd/system/odoo-backup-<instance>.{service,timer}` | Scheduled backups | `644` |

## Manifest

Each installation writes `/root/odoo-installs/<instance>_<YYYYmmdd_HHMMSS>_manifest.json`
(mode `600`). The master password is not included.

```json
{
  "instance_name":    "prod",
  "odoo_version":     "18.0",
  "http_port":        8069,
  "gevent_port":      8072,
  "workers":          6,
  "cloudflare_lock":  true,
  "wkhtmltopdf":      true,
  "script_version":   "3.1.0",
  "nginx_enabled":    true,
  "domain":           "erp.example.com",
  "ssl_enabled":      true,
  "queue_job_enabled":true,
  "ssl_email":        "you@example.com",
  "server_ip":        "203.0.113.10",
  "installation_date":"2026-01-01T10:00:00+00:00"
}
```

`odoo-manage` reads the Odoo version from the manifest; if it is missing, it falls back
to the source tree.

## Nginx layout

Each site defines:

| Part | Purpose |
|---|---|
| `upstream` main port and gevent port | `keepalive 32` |
| `proxy_cache_path …/odoo_static_<instance>` | 2 GB cache for `/web/static/`, 7 days |
| `location /websocket` | gevent port with workers, main port without |
| `location ~* ^/web/database` | `403` |
| `location ^~ /.well-known/acme-challenge/` | Let's Encrypt validation |
| `error_page 502 503 504` | Plain-text "temporarily unavailable" |
| `client_max_body_size 1G` (global) | Large imports and attachments |

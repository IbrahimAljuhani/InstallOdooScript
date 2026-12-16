# Operations

[← Back to README](../README.md)

Everyday commands. Replace `<instance>` with the instance name (for example `prod`).
Most of these are also in `sudo odoo-manage`.

- [Service](#service)
- [Logs](#logs)
- [Configuration](#configuration)
- [Custom modules](#custom-modules)
- [Nginx](#nginx)
- [SSL](#ssl)
- [Performance](#performance)

---

## Service

```bash
sudo odoo-manage list                                # all instances and their state
sudo odoo-manage status  --instance <instance>       # full health check
sudo odoo-manage restart --instance <instance>

sudo systemctl status  <instance>-server
sudo systemctl restart <instance>-server
```

## Logs

Odoo writes to its own log file, which is rotated daily by logrotate:

```bash
sudo tail -f /var/log/<instance>/<instance>-server.log         # live
sudo tail -n 100 /var/log/<instance>/<instance>-server.log     # last 100 lines
sudo odoo-manage logs --instance <instance> --errors            # errors only, with tracebacks
```

`logs --errors` reads the last 5000 lines (`--lines 50000` to look further back) and
shows only ERROR and CRITICAL entries with their tracebacks. Identical errors are
grouped with their count and first/last time, so one error repeated 200 times takes
one entry. Long tracebacks keep their end, where the cause is. Control characters
are removed, because log lines can contain text sent by visitors.

`journalctl -u <instance>-server` only shows systemd messages and errors from before
the log file is opened. Use it when the service does not start at all.

## Configuration

```bash
sudo nano /etc/<instance>-server.conf
sudo systemctl restart <instance>-server
```

Main settings written by the installer:

| Setting | Value |
|---|---|
| `http_port` / `gevent_port` | The chosen port / port + 3 |
| `http_interface` | `127.0.0.1` behind Nginx, `0.0.0.0` without |
| `proxy_mode` | `True` with Nginx |
| `workers` | See [installation.md](installation.md#workers-prefork-mode) |
| `limit_time_cpu` / `limit_time_real` | `600` / `1200` with workers |
| `limit_memory_soft` / `limit_memory_hard` | 600 MB / 1.6 GB per worker, with workers |
| `db_maxconn` / `db_maxconn_gevent` | Sized to fit PostgreSQL's `max_connections` — see [installation.md](installation.md#database-connections) |
| `addons_path` | Odoo addons + `/<instance>/custom/addons` |
| `logfile` | `/var/log/<instance>/<instance>-server.log` |

Use `odoo-manage` for `list_db`, `dbfilter` and the master password; it keeps a
`.bak` copy of the config.

## Custom modules

```bash
# Copy the module, give it to the instance user
sudo cp -r my_module /<instance>/custom/addons/
sudo chown -R <instance>:<instance> /<instance>/custom/addons/my_module

# Install its Python dependencies (if any) into the instance venv
sudo -u <instance> /<instance>/venv/bin/pip install <package>

sudo systemctl restart <instance>-server
```

Then in Odoo:
1. Turn on developer mode (add `?debug=1` to the address). **Update Apps List** only shows in that mode.
2. Go to **Apps → Update Apps List**.
3. Clear the "Apps" filter in the search box, search for the module and install it.

After copying a new version of the module, update it with a backup and automatic
rollback ([details](odoo-manage.md#updates)):

```bash
sudo odoo-manage update-modules --instance <instance> --db <database> --modules my_module
```

The same by hand (stop the service first, take a backup before):

```bash
sudo systemctl stop <instance>-server
sudo -u <instance> /<instance>/venv/bin/python /<instance>/<instance>-server/odoo-bin \
  -c /etc/<instance>-server.conf -d <database> -u my_module --stop-after-init --no-http
sudo systemctl start <instance>-server
```

## Nginx

```bash
sudo nginx -t && sudo systemctl reload nginx      # always test before reloading
ls -l /etc/nginx/sites-enabled/
sudo tail -f /var/log/nginx/<instance>_access.log
sudo tail -f /var/log/nginx/<instance>_error.log
```

After a reload, wait a second or two before testing: old Nginx workers may still
answer the first requests with the previous configuration.

## SSL

```bash
sudo certbot certificates
sudo certbot renew --cert-name <domain> --dry-run
curl -sI https://<domain>/web/login | head -1
```

See [cloudflare-ssl.md](cloudflare-ssl.md) for renewal behind Cloudflare.

## Performance

```bash
# Memory used by the instance (all workers)
ps -u <instance> -o rss= | awk '{s+=$1} END {printf "%.0f MB\n", s/1024}'

# Database sizes of the instance
sudo -u postgres psql -c "SELECT datname, pg_size_pretty(pg_database_size(datname))
  FROM pg_database WHERE pg_get_userbyid(datdba) = '<instance>';"

# Active connections per database
sudo -u postgres psql -c "SELECT datname, count(*) FROM pg_stat_activity
  WHERE usename = '<instance>' GROUP BY datname;"

# Largest tables in a database
sudo -u postgres psql -d <database> -c "SELECT relname, pg_size_pretty(pg_total_relation_size(relid))
  FROM pg_statio_user_tables ORDER BY pg_total_relation_size(relid) DESC LIMIT 10;"

# Disk usage: source/venv/filestore and logs
sudo du -sh /<instance> /<instance>/.local/share/Odoo/filestore /var/log/<instance>
```

If workers are killed with `virtual real time limit` or memory errors, review
`limit_time_*` and `limit_memory_*` in the config, or lower `workers`.

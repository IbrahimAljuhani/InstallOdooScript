# Installation

[← Back to README](../README.md)

- [Supported versions](#supported-versions)
- [Interactive wizard](#interactive-wizard)
- [Non-interactive mode](#non-interactive-mode)
- [All options](#all-options)
- [Workers (prefork mode)](#workers-prefork-mode)
- [Dry-run](#dry-run)
- [Reinstalling an existing instance](#reinstalling-an-existing-instance)
- [If an installation fails](#if-an-installation-fails)
- [Several instances on one server](#several-instances-on-one-server)

---

## Supported versions

| Odoo | Python | Ubuntu 22.04 | Ubuntu 24.04 |
|---|---|---|---|
| 20.0 | 3.12+ | ✖ (Python 3.10) | ✔ |
| 19.0 | 3.10+ | ✔ | ✔ |
| 18.0 | 3.10+ | ✔ | ✔ |
| 17.0 | 3.10+ | ✔ | ✔ |

The installer reads the minimum Python version from each branch and refuses a
combination that cannot work. In interactive mode it asks again; in non-interactive
mode it stops with a clear error.

What gets installed: system packages and fonts (including `fonts-noto-core` for Arabic
PDFs), PostgreSQL 16, Node.js 22 LTS with `rtlcss`, wkhtmltopdf 0.12.6.1 (patched Qt),
the Odoo source (shallow clone of the selected branch) and a dedicated Python venv.

## Interactive wizard

```bash
sudo ./install_odoo.sh
```

The wizard asks, in order:

1. **Instance name.** Lowercase letters, digits, `-` and `_`; it must start with a letter.
   The name becomes the home folder `/<name>`, so these are refused:
   - names of system folders (`var`, `opt`, `home`, `srv`, `usr` …);
   - a name whose `/<name>` already exists;
   - a name already used by an unrelated system user.

   If an Odoo instance with that name exists, you can delete and reinstall it or
   choose another name.
2. **Odoo version.** 20.0, 19.0, 18.0 or 17.0, checked against the server's Python.
3. **HTTP port.** Default `8069`. The gevent/WebSocket port is always HTTP port + 3.
4. **Nginx.** Then the domain (empty = server IP), whether the domain is proxied by
   Cloudflare, Let's Encrypt SSL and the notification email.
5. **wkhtmltopdf.** Default yes. Without it Odoo cannot print PDF reports.
6. **queue_job.** Default no. See [features.md](features.md#queue_job-oca).
7. **Summary.** Review everything and confirm.

Workers are sized automatically in the wizard (see [below](#workers-prefork-mode)); use
`--workers` to override.

## Non-interactive mode

All prompts are skipped. `--instance` and `--version` are required.

```bash
# Behind Nginx with SSL and the Cloudflare lock (default when a domain is given)
sudo ./install_odoo.sh --non-interactive \
  --instance prod --version 18.0 --port 8069 \
  --nginx --domain erp.example.com --ssl --email you@example.com

# Direct access on the port, no Nginx (internal / test server)
sudo ./install_odoo.sh --non-interactive --instance test --version 19.0 --port 8169

# Nginx with a domain but NOT behind Cloudflare
sudo ./install_odoo.sh --non-interactive \
  --instance shop --version 20.0 --port 8269 \
  --nginx --domain shop.example.com --ssl --email you@example.com --no-cloudflare
```

In non-interactive mode the installer never overwrites an existing instance and stops
if the HTTP port is already in use. Unknown options, and options missing their value,
fail with a clear message.

## All options

| Option | Description |
|---|---|
| *(none)* | Interactive wizard |
| `--non-interactive` | No prompts (requires `--instance` and `--version`) |
| `--dry-run` | Show what would be done without changing anything |
| `--instance <name>` | Instance name (also the Linux user and PostgreSQL role) |
| `--version <ver>` | `17.0`, `18.0`, `19.0` or `20.0` |
| `--port <port>` | HTTP port, 1024–65535 (default `8069`); gevent port = port + 3 |
| `--nginx` | Configure an Nginx reverse proxy |
| `--domain <domain>` | Domain for Nginx (default: the server IP) |
| `--ssl` | Let's Encrypt certificate (needs a real domain, not an IP) |
| `--email <email>` | Email for Let's Encrypt notifications |
| `--cloudflare` | Force the Cloudflare-only firewall for 80/443 |
| `--no-cloudflare` | Leave 80/443 open to everyone |
| `--wkhtmltopdf` | Install wkhtmltopdf (default) |
| `--no-wkhtmltopdf` | Skip wkhtmltopdf (PDF reports will not work) |
| `--queue-job` | Install OCA `queue_job` as a server-wide module |
| `--workers <auto\|0\|N>` | Worker processes (default `auto`) |
| `--help`, `-h` | Show help |

**Cloudflare lock default:** on when Nginx is used with a domain name, off for a raw
IP or without Nginx. See [cloudflare-ssl.md](cloudflare-ssl.md).

## Workers (prefork mode)

| Value | Meaning |
|---|---|
| `auto` (default) | Computed from CPU and RAM, shared with the other instances on the server |
| `0` | Threaded mode (one process); fine for small or test servers |
| `N` | Exactly N worker processes |

How `auto` works:

- By CPU: `2 × CPU + 1`. By RAM: about 350 MB per worker after reserving 1 GB.
  The lower of the two is used, divided by the number of Odoo instances on the server.
- PostgreSQL connections: all instances share one PostgreSQL (`max_connections`,
  100 by default; 15 are kept free for maintenance and backups). Workers are lowered
  if needed so that every process fits — at most 15 workers for one instance with
  the default setting. See [Database connections](#database-connections) below.
- Fewer than 2 workers → threaded mode (`0`).
- Without Nginx → always `0`. In prefork mode `/websocket` must be routed to the
  gevent port, which only Nginx does.

With workers the config also gets:

| Setting | Value | Why |
|---|---|---|
| `max_cron_threads` | `1` | One cron worker |
| `limit_time_cpu` / `limit_time_real` | `600` / `1200` s | Odoo's 60/120 s kill large PDF reports and imports |
| `limit_memory_soft` | `629145600` (600 MB) | A worker above it is recycled after its request |
| `limit_memory_hard` | `1677721600` (1.6 GB) | A worker above it is stopped at once. Odoo's defaults (2 GB / 2.5 GB per worker) could exhaust the server's RAM |
| `db_maxconn` | `4`–`16` | Connections per worker process — see below |
| `db_maxconn_gevent` | `8`–`32` | Connections for the gevent (live chat / WebSocket) process |

Raise the memory limits if very large reports or imports are stopped with a memory
error in the log.

Example: 6 CPUs and 12 GB RAM with one instance → 13 workers (plus 1 cron worker and the
gevent process), `db_maxconn = 4`, `db_maxconn_gevent = 21`: up to 77 connections.

### Database connections

Every Odoo process keeps its own pool of up to `db_maxconn` connections. Odoo's default
is 64 per process, so 10 workers could ask for 700 connections while PostgreSQL accepts
100. The installer gives each instance an equal share of `max_connections − 15`:

| Mode | Setting |
|---|---|
| Workers | `db_maxconn_gevent` = a quarter of the share (8–32); every worker and the cron worker split the rest (4–16 each) |
| Threaded (`0`) | `db_maxconn` = the share (16–64) |

The summary shows the result as **DB Connections: up to N (PostgreSQL max M)**.
A worker serves one request at a time, so 4 connections are enough; the pool closes
idle connections when it is full.

If you raised `max_connections` in PostgreSQL before installing, the installer uses
the higher value. With `--workers N` the count is not changed, but you get a warning
when it does not fit.

Instances installed earlier keep their settings: installing a new instance does not
resize the old ones.

## Dry-run

```bash
sudo ./install_odoo.sh --dry-run --instance test --version 18.0 --port 8069
```

Prints every step as `[DRY RUN] Would execute: …` and ends with **DRY RUN COMPLETE**.
Nothing is installed or changed.

## Colours and saved output

All three scripts use colours only when writing to a terminal. When the output goes to
a file or a pipe (`| tee install.log`, a systemd timer), it is plain text without
escape codes. To turn colours off in a terminal too, set `NO_COLOR`:

```bash
sudo NO_COLOR=1 ./install_odoo.sh
```

## Reinstalling an existing instance

In the wizard, choose **Delete the existing instance and reinstall**. The installer
calls `delete_odoo.sh` and offers a backup first.

To keep the data, delete with `--keep-db` and reinstall with the **same name**. The
databases and the role stay in PostgreSQL, and the installer puts the filestore
(attachments) back automatically:

```bash
sudo ./delete_odoo.sh --instance prod --keep-db --backup
sudo ./install_odoo.sh --non-interactive --instance prod --version 18.0 --port 8069 ...
```

Details: [deleting.md](deleting.md#keeping-the-databases---keep-db).

## If an installation fails

An installation that stops halfway (network error, failed package, Ctrl+C) is marked as
unfinished. If you press Ctrl+C, the installer says so and names the step it was on.
Clean it up, then install again:

```bash
sudo ./delete_odoo.sh --instance prod
```

The interactive installer also offers **Clean it up and install again** when you
enter the same name.

## Several instances on one server

Install them one after another. A second installer started while one is running
stops at once with **Another installation is already running** (`--dry-run` is
not affected).

Each instance needs its own name and HTTP port, and the gevent port (HTTP + 3) must be
free too. The installer refuses a port that another instance uses, even while that
instance is stopped (from 3.3.1). A convenient pattern is to space ports by 100: `8069`, `8169`, `8269` …

Each instance with Nginx needs its own domain or subdomain. The firewall is
server-wide: if one instance uses the Cloudflare lock, an instance installed with
`--no-cloudflare` opens 80/443 for everyone (the installer warns before doing that).

List all instances at any time:

```bash
sudo odoo-manage list
```

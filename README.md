# InstallOdooScript

[![Ubuntu 22.04 | 24.04](https://img.shields.io/badge/Ubuntu-22.04%20|%2024.04-333333?logo=ubuntu)](https://ubuntu.com/)
[![Odoo 17–20](https://img.shields.io/badge/Odoo-17.0%20|%2018.0%20|%2019.0%20|%2020.0-00A09D?logo=odoo)](https://www.odoo.com/)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
[![Version](https://img.shields.io/badge/Version-3.3.1-blueviolet)](CHANGELOG.md)

Bash toolkit to **install, manage and safely remove multiple isolated Odoo Community
instances** on one Ubuntu server — with Nginx, Let's Encrypt, a Cloudflare-only
firewall, workers, wkhtmltopdf and OCA `queue_job`.

---

## Features

- **Odoo 17.0, 18.0, 19.0 and 20.0** side by side — each instance has its own system
  user, PostgreSQL role, Python venv, port, config and service.
- **Three modes**: interactive wizard, non-interactive (scripts / CI) and dry-run.
- **Nginx reverse proxy** with WebSocket support, static cache, security headers and a
  blocked database manager. The Nginx version is never exposed.
- **Let's Encrypt SSL** with HSTS and automatic renewal.
- **Cloudflare-only firewall**: ports 80/443 accept traffic only from Cloudflare, so
  the server's real IP stays hidden.
- **Workers (prefork)** sized automatically from CPU and RAM.
- **wkhtmltopdf** (the PDF engine Odoo needs) and optional **OCA `queue_job`**.
- **`odoo-manage`**: a menu-driven manager for health checks, databases (copy,
  rename, import and export Odoo `.zip` backups), backups, restore, scheduled
  backups, safe updates of modules and Odoo with automatic rollback, and security
  checks of the instance and the server.
- **Security built in**: a login rate limit in Nginx, the master password stored
  hashed, and `odoo-manage alerts`, which tells you whether a published Odoo security
  alert affects your server.
- **Errors at a glance**: `odoo-manage logs --errors` groups Odoo's errors with their
  tracebacks.
- **Optional modules** from [odoo-addons](https://github.com/IbrahimAljuhani/odoo-addons):
  list, install and update them from `odoo-manage`, with a backup first and rollback on
  failure. Nothing is downloaded unless you ask.
- **Works with AI assistants**: a [step-by-step guide for any AI chat](ODOO-ASSISTANT.md) that
  walks you through every task while you run the commands, and an
  [agent skill](#using-it-with-an-ai-assistant) that teaches Claude Code, Codex and others the
  toolkit's commands and safety rules.
- **Safe deletion** with backup, or `--keep-db` to reinstall without losing data.

## Requirements

| | |
|---|---|
| OS | Ubuntu 22.04 or 24.04 (Odoo 20.0 needs 24.04) |
| Access | root or a sudo user |
| RAM | 2 GB minimum per instance; 4 GB+ recommended with workers |
| Domain *(optional)* | An A record pointing to the server, for Nginx + SSL |

---

## Quick start

### 1. Download

```bash
git clone --branch 3.3.1 https://github.com/IbrahimAljuhani/InstallOdooScript.git
cd InstallOdooScript
sha256sum -c SHA256SUMS        # every line must say OK
chmod +x *.sh
```

Preview what the installer would do, without changing anything:
`sudo ./install_odoo.sh --dry-run`.

Keep the three scripts together: `install_odoo.sh` installs `odoo_manage.sh` and
`delete_odoo.sh` as the `odoo-manage` command.

### 2. Install

Interactive (recommended for the first time):

```bash
sudo ./install_odoo.sh
```

Non-interactive example — Odoo 18 behind Nginx with SSL and `queue_job`:

```bash
sudo ./install_odoo.sh --non-interactive \
  --instance prod --version 18.0 --port 8069 \
  --nginx --domain erp.example.com --ssl --email you@example.com \
  --queue-job
```

At the end the installer prints the **master password** (also saved in
`/root/odoo-secrets.txt`) and a list of quick commands.

### 3. Create the first database

```bash
sudo odoo-manage create-db --instance prod --db mycompany
```

This installs `base` (and `queue_job` if enabled), skips demo data, and replaces the
default `admin/admin` password with a random one that it prints and saves.

### 4. Manage

```bash
sudo odoo-manage
```

The menu offers health checks, service control, databases, backup and restore,
module and Odoo updates, optional modules, and security settings and alerts.

New server? Prepare it first (SSH keys, fail2ban, automatic updates, swap):
[docs/server-preparation.md](docs/server-preparation.md).

> **Using Cloudflare?** Keep the DNS record **DNS only (grey cloud)** during
> installation, turn the **orange cloud ON** right after, and set SSL/TLS mode to
> **Full (strict)**. Details: [docs/cloudflare-ssl.md](docs/cloudflare-ssl.md).

---

## Security & trust

These scripts run as root, so they are written to be checked, not just trusted:

- **Plain Bash, open source.** Nothing is compiled or obfuscated, and no code is
  fetched from this project at run time.
- **No telemetry.** Nothing about you or your server is sent anywhere. Passwords stay
  in root-only files on your server. `odoo-manage alerts` reads the project's list of
  security alerts only when you run it, as a browser would.
- **Every change is documented.** [docs/security.md](docs/security.md) lists each
  system-wide change, each external download and how it is verified, and what the
  toolkit does **not** protect against.
- **Verifiable releases.** Each release is tagged and ships a `SHA256SUMS` file.
- **Destructive actions are guarded.** Deletion and restore act only on instances
  created by the toolkit; restore never overwrites a database before the new copy is
  verified. Each has a `--dry-run`.
- **Fixed openly.** Security fixes are listed with their severity in
  [CHANGELOG.md](CHANGELOG.md). Report vulnerabilities privately: [SECURITY.md](SECURITY.md).

---

## Documentation

| Guide | Contents |
|---|---|
| [Preparing a new server](docs/server-preparation.md) | Before installing: admin user, SSH keys, fail2ban, automatic updates, swap |
| [Installation](docs/installation.md) | All options, the wizard, workers, versions, dry-run |
| [Cloudflare & SSL](docs/cloudflare-ssl.md) | Cloudflare lock, the install workflow, certificates, renewal |
| [odoo-manage](docs/odoo-manage.md) | Menu and commands: databases, import/export, updates, optional modules, backup, restore, schedules, logs, security and alerts |
| [Deleting instances](docs/deleting.md) | `delete_odoo.sh`, backups, `--keep-db`, what is removed |
| [Security](docs/security.md) | What changes on your server, downloads and their verification, limits, hardening, production checklist |
| [queue_job & PDF reports](docs/features.md) | Background jobs, wkhtmltopdf and unstyled PDFs |
| [Operations](docs/operations.md) | Everyday commands: service, logs, Nginx, SSL, performance |
| [Troubleshooting](docs/troubleshooting.md) | Common problems and how to fix them |
| [Reference](docs/reference.md) | File layout, config, manifest, how the installer works |
| [ZATCA (Saudi Arabia)](docs/zatca.md) | Connectivity checks for e-invoicing |

Release notes: [CHANGELOG.md](CHANGELOG.md).

---

## Using it with an AI assistant

**Any AI chat (ChatGPT, Claude, Gemini …), you run the commands.** Give it
[ODOO-ASSISTANT.md](ODOO-ASSISTANT.md) and write "Help me". It asks where you are, then guides
you one command at a time through preparing the server, installing, the domain and Cloudflare,
day-to-day tasks and troubleshooting. It reads what you paste back and tells you the next step.
It never gets access to your server, and it never asks for passwords. The same file can be
copied or downloaded from the [guides page](https://odoo.ia.sa/en/docs/ai/#assistant).

**An agent that runs on the server.** If you manage your server with an AI assistant (Claude Code or Codex, for example), give it the
**agent skill** in [skills/odoo-server-manager/SKILL.md](skills/odoo-server-manager/SKILL.md).

**What the assistant gets from it:**
- The toolkit's own commands for each task, instead of improvised manual steps.
- Its safety rules:
  - look at the server before acting, and preview first;
  - back up before risky steps;
  - ask you before anything that cannot be undone;
  - never display passwords.

**Get the skill.** It is on the `main` branch and in the release files from 3.3.0 on.
The clone goes into its own folder, so it does not clash with a copy you cloned to install:

```bash
git clone --depth 1 https://github.com/IbrahimAljuhani/InstallOdooScript.git odoo-skill
```

**Claude Code:** copy it into your skills directory. It is used automatically when you ask
about installing or managing Odoo.

```bash
mkdir -p ~/.claude/skills && cp -r odoo-skill/skills/odoo-server-manager ~/.claude/skills/
```

**Codex (OpenAI):** the same skill works. Copy it into Codex's skills directory, then
restart Codex.

```bash
mkdir -p ~/.codex/skills && cp -r odoo-skill/skills/odoo-server-manager ~/.codex/skills/
```

To update the skill later, run `git -C odoo-skill pull` and copy it again.

**Other assistants:** add the folder as a skill if the assistant supports skills, or give it
the `SKILL.md` file (or its link) at the start of the conversation.

The skill follows the current release. Update your copy when you update the toolkit.

### sudo and the assistant

An assistant cannot type your sudo password, so `odoo-manage` commands fail when it runs
them. You have two choices:

- **Run the commands yourself.** The assistant proposes a command and you paste it into
  your own terminal. Nothing on the server changes.
- **Allow `odoo-manage` without a password, and nothing else:**

  ```bash
  echo "$USER ALL=(root) NOPASSWD: /usr/local/sbin/odoo-manage" | sudo tee /etc/sudoers.d/odoo-manage-ai
  sudo chmod 440 /etc/sudoers.d/odoo-manage-ai
  sudo visudo -cf /etc/sudoers.d/odoo-manage-ai      # must print "parsed OK"
  ```

  Remove the rule when you are done:

  ```bash
  sudo rm /etc/sudoers.d/odoo-manage-ai
  ```

  - **It is not a small permission.** `odoo-manage` can delete instances and databases,
    so the rule gives your user full control of Odoo without a password, for you and for
    anything that runs as you.
  - **Keep the assistant asking before each command.** In Claude Code that is manual
    mode: press Shift+Tab until the status line shows it. Read each command before you
    approve it.
  - **Every other sudo command still needs your password.**

The website also has an index for AI tools: [odoo.ia.sa/llms.txt](https://odoo.ia.sa/llms.txt).

---

## Author

**Ibrahim Aljuhani** — [github.com/IbrahimAljuhani/InstallOdooScript](https://github.com/IbrahimAljuhani/InstallOdooScript)

## License

MIT — see [LICENSE](LICENSE).

---
name: odoo-server-manager
description: Install and run self-hosted Odoo 17–20 on Ubuntu with the InstallOdooScript toolkit (install_odoo.sh, the odoo-manage command, delete_odoo.sh). Use when the user wants to install Odoo on their own server, or to back up, restore, update, secure, troubleshoot, add modules to, or delete an Odoo instance that was installed with this script.
---

# Odoo Server Manager (InstallOdooScript)

Open-source Bash toolkit that installs production-ready Odoo on an Ubuntu server and manages it afterwards.

- Script version: **3.3.2**. Odoo **17.0, 18.0, 19.0, 20.0**. Ubuntu **22.04 / 24.04** (Odoo 20 needs 24.04).
- Repository: https://github.com/IbrahimAljuhani/InstallOdooScript
- Guides (Arabic and English): https://odoo.ia.sa/docs/ (English: https://odoo.ia.sa/en/docs/)
- Security alerts for script users: https://odoo.ia.sa/en/news/

Answer in the user's language. Commands, paths and output stay as they are.

## Safety rules (always)

These commands run as root on a production server. Follow these rules even when the user asks you to hurry.

1. **Look before you change.** Start with `sudo odoo-manage list` and `sudo odoo-manage status --instance <name>`. Never guess the instance or database name.
2. **Preview first.** Use `--dry-run` for the installer and for `delete`. Run `update-odoo` once **without** `--yes` to show what would change.
3. **Back up before anything risky.** Before updates, restores over a live database, imports with `--overwrite` and deletes, run `sudo odoo-manage backup --instance <name> --all`. Note: `update-modules` and `update-odoo` already back up the databases they touch.
4. **Ask the user before anything that cannot be undone.** That includes `delete`, `drop-db`, `restore --overwrite`, `import --overwrite`, `db-manager --open`, `master-password`, `list-db --on` and `dbfilter`. Say what will happen and wait for a clear yes. Never add `--yes`, `--force` or `--no-backup` on your own.
5. **Never reveal secrets.** Do not print, paste or summarise `/root/odoo-secrets.txt`, the `admin_passwd` line of `/etc/<instance>-server.conf`, or the final box of the installer (it shows the master password). Show passwords as `••••`. Tell the user where the secret is saved instead.
6. **Use the tool, not manual shortcuts.** Do not run `odoo-bin -u` while the service is running, do not `git pull` inside the Odoo source, and do not leave `/web/database` open. The tool's commands stop the service, back up, use the right config and roll back on failure.
7. **Plan downtime.** `update-odoo`, `update-modules`, `rename-db`, restores and `create-db` stop the service for a while.
   - Say so **before** you run them, in the same message as the command, not afterwards.
   - On a server people are using, suggest running them outside working hours.
8. **Use placeholders in examples.** Use `erp.example.com`, `you@example.com` and `203.0.113.10`. Never write the user's real IP, domain or passwords into files, issues or public posts.

## Running sudo

You cannot type a sudo password.
- Use `sudo -n odoo-manage …`, which fails at once instead of waiting for a password.
- If it fails with "a password is required", show the user the command to run themselves.
- The user may allow `odoo-manage` without a password; see "Using it with an AI assistant" in the README. Never create, change or widen that rule yourself.
- Do not try other sudo commands to work around a refusal.

## Names and paths

For an instance named `prod`:

| What | Where |
|---|---|
| Service | `prod-server` (`sudo systemctl status prod-server`) |
| Config | `/etc/prod-server.conf` (changes keep a `.bak` copy) |
| Odoo source | `/prod/prod-server` (do not edit by hand) |
| Python venv | `/prod/venv` |
| Custom modules | `/prod/custom/addons` |
| Odoo log | `/var/log/prod/prod-server.log` |
| Backups | `/root/odoo-backups/prod/<database>/<YYYYmmdd_HHMMSS>/` |
| Passwords | `/root/odoo-secrets.txt` (root only, never display) |
| odoo-manage log | `/var/log/odoo-manage.log` |

The gevent/WebSocket port is always the HTTP port + 3.

## Install Odoo

1. **Prepare the server** (admin user, SSH keys, fail2ban, automatic updates, swap): https://odoo.ia.sa/en/docs/server/
2. **Download and verify:**
   ```bash
   git clone --branch 3.3.2 https://github.com/IbrahimAljuhani/InstallOdooScript.git
   cd InstallOdooScript
   sha256sum -c SHA256SUMS        # every line must say OK
   chmod +x *.sh
   ```
   Keep the three scripts together. The installer also installs the `odoo-manage` command.
3. **Preview:**
   ```bash
   sudo ./install_odoo.sh --dry-run --instance prod --version 18.0 --port 8069
   ```
4. **Install.** Use the wizard (`sudo ./install_odoo.sh`) for a first install. The non-interactive form:
   ```bash
   sudo ./install_odoo.sh --non-interactive \
     --instance prod --version 18.0 --port 8069 \
     --nginx --domain erp.example.com --ssl --email you@example.com
   ```
   - Options: `--no-cloudflare` (domain not behind Cloudflare), `--queue-job`, `--no-wkhtmltopdf`, `--workers auto|0|N`.
   - With a domain, the Cloudflare lock is on by default: ports 80/443 accept Cloudflare only. Domain setup is explained at https://odoo.ia.sa/en/docs/cloudflare/.
   - Several instances: give each one its own name, port (8069, 8169, 8269 …) and domain. Install them one at a time.
5. **After install:**
   - The master password is in `/root/odoo-secrets.txt`; do not show it.
   - Create the first database with `sudo odoo-manage create-db --instance prod --db mycompany`. It replaces the default `admin/admin` with a random password, prints it and saves it in the secrets file; the user should change it after the first login.

If an install stops halfway, clean up with `sudo ./delete_odoo.sh --instance prod`, then install again.

## Everyday tasks

The menu is `sudo odoo-manage`. Every menu action is also a command:

| Task | Command |
|---|---|
| List instances | `sudo odoo-manage list` |
| Health check | `sudo odoo-manage status --instance prod` |
| Start / stop / restart | `sudo odoo-manage start --instance prod` · `stop` · `restart` (same options) |
| List databases | `sudo odoo-manage dbs --instance prod` |
| Create a database | `sudo odoo-manage create-db --instance prod --db NAME [--login LOGIN]` |
| Test copy of a database | `sudo odoo-manage duplicate --instance prod --db NAME --to NAME_test --neutralize` |
| Rename / delete a database | `rename-db --db NAME --to NEW` · `drop-db --db NAME` (asks, backs up first) |
| Import an Odoo `.zip` / `.dump` | `sudo odoo-manage import --instance prod --file ~/backup.zip [--db NAME]` |
| Export an Odoo `.zip` | `sudo odoo-manage export --instance prod --db NAME` (written to `~/odoo-exports/`) |
| Back up now | `sudo odoo-manage backup --instance prod --all` (or `--db NAME`, `--keep K`) |
| List backups | `sudo odoo-manage backups --instance prod` |
| Daily backups | `sudo odoo-manage schedule --instance prod --daily --time 02:30 --keep 7` |
| Restore as a test copy | `sudo odoo-manage restore --instance prod --file DIR --db NAME_test --neutralize` |
| Restore over the original | `sudo odoo-manage restore --instance prod --file DIR --overwrite` (ask first) |
| Security report | `sudo odoo-manage security --instance prod` |
| Help | `sudo odoo-manage help` |

Notes:
- **Backups stay on the server.** Remind the user to copy them elsewhere (rsync, rclone, object storage).
- **Restore** refuses a backup from another Odoo major version. It loads into a temporary database first, so a failed restore leaves the original untouched.
- **`--neutralize`** turns off outgoing mail, crons and payment providers. Use it for every test copy.

## Updates

**Odoo source** (security and bug fixes on the same branch, for example 18.0):
```bash
sudo odoo-manage update-odoo --instance prod          # shows new commits, changes nothing
sudo odoo-manage update-odoo --instance prod --yes    # applies (ask the user first)
```
What the update does:
1. Backs up every database.
2. Moves the source to the latest commit (and Python packages, if `requirements.txt` changed).
3. Runs `-u all`, then starts the service and checks that Odoo answers.
4. On failure it rolls back the source and restores the databases.

Limits:
- It refuses to run if the source was edited by hand.
- It updates the Community source only. Enterprise addons are updated by copying their new version, then running `update-modules`.
- A major version change (17 → 18) is a migration and is not done by this tool.

**Modules:**
```bash
sudo odoo-manage update-modules --instance prod --db mycompany --modules my_module
sudo odoo-manage update-modules --instance prod --all --modules all
```

## Modules from odoo-addons (optional, 3.3.0+)

The author's open-source modules (https://github.com/IbrahimAljuhani/odoo-addons), one branch per Odoo version. Optional: suggest them only when one fits what the user needs.
```bash
sudo odoo-manage addons --instance prod                                    # list for this Odoo version
sudo odoo-manage addons --instance prod --install module_a --db mycompany  # backup, install, rollback on failure (ask first)
sudo odoo-manage addons --instance prod --update                           # shows what changed
sudo odoo-manage addons --instance prod --update --yes                     # applies (ask first)
```
The install stops the service for a while. If a module needs a Python package that is missing, the command stops and prints the `pip install` command; ask the user before running it.

## Add a custom module

```bash
sudo cp -r my_module /prod/custom/addons/
sudo chown -R prod:prod /prod/custom/addons/my_module
sudo -u prod /prod/venv/bin/pip install <package>     # only if the module needs Python packages
sudo systemctl restart prod-server
```
Then, in Odoo:
1. Turn on developer mode (add `?debug=1` to the address). **Update Apps List** only shows in that mode.
2. Go to **Apps → Update Apps List**.
3. Clear the "Apps" filter in the search box, search for the module and install it.

To update it later, copy the new version over the old one and run `update-modules` as above.

Third-party modules can contain vulnerabilities, and `update-odoo` does not update them. Advise the user to install modules from sources they trust and to follow their updates.

## Security

Run `sudo odoo-manage security --instance prod` and explain each ⚠️/❌ line using https://odoo.ia.sa/en/docs/security/. The report only reads; it changes nothing.

| Fix | Command (ask first) |
|---|---|
| Hide the database list and manager | `sudo odoo-manage list-db --instance prod --off` |
| Serve one database only | `sudo odoo-manage dbfilter --instance prod --value '^mycompany$'` |
| New master password | `sudo odoo-manage master-password --instance prod` (saved to the secrets file; restarts the service) |
| Store the master password hashed (3.3.0+, same password) | `sudo odoo-manage master-password --instance prod --hash` (restarts the service) |
| Refresh the Cloudflare IP ranges | `sudo odoo-manage cf-refresh` |
| Limit login attempts (3.3.0+; on by default for new installs) | `sudo odoo-manage login-limit --instance prod` (`--rate 30` if many users share one office IP, `--off` to remove) |
| Open the web database manager for 15 minutes, your IP only | `sudo odoo-manage db-manager --instance prod --open` (close it with `--close`) |

The Server section of the report covers SSH, fail2ban, automatic updates and swap. Those fixes are manual; follow https://odoo.ia.sa/en/docs/server/.

**Odoo security alerts** (from version 3.3.0): `sudo odoo-manage alerts` lists the active alerts published at https://odoo.ia.sa/en/news/ and marks the ones that affect the server's instances.
- It reads the network only when run; nothing else does.
- Explain each ❌ line, and propose its Fix command following the safety rules: preview first, then ask before `--yes`.
- On an older version, read https://odoo.ia.sa/news.json or the news page instead.

## Troubleshooting

1. Run `sudo odoo-manage status --instance prod`. It checks the service, port, web response, memory, disk, certificate, last backup and recent log errors.
2. Read the errors.
   - From version 3.3.0: `sudo odoo-manage logs --instance prod --errors`. It shows only the errors, grouped, with their tracebacks.
   - Otherwise: `sudo tail -n 100 /var/log/prod/prod-server.log`.
   - **Remove passwords and real IPs before quoting log lines.**
3. Match the symptom in https://odoo.ia.sa/en/docs/troubleshooting/. Common cases:
   - the service does not start;
   - 502 errors;
   - the site times out;
   - the certificate was not issued;
   - a Cloudflare redirect loop;
   - live chat and notifications do not work;
   - PDF reports fail;
   - queue_job jobs stay pending.

## Delete an instance

Always preview, and ask before the real run:
```bash
sudo odoo-manage delete --instance prod --dry-run
sudo odoo-manage delete --instance prod --backup              # back up, then delete
sudo odoo-manage delete --instance prod --backup --keep-db    # keep the databases for a reinstall
```
Existing backups in `/root/odoo-backups/prod/` are kept. Details: https://odoo.ia.sa/en/docs/delete/.

## Where to read more

The repository holds the full reference (English), in `README.md` and the `docs/` folder:

| File | Topic |
|---|---|
| `installation.md` | Installation and all its options |
| `odoo-manage.md` | Every command of the manager |
| `operations.md` | Day-to-day operations |
| `security.md` | Security |
| `cloudflare-ssl.md` | Domain, Cloudflare and SSL |
| `deleting.md` | Deleting an instance |
| `troubleshooting.md` | Problems and fixes |
| `reference.md` | Paths and file reference |

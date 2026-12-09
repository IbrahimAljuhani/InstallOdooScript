# Security Policy

## Supported versions

Security fixes are made for the latest release only.

| Version | Supported |
|---|---|
| 3.1.x (latest) | ✅ |
| Older | ❌ — please upgrade |

## Reporting a vulnerability

**Please do not open a public issue for security problems.**

Report privately through GitHub:
**Security → Report a vulnerability** on the
[repository page](https://github.com/IbrahimAljuhani/InstallOdooScript/security/advisories/new).

Please include:

- the script and version (`install_odoo.sh`, `delete_odoo.sh` or `odoo_manage.sh`);
- the Ubuntu version and the options you used;
- the steps to reproduce it, and what an attacker could do with it.

Do not include real passwords, domains or server addresses.

## What to expect

- We aim to acknowledge reports **within 7 days**.
- Confirmed issues are fixed in a new release. The fix is listed in
  [CHANGELOG.md](CHANGELOG.md) with its severity, and you are credited if you wish.
- Please give us reasonable time to release a fix before disclosing it publicly.

## Scope

**In scope:** these scripts and the configuration they generate (Nginx, UFW, systemd,
the Odoo config, backups and restore).

**Out of scope:** vulnerabilities in Odoo itself, in OCA modules, in Ubuntu packages
or in Cloudflare. Report them to those projects.

## Security model

What the toolkit changes on a server, what it downloads and how each download is
verified, and what it does not protect against:
[docs/security.md](docs/security.md).

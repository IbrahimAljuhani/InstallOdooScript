# queue_job & PDF reports

[← Back to README](../README.md)

- [queue_job (OCA)](#queue_job-oca)
- [PDF reports — wkhtmltopdf](#pdf-reports--wkhtmltopdf)
- [Unstyled PDFs behind Nginx](#unstyled-pdfs-behind-nginx)

---

## queue_job (OCA)

[`queue_job`](https://github.com/OCA/queue) lets modules run work in the background
with `.with_delay()` instead of blocking the user's request. It is optional: install
it only if a module you use depends on it.

### What `--queue-job` does

1. Clones `queue_job` from `OCA/queue` (branch = the Odoo version) into
   `/<instance>/custom/addons/queue_job`.
2. Installs its Python dependencies (`requests`, `openupgradelib`).
3. Adds the version's default server-wide modules plus `queue_job` to the config. This
   is required for the job runner to start:

| Odoo | `server_wide_modules` |
|---|---|
| 17.0, 18.0 | `base,web,queue_job` |
| 19.0, 20.0 | `base,rpc,web,queue_job` (keeps the external API enabled) |

If the OCA branch does not exist (yet) for the chosen version, `queue_job` is skipped
with a warning and the config is left untouched. A server-wide module that is
missing would stop Odoo from starting.

Tested on Odoo 17, 18, 19 and 20, in both threaded and prefork (workers) mode.

### Install it in each database

The server-wide setting starts the job runner, but **the module must also be
installed in every database that uses it**:

- `odoo-manage create-db` does this automatically when the instance has `queue_job`;
- for databases created another way: **Apps → queue_job → Activate**.

### Check that jobs run

```bash
sudo grep -iE 'jobrunner|queue_job' /var/log/<instance>/<instance>-server.log | tail -5
```

Expect lines such as `starting` and `ready for db <database>`. In prefork mode the
runner appears as `WorkerJobRunner`. In Odoo, **Settings → Technical → Queue → Jobs**
should show jobs reaching **Done**.

While `queue_job` is being installed, the log shows a few `docutils` warnings
(`Unexpected indentation` …). They come from the module description and are harmless.

## PDF reports — wkhtmltopdf

**wkhtmltopdf is the only PDF engine in Odoo 17–20.** Without it, invoices, quotations
and other reports cannot be printed, ZATCA invoices included.

- It is installed by default (`--no-wkhtmltopdf` to skip).
- The version is **0.12.6.1 with patched Qt**, the build Odoo recommends. It is
  installed from the official `wkhtmltopdf/packaging` release.
- On Ubuntu 24.04 the Jammy build is used; it works there.
- Supported architectures: `amd64` and `arm64`.
- If wkhtmltopdf is already installed, it is left as is.

```bash
wkhtmltopdf --version     # wkhtmltopdf 0.12.6.1 (with patched qt)
```

## Unstyled PDFs behind Nginx

**Symptom:** behind Nginx, a PDF comes out with no styling (no colours or layout, plain
text). The same report is fine without Nginx.

**Cause:** to render a report, wkhtmltopdf downloads the CSS from Odoo's public URL
(`web.base.url`), which goes through Nginx, HTTPS and often Cloudflare. Its old
WebKit/TLS stack can fail on that connection and silently drop the CSS.

**Fix:** let wkhtmltopdf fetch assets from Odoo directly on localhost, without changing
`web.base.url`, so links in emails and the portal are unaffected:

1. Odoo → **Settings → Technical → System Parameters → New**
2. Key: `report.url`
3. Value: `http://127.0.0.1:<http_port>` (for example `http://127.0.0.1:8069`)
4. Save and print the report again. No restart is needed.

Find the port with:

```bash
sudo grep '^http_port' /etc/<instance>-server.conf
```

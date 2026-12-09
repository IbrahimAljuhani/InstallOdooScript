# Troubleshooting

[← Back to README](../README.md)

Start with the health check. It covers the service, port, HTTP response, disk,
certificate and recent log errors:

```bash
sudo odoo-manage status --instance <instance>
```

- [Installation stopped halfway](#installation-stopped-halfway)
- [Service does not start](#service-does-not-start)
- [502 / "Service temporarily unavailable"](#502--service-temporarily-unavailable)
- [Site times out after installation](#site-times-out-after-installation)
- [Certificate was not issued](#certificate-was-not-issued)
- [Redirect loop (Cloudflare)](#redirect-loop-cloudflare)
- [Live features do not work (chat, notifications, POS)](#live-features-do-not-work-chat-notifications-pos)
- [PDF reports fail or have no styling](#pdf-reports-fail-or-have-no-styling)
- [Jobs stay pending (queue_job)](#jobs-stay-pending-queue_job)
- [Harmless messages in the log](#harmless-messages-in-the-log)

---

## Installation stopped halfway

The installer prints `Installation of '<name>' did not finish`. Fix the cause (usually
network or disk space), then clean up and install again:

```bash
sudo ./delete_odoo.sh --instance <name>
```

## Service does not start

```bash
sudo journalctl -u <instance>-server -n 50 --no-pager
sudo tail -n 50 /var/log/<instance>/<instance>-server.log
```

Common causes:

| Check | Command |
|---|---|
| Port already used | `sudo ss -ltnp \| grep -E ':(<port>\|<port+3>)\b'` |
| PostgreSQL down | `sudo systemctl status postgresql` |
| A module in `server_wide_modules` is missing | `grep server_wide_modules /etc/<instance>-server.conf` |
| Broken venv | `sudo -u <instance> /<instance>/venv/bin/python --version` |
| Typo after a manual config edit | Compare with `/etc/<instance>-server.conf.bak` if `odoo-manage` changed it |

## 502 / "Service temporarily unavailable"

Nginx cannot reach Odoo. This message appears briefly during every restart; if it
persists:

```bash
sudo systemctl is-active <instance>-server
grep -E '^(http_port|http_interface|proxy_mode)' /etc/<instance>-server.conf
grep -A2 '^upstream' /etc/nginx/sites-available/<instance>
```

The upstream port must equal `http_port`, and Odoo must listen on `127.0.0.1`.

## Site times out after installation

With the Cloudflare lock, 80/443 accept only Cloudflare. A timeout almost always
means the DNS record is not proxied yet:

1. In Cloudflare, turn the **orange cloud ON** for the record.
2. Check what your computer resolves. Cloudflare addresses usually start with `104.`
   or `172.6x.`:

   ```bash
   nslookup erp.example.com
   ```

3. If it still shows the server IP, flush your local DNS cache
   (`ipconfig /flushdns` on Windows) or wait for the DNS TTL to expire.

If you do not want Cloudflare in front of the site, see
[cloudflare-ssl.md](cloudflare-ssl.md#without-cloudflare).

## Certificate was not issued

The installer continues with HTTP only and prints
`SSL certificate request failed`. Check:

- the A record points to this server (or is proxied by Cloudflare);
- the domain is a real name, not an IP;
- Let's Encrypt rate limits (too many attempts for the same domain).

Then request it again:

```bash
sudo ufw allow 80/tcp                       # only if the Cloudflare lock blocks direct validation
sudo certbot --nginx -d erp.example.com --redirect
sudo ufw delete allow 80/tcp                # remove the temporary rule again
sudo tail -n 50 /var/log/letsencrypt/letsencrypt.log
```

## Redirect loop (Cloudflare)

`ERR_TOO_MANY_REDIRECTS` means the Cloudflare SSL mode is **Flexible**. Set
**SSL/TLS → Full (strict)**.

## Live features do not work (chat, notifications, POS)

```bash
grep -E '^(workers|gevent_port|proxy_mode)' /etc/<instance>-server.conf
grep -A2 'location /websocket' /etc/nginx/sites-available/<instance>
sudo ss -ltnp | grep ':<port+3>\b'          # gevent port must be listening with workers > 0
cat /etc/nginx/conf.d/ws_upgrade_map.conf
```

- With `workers > 0`, `/websocket` must go to the **gevent port** (HTTP + 3).
- With `workers = 0`, it goes to the main port.
- Without Nginx, use `workers = 0`.
- Behind Cloudflare, WebSockets must be enabled (they are by default).

## PDF reports fail or have no styling

- **"wkhtmltopdf not found":** install it again with the installer, or see
  [features.md](features.md#pdf-reports--wkhtmltopdf).
- **PDF without styling behind Nginx:** set the system parameter `report.url` to
  `http://127.0.0.1:<http_port>`. See
  [features.md](features.md#unstyled-pdfs-behind-nginx).
- **Report killed on large documents:** raise `limit_time_cpu` / `limit_time_real`.

## Jobs stay pending (queue_job)

- `queue_job` must be in `server_wide_modules` **and** installed in the database
  (**Apps**).
- The log should show `jobrunner` / `ready for db <database>`:

  ```bash
  sudo grep -i jobrunner /var/log/<instance>/<instance>-server.log | tail -5
  ```

- If a `dbfilter` is set, the database must match it.

## Harmless messages in the log

| Message | Meaning |
|---|---|
| `docutils` warnings (`Unexpected indentation`, `Block quote ends without a blank line`) while installing `queue_job` | Formatting of the module description; harmless |
| A single `relation "ir_module_module" does not exist` / `bad query` | Cron looked at a database that was still being created or restored. `odoo-manage` stops the service while creating a database; a restore under a new name runs with the service up, so one such line can appear. |
| `Service temporarily unavailable` for a few seconds | Nginx during an Odoo restart |

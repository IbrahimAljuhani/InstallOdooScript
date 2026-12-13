# Cloudflare & SSL

[← Back to README](../README.md)

- [What the Cloudflare lock does](#what-the-cloudflare-lock-does)
- [When it is used](#when-it-is-used)
- [Recommended workflow](#recommended-workflow)
- [Cloudflare settings](#cloudflare-settings)
- [Certificates and renewal](#certificates-and-renewal)
- [Keeping Cloudflare's IP ranges up to date](#keeping-cloudflares-ip-ranges-up-to-date)
- [Without Cloudflare](#without-cloudflare)

---

## What the Cloudflare lock does

When your domain is proxied by Cloudflare (orange cloud), visitors connect to
Cloudflare, and Cloudflare connects to your server. The lock configures UFW so that
**ports 80 and 443 accept connections only from Cloudflare's published IP ranges**
(IPv4 and IPv6). Anyone who finds the server's real IP and connects to it directly
gets a timeout.

The installer also:

- always allows your real SSH port(s) before touching the firewall, so you are never
  locked out;
- blocks the Odoo port itself (`ufw deny <port>`), because Odoo listens on
  `127.0.0.1` behind Nginx;
- restores the **real visitor IP**. Behind Cloudflare, every request comes from a
  Cloudflare address. The file `/etc/nginx/conf.d/cloudflare_realip.conf` tells Nginx
  to take the visitor's IP from Cloudflare's `CF-Connecting-IP` header. The header is
  trusted only from Cloudflare's ranges, so nobody else can fake it. Without this:
  - logs show only Cloudflare IPs;
  - Odoo's per-IP login protection could lock out real users who share a
    Cloudflare edge with an attacker.

## When it is used

| Installation | Cloudflare lock |
|---|---|
| Nginx + domain name | **On** by default (interactive mode asks) |
| Nginx + raw IP | Off: an IP cannot be behind Cloudflare |
| No Nginx | Off: not applicable |
| `--cloudflare` / `--no-cloudflare` | Forces it on / off |

The firewall is **server-wide**. Once one instance has locked 80/443, all instances on
the server are reachable only through Cloudflare.

## Recommended workflow

1. **Create the DNS record** in Cloudflare: an `A` record for `erp.example.com` →
   the server IP, set to **DNS only (grey cloud)**.
2. **Run the installer** with `--nginx --domain erp.example.com --ssl --email …`.
   It warns that the proxy is OFF; that is expected during setup.
3. The installer, in this order:
   1. opens port 80 temporarily;
   2. gets the Let's Encrypt certificate (direct validation);
   3. enables HTTPS and HSTS;
   4. locks 80/443 to Cloudflare and removes the temporary rule;
   5. prints **ACTION REQUIRED: enable the Cloudflare proxy**.
4. **Turn the orange cloud ON** for the record. Until you do, the site times out,
   because direct connections are now refused.
5. In Cloudflare **SSL/TLS → Overview**, choose **Full (strict)**.

Installing with the orange cloud already ON also works: the certificate is then
validated through Cloudflare.

### Checking the result

From your own computer:

```bash
curl -sSI https://erp.example.com/web/login
```

Expect `HTTP 200` or `303` with `server: cloudflare`.

If your computer still shows the server IP, clear its DNS cache:
`ipconfig /flushdns` on Windows, `sudo resolvectl flush-caches` on Linux.

On the server:

```bash
sudo ufw status | grep -E '^(80|443)'            # only Cloudflare ranges, no "Anywhere"
sudo odoo-manage security --instance prod
```

## Cloudflare settings

| Setting | Value | Why |
|---|---|---|
| SSL/TLS encryption mode | **Full (strict)** | The server has a valid certificate. *Flexible* causes redirect loops; *Full* does not verify the certificate. |
| Proxy status | **Proxied (orange)** | Required after installation, because of the lock. |
| WebSockets (Network) | On (the default) | Odoo live features: chat, notifications, POS. |
| Always Use HTTPS | Optional | Nginx already redirects HTTP to HTTPS. |

## Certificates and renewal

- Certbot obtains the certificate with the Nginx plugin and enables HTTPS with
  a redirect. The installer then adds HSTS (`max-age=1 year`, `includeSubDomains`).
- Renewal is automatic (systemd timer installed by Certbot). With the orange cloud ON,
  Let's Encrypt reaches the server through Cloudflare, which the lock allows.
- Test a renewal at any time:

```bash
sudo certbot renew --cert-name erp.example.com --dry-run
sudo certbot certificates
```

`odoo-manage status` shows how many days the certificate has left.

> `delete_odoo.sh` deletes the instance's certificate, except with `--keep-db` (a
> reinstall uses it again) or when another site uses it. To remove a certificate
> yourself: `sudo certbot delete --cert-name erp.example.com`.

## Keeping Cloudflare's IP ranges up to date

The ranges are downloaded from `cloudflare.com/ips-v4` and `/ips-v6` at install time.
A built-in list is used if the download fails. Cloudflare changes them rarely; to
refresh:

```bash
sudo odoo-manage cf-refresh            # add new ranges
sudo odoo-manage cf-refresh --prune    # also remove ranges Cloudflare no longer lists
```

`cf-refresh` also rewrites the real-IP file. Run it once on servers installed with an
older version to enable the real visitor IP.

This is also in the menu: **Security → Refresh Cloudflare IP ranges**.

## Without Cloudflare

Use `--no-cloudflare` (or answer **No** in the wizard). Ports 80/443 are then open to
everyone and the certificate is obtained the same way.

If another instance on the server already uses the lock, the installer warns first:
opening 80/443 exposes that instance's origin IP too.

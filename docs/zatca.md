# ZATCA e-invoicing (Saudi Arabia)

[← Back to README](../README.md)

Odoo's Saudi localization (`l10n_sa_edi`) sends invoices to ZATCA's *Fatoora* platform.
The server needs outbound HTTPS to ZATCA, and PDF invoices need wkhtmltopdf (installed
by default) and Arabic fonts (`fonts-noto-core`, installed by the toolkit).

## Connectivity checks

```bash
# DNS resolution
nslookup gw-fatoora.zatca.gov.sa && echo "DNS OK" || echo "DNS failed — check /etc/resolv.conf"

# Production endpoint
curl -s -o /dev/null -w "HTTP %{http_code}\n" \
  https://gw-fatoora.zatca.gov.sa/e-invoicing/core/compliance

# Sandbox / simulation endpoint
curl -s -o /dev/null -w "HTTP %{http_code}\n" \
  https://gw-fatoora-uat.zatca.gov.sa/e-invoicing/core/compliance
```

Any HTTP status (even `401`/`405`) means the endpoint is reachable. `000` means a
network, DNS or firewall problem on the server side.

## Watching ZATCA activity in the log

```bash
sudo tail -f /var/log/<instance>/<instance>-server.log | grep -iE 'zatca|fatoora|l10n_sa'
```

## Notes

- UFW only filters **incoming** traffic here; outbound HTTPS to ZATCA is not blocked.
- Use a separate test database (for example one restored with
  `odoo-manage restore … --neutralize`) for onboarding in simulation mode before
  production.

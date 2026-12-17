# Preparing a new server

[← Back to README](../README.md)

Do these steps once on a new Ubuntu server, **before** running `install_odoo.sh`.
The installer sets up the firewall (UFW), Nginx and Cloudflare. It does not touch SSH
or system updates, because a mistake there can lock you out of your own server.

`sudo odoo-manage security --instance <name>` checks every step below, under
**Server**.

- [1. An admin user](#1-an-admin-user)
- [2. Update the system](#2-update-the-system)
- [3. Log in with an SSH key](#3-log-in-with-an-ssh-key)
- [4. Turn off password and root login](#4-turn-off-password-and-root-login)
- [5. fail2ban](#5-fail2ban)
- [6. Automatic security updates](#6-automatic-security-updates)
- [7. Time zone](#7-time-zone)
- [8. Swap](#8-swap)
- [Checklist](#checklist)

In the examples, `203.0.113.10` is the server and `myadmin` is your admin user.

---

## 1. An admin user

Log in as `root` (or the user your provider gave you) and create your own admin user:

```bash
adduser myadmin
usermod -aG sudo myadmin
```

Use your own name. Do not call it `odoo` or an instance name: each Odoo instance
gets a system user with the instance's name.

Log out and log in again as `myadmin`. No reboot is needed.

## 2. Update the system

```bash
sudo apt update && sudo apt upgrade -y && sudo apt autoremove -y
```

If `/var/run/reboot-required` exists afterwards, reboot once:

```bash
sudo reboot
```

If `apt` stops with `dpkg was interrupted` or another dpkg error, the provider's image
came with an unfinished update. Fix it before going on: see
[apt or dpkg errors on a new server](troubleshooting.md#apt-or-dpkg-errors-on-a-new-server).

## 3. Log in with an SSH key

A key cannot be guessed. A password can.

**On Windows (PowerShell):**

```powershell
ssh-keygen -t ed25519
type $env:USERPROFILE\.ssh\id_ed25519.pub | ssh myadmin@203.0.113.10 "mkdir -p ~/.ssh && cat >> ~/.ssh/authorized_keys && chmod 700 ~/.ssh && chmod 600 ~/.ssh/authorized_keys"
```

**On Linux or macOS:**

```bash
ssh-keygen -t ed25519
ssh-copy-id myadmin@203.0.113.10
```

At `Enter file in which to save the key`, **press Enter only**. Do not type a name:
the key would be saved under that name in the current folder, and the next command
would not find it. A passphrase protects the key if your computer is stolen.

On Windows, `Cannot find path ...\.ssh\id_ed25519.pub` means the key is not there. Press
Ctrl+C at the password prompt (nothing would be copied), create the key, then run the
command again.

Test it: `ssh myadmin@203.0.113.10` must log in **without asking for the server
password**. Do not go on until it does.

## 4. Turn off password and root login

```bash
sudo tee /etc/ssh/sshd_config.d/00-hardening.conf >/dev/null <<'EOF'
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitRootLogin no
EOF
sudo sshd -t && sudo systemctl restart ssh
```

- **Why `00-`.** SSH uses the **first** value it finds, and files are read in name
  order. Ubuntu cloud images often have `50-cloud-init.conf` with
  `PasswordAuthentication yes`, which would win over a file named `99-…`.
- **Keep your current session open.** Open a **new** terminal and log in again. Close
  the old one only when that works. If it fails, delete the file from the old session
  and restart SSH.

Check the result:

```bash
sudo sshd -T | grep -E '^(passwordauthentication|permitrootlogin)'
```

From now on only your key opens the server. Keep a copy of the private key
(`id_ed25519`) in a safe place. If you lose it, log in through your provider's web
console (VNC/KVM) and add a new key to `~/.ssh/authorized_keys`. `sudo` still asks
for your user's password; that is expected.

## 5. fail2ban

Bans IP addresses after repeated failed SSH logins:

```bash
sudo apt install -y fail2ban
sudo systemctl enable --now fail2ban
sudo fail2ban-client status sshd
```

The last command must show the `sshd` jail. On Ubuntu it is on by default.

## 6. Automatic security updates

Ubuntu installs security updates by itself through `unattended-upgrades`. Make sure it
is on, and let it reboot **only when an update needs it**, at a quiet hour:

```bash
sudo apt install -y unattended-upgrades
sudo dpkg-reconfigure -plow unattended-upgrades        # answer Yes
sudo tee /etc/apt/apt.conf.d/52unattended-upgrades-local >/dev/null <<'EOF'
Unattended-Upgrade::Automatic-Reboot "true";
Unattended-Upgrade::Automatic-Reboot-Time "04:00";
Unattended-Upgrade::Remove-Unused-Dependencies "true";
EOF
```

**Do not add a cron job** such as `apt upgrade -y && reboot`:

- it restarts the server, and Odoo, every day, even when nothing needs it. Backups,
  reports and `queue_job` jobs running at that time are cut off;
- it competes with `unattended-upgrades` for the apt lock, and one of them fails;
- an unattended `apt upgrade` can stop at a configuration question and leave dpkg
  half-finished.

If you already have such a job, remove it with `sudo crontab -e`.

## 7. Time zone

Backup schedules and log times use the server's time zone:

```bash
timedatectl
sudo timedatectl set-timezone Asia/Riyadh      # your zone: timedatectl list-timezones
```

## 8. Swap

Many VPS have no swap. When RAM runs out, Linux kills a process, often an Odoo worker
or PostgreSQL. A swap file gives a safety margin:

```bash
swapon --show                       # empty = no swap
sudo fallocate -l 4G /swapfile
sudo chmod 600 /swapfile
sudo mkswap /swapfile
sudo swapon /swapfile
echo '/swapfile none swap sw 0 0' | sudo tee -a /etc/fstab
echo 'vm.swappiness=10' | sudo tee /etc/sysctl.d/99-swappiness.conf
sudo sysctl -p /etc/sysctl.d/99-swappiness.conf
```

Use about 2–4 GB. `swappiness=10` makes the server use swap only when RAM is really
short.

## Checklist

| Step | Check | Expected |
|---|---|---|
| Admin user | `groups` | includes `sudo` |
| SSH key | new login | no password asked |
| Password login off | `sudo sshd -T \| grep passwordauthentication` | `no` |
| Root login off | `sudo sshd -T \| grep permitrootlogin` | `no` |
| fail2ban | `sudo fail2ban-client status sshd` | jail listed |
| Automatic updates | `apt-config dump \| grep Unattended-Upgrade` | `"1"` |
| No reboot cron | `sudo crontab -l` | no `apt upgrade` / `reboot` |
| Time zone | `timedatectl` | your zone |
| Swap | `swapon --show` | one line |

Then install Odoo: see [Installation](installation.md).

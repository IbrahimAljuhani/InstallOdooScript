#!/bin/bash
################################################################################
# Odoo Multi-Instance Installation Script
# Author: Ibrahim Aljuhani
# Version: 3.3.2
# Supports: Ubuntu 22.04+
# Architecture: Configuration-First Pattern (Gather → Validate → Execute)
# Modes: Interactive | Non-Interactive | Dry-Run
################################################################################
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive

# ─────────────────────────────────────────────────────────────────────────────
#  Color Definitions
# ─────────────────────────────────────────────────────────────────────────────
# Odoo theme: purple accent, teal for success, grey labels.
# Off when the output is not a terminal (| tee, logs) or when NO_COLOR is set
# (https://no-color.org), so saved output stays free of escape codes.
if [[ -t 1 && -z "${NO_COLOR:-}" && "${TERM:-dumb}" != "dumb" ]]; then
    _ncol=$(tput colors 2>/dev/null || true); [[ "$_ncol" =~ ^[0-9]+$ ]] || _ncol=8
    if (( _ncol >= 256 )); then
        ACCENT='\033[38;5;133m'; GREEN='\033[38;5;37m'; LABEL='\033[38;5;247m'
    else
        ACCENT='\033[0;35m';     GREEN='\033[0;36m';    LABEL='\033[2m'
    fi
    YELLOW='\033[1;33m'; RED='\033[0;31m'; BOLD='\033[1m'; NC='\033[0m'
else
    ACCENT=''; GREEN=''; LABEL=''; YELLOW=''; RED=''; BOLD=''; NC=''
fi
CYAN="$ACCENT"; BLUE="$ACCENT"; PURPLE="$ACCENT"

# Ctrl+C / kill: say so plainly. Without this, an interrupted command (e.g. the
# git clone) looked like a real failure ("branch may not exist", "[FATAL] …").
INTERRUPTED=false
ERROR_SHOWN=false   # an error message was already printed (on_exit adds none)
CURRENT_STEP="configuration (nothing was installed)"
on_interrupt() {
    INTERRUPTED=true
    trap - INT TERM
    echo "" >&2
    echo -e "${YELLOW}[⚠ WARN ]${NC} Installation interrupted (Ctrl+C) during: ${CURRENT_STEP}." >&2
    exit 130
}
trap on_interrupt INT TERM
on_err() {
    $INTERRUPTED && return 0
    # 130/143: a command run through sudo was stopped by Ctrl+C / kill (see print_error).
    if (( $1 == 130 || $1 == 143 )); then on_interrupt; fi
    ERROR_SHOWN=true
    echo -e "${RED}[FATAL]${NC} Script aborted unexpectedly at line $2 — check the output above." >&2
}
trap 'on_err $? $LINENO' ERR

print_info()      { echo -e "${GREEN}[✔ DONE ]${NC} $1"; }
print_warn()      { echo -e "${YELLOW}[⚠ WARN ]${NC} $1"; }
# `cmd || print_error "…"`: $? on entry is cmd's exit status. 130/143 means the
# command was stopped by Ctrl+C / kill. Commands run through sudo exit with that
# status instead of dying from the signal, so bash never runs the INT trap for
# them — report the interruption here instead of a misleading error.
print_error()     {
    local rc=$?
    if (( rc == 130 || rc == 143 )) || $INTERRUPTED; then on_interrupt; fi
    ERROR_SHOWN=true
    echo -e "${RED}[✖ ERROR]${NC} $1"; exit 1
}
print_step()      { echo -e "${CYAN}[  ==>  ]${NC} $1"; }
print_danger()    { echo -e "${RED}[🔥 WARN ]${NC} $1"; }
print_security()  { echo -e "${PURPLE}[🔒 SEC  ]${NC} $1"; }

# ─── Boxes ───────────────────────────────────────────────────────────────────
# Every box has the same inner width and is padded by code, never by hand.
# Titles and values must be ASCII; an emoji is passed separately as the icon
# (it is two columns wide, which ${#…} cannot know).
BOX_W=66
BOX_C="$ACCENT"                     # frame colour
box_hr()     { local s; printf -v s '%*s' "$BOX_W" ''; echo "${s// /═}"; }
box_top()    { echo -e "${BOX_C}╔$(box_hr)╗${NC}"; }
box_mid()    { echo -e "${BOX_C}╠$(box_hr)╣${NC}"; }
box_bottom() { echo -e "${BOX_C}╚$(box_hr)╝${NC}"; }
box_title() {   # box_title <text> [icon]
    local text="$1" icon="${2:-}" len l r
    len=${#text}
    if [[ -n "$icon" ]]; then text="$icon  $text"; len=$((len + 4)); fi
    l=$(( (BOX_W - len) / 2 )); r=$(( BOX_W - len - l ))
    printf "${BOX_C}║${NC}%*s${BOLD}%s${NC}%*s${BOX_C}║${NC}\n" "$l" "" "$text" "$r" ""
}
# Values and text are never cut: paths, URLs and passwords must stay copyable.
box_row() {     # box_row <label> <value> [value colour]
    local label="$1" val="$2" vc="${3:-}" max=$(( BOX_W - 27 )) wide=$(( BOX_W - 5 ))
    if (( ${#val} <= max )); then
        printf "${BOX_C}║${NC}  ${LABEL}%-22s${NC} : ${vc}%-${max}s${NC}${BOX_C}║${NC}\n" "$label" "$val"
        return
    fi
    # Too long for the value column: the whole value goes on the lines below
    printf "${BOX_C}║${NC}  ${LABEL}%-22s${NC} : %-${max}s${BOX_C}║${NC}\n" "$label" ""
    while [[ -n "$val" ]]; do
        printf "${BOX_C}║${NC}    ${vc}%-${wide}s${NC} ${BOX_C}║${NC}\n" "${val:0:wide}"
        val="${val:wide}"
    done
}
box_line() {    # box_line <text> — a free text line; long text wraps at a space
    local text="$1" max=$(( BOX_W - 2 )) line cut
    while (( ${#text} > max )); do
        line="${text:0:max-1}"; cut="${line% *}"     # wrapped lines keep a space before the frame
        # Break at the last space, unless that leaves a very short line
        if [[ "${text:max-1:1}" != " " ]] && (( ${#cut} < ${#line} && ${#cut} > max / 2 )); then
            line="$cut"
        fi
        printf "${BOX_C}║${NC}  %-${max}s${BOX_C}║${NC}\n" "$line"
        text="${text:${#line}}"; text="${text# }"
    done
    printf "${BOX_C}║${NC}  %-${max}s${BOX_C}║${NC}\n" "$text"
}

print_banner() {
    echo ""
    box_top
    box_title "Odoo Multi-Instance Installer"
    box_title "Version 3.3.2"
    box_bottom
    echo ""
}

print_divider() {
    echo -e "${BLUE}──────────────────────────────────────────────────────────────────${NC}"
}

print_section() {
    echo ""
    echo -e "${BOLD}${CYAN}▶ $1${NC}"
    print_divider
}

# ─────────────────────────────────────────────────────────────────────────────
#  Global Configuration
# ─────────────────────────────────────────────────────────────────────────────
CONFIG_MODE="interactive"    # interactive | non-interactive | dry-run
DRY_RUN=false

OE_USER=""
OE_VERSION=""
OE_PORT=""
GEVENT_PORT=""
NGINX_CHOICE="n"
NGINX_DOMAIN=""
SSL_CHOICE="n"
LETSENCRYPT_EMAIL=""
# wkhtmltopdf is the ONLY PDF engine in Odoo 17–20 (Odoo 20 wraps it in the
# auto-installed base_report_wkhtmltox module) — without it, PDF reports and
# invoices fail. Enabled by default; disable with --no-wkhtmltopdf.
INSTALL_WKHTMLTOPDF="True"
INSTALL_QUEUE_JOB="False"
# Odoo worker processes. "auto" = sized from CPU/RAM when Nginx is used
# (prefork needs a proxy to route /websocket to gevent_port), 0 without Nginx.
OE_WORKERS="auto"
# Cloudflare-only firewall lock for 80/443. "auto" = on when a real domain is
# used (hides the VPS origin IP), off for raw-IP installs.
CLOUDFLARE_LOCK="auto"       # auto | true | false
CF_PROXY_OFF_AT_INSTALL=false  # set when the domain is not proxied during setup
OE_SUPERADMIN=""
NGINX_ACCESS_URL=""

SUPPORTED_VERSIONS="17.0 18.0 19.0 20.0"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SERVER_IP=$(hostname -I | awk '{print $1}')
SECRETS_FILE="/root/odoo-secrets.txt"
MANIFEST_DIR="/root/odoo-installs"
KEPT_FILESTORE_DIR="/root/odoo-kept-filestore"   # written by delete_odoo.sh --keep-db

# On a failed run, point to the cleanup command for the half-installed instance.
# Only when THIS run started the installation (not when it refused to start).
MARKER_CREATED=false
# Private temp directory of this run (random name — no predictable /tmp paths).
# Created on first use by work_tmp; removed on exit.
WORK_TMP=""
work_tmp() {
    if [[ -z "$WORK_TMP" ]]; then
        WORK_TMP=$(mktemp -d /tmp/odoo-install.XXXXXXXX) || print_error "Could not create a temporary directory in /tmp."
        chmod 755 "$WORK_TMP"   # root-owned: readable by the instance user and apt, writable by root only
    fi
}
on_exit() {
    local rc=$?
    [[ -z "$WORK_TMP" ]] || rm -rf "$WORK_TMP"
    # set -e stops the script silently when a command fails inside a function
    # (the ERR trap does not run there). Say where it stopped.
    if (( rc != 0 )) && ! $ERROR_SHOWN && ! $INTERRUPTED; then
        echo -e "${RED}[✖ ERROR]${NC} Installation stopped during: ${CURRENT_STEP} (exit $rc). The cause is in the output above." >&2
    fi
    if (( rc != 0 )) && $MARKER_CREATED && [ -f "$MANIFEST_DIR/.installing_$OE_USER" ]; then
        echo -e "${YELLOW}[⚠ WARN ]${NC} Installation of '$OE_USER' did not finish. Clean it up with:" >&2
        echo "            sudo ./delete_odoo.sh --instance $OE_USER     (or run this installer again)" >&2
    fi
}
trap on_exit EXIT

# ─────────────────────────────────────────────────────────────────────────────
#  Validation Helpers
# ─────────────────────────────────────────────────────────────────────────────
check_instance_exists() {
    local user="$1"
    id "$user" &>/dev/null && return 0
    [ -f "/etc/${user}-server.conf" ] && return 0
    systemctl list-unit-files --type=service 2>/dev/null | grep -c "^${user}-server\.service" >/dev/null && return 0
    return 1
}

check_port_in_use() {
    local port="$1"
    ss -tuln 2>/dev/null | grep -c ":$port\b" >/dev/null && return 0
    return 1
}

# A port written in another instance's config is taken even while that instance
# is stopped (check_port_in_use only sees listening ports).
port_in_configs() {
    local port="$1" f
    for f in /etc/*-server.conf; do
        [ -f "$f" ] || continue
        [[ "$f" == "/etc/${OE_USER}-server.conf" ]] && continue
        grep -qE "^[[:space:]]*(http_port|gevent_port|longpolling_port)[[:space:]]*=[[:space:]]*${port}[[:space:]]*$" "$f" && return 0
    done
    return 1
}

port_taken() { check_port_in_use "$1" || port_in_configs "$1"; }

# Both ports of the instance: HTTP and gevent/WebSocket (= HTTP + 3). Prints the
# reason and returns 1 when one of them cannot be used.
ports_available() {
    local http="$1" gev=$(( $1 + 3 ))
    if port_taken "$http"; then
        print_warn "Port $http is already used (by a running service or another Odoo instance)."
        return 1
    fi
    if (( gev > 65535 )) || port_taken "$gev"; then
        print_warn "Port $gev is already used — it would be this instance's gevent/WebSocket port (HTTP port + 3). Choose another HTTP port."
        return 1
    fi
    return 0
}

check_nginx_installed() {
    command -v nginx &>/dev/null
}

# SSH port(s) actually in use. Sources (union):
#   • sshd -T        : effective sshd_config Port (Ubuntu 24.04's ssh.socket
#                      generator also takes its port from here)
#   • ss listeners   : sockets owned by sshd or by systemd socket activation
#   • 22             : always kept as a safe fallback
detect_ssh_ports() {
    {
        echo 22
        sshd -T 2>/dev/null | awk '$1 == "port" {print $2}'
        ss -tlnpH 2>/dev/null | awk '/"sshd"/ {n=split($4, a, ":"); print a[n]}'
        systemctl show ssh.socket -p Listen 2>/dev/null \
            | grep -oE '[0-9]+ \(Stream\)' | awk '{print $1}'
    } | grep -E '^[0-9]+$' | sort -un
}

# Poll until the given systemd service becomes active, or give up after ~60s.
# Shared by step_start_service (initial boot) and step_configure_nginx (the
# restart after appending proxy_mode) so both wait-and-verify the same way
# instead of firing systemctl restart and silently trusting it worked.
wait_for_service_active() {
    local service="$1"
    for i in $(seq 1 20); do
        sleep 3
        if sudo systemctl is-active --quiet "$service"; then
            print_info "Service '$service' is running ($((i * 3))s)."
            return 0
        fi
        print_warn "Not ready yet... ($((i * 3))s elapsed)"
    done
    return 1
}

# Strict check: only returns true if ALL FOUR artifacts created by this script's
# own install flow are present. Mirrors delete_odoo.sh's is_odoo_instance() —
# used to gate any destructive action (userdel/rm -rf) so a name collision with
# an unrelated system user (e.g. 'backup', 'deploy') can never trigger deletion.
is_odoo_instance() {
    local user="$1"
    ! is_reserved_name "$user"                               &&
    [ -f "/etc/${user}-server.conf" ]                        &&
    [ -f "/etc/systemd/system/${user}-server.service" ]      &&
    [ -d "/$user/${user}-server" ]                           &&
    [ -f "/$user/${user}-server/odoo-bin" ]
}

# The instance home is /<name>. A name equal to a top-level system directory
# (var, opt, home, srv…) would make the installer chown -R that directory and
# delete_odoo.sh rm -rf it — such names are never accepted, by any script.
RESERVED_NAMES="bin boot cdrom dev etc home lib lib32 lib64 libx32 lost+found media mnt
opt proc root run sbin snap srv swap sys tmp usr var"
is_reserved_name() {
    local n
    for n in $RESERVED_NAMES; do [[ "$1" == "$n" ]] && return 0; done
    return 1
}

# Marker of an installation that started but did not finish. It lets
# delete_odoo.sh clean up a half-installed instance (user/role created, but
# no config/service yet) that is_odoo_instance() would otherwise refuse.
partial_marker()    { echo "$MANIFEST_DIR/.installing_$1"; }
is_partial_install() { [ -f "$(partial_marker "$1")" ]; }

# /<name> exists but belongs to neither an instance nor an unfinished install
home_path_conflict() {
    [ -e "/$1" ] && ! is_odoo_instance "$1" && ! is_partial_install "$1"
}

# In Cloudflare lock mode UFW allows ports 80/443 ONLY from Cloudflare's
# published IP ranges (apply_cloudflare_lock, after the certificate). If the
# domain is not proxied (orange cloud OFF) the site is unreachable once the
# lock is active, so this check reports the DNS state up front. Proxy OFF
# during setup is a supported workflow (direct Let's Encrypt validation) and
# only produces a reminder to turn the orange cloud ON afterwards.
# Requires $CF_IPV4_LIST / $CF_IPV6_LIST to already be populated by the caller.
warn_if_domain_not_behind_cloudflare() {
    local domain="$1"

    if [[ "$domain" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] || [[ "$domain" == *:* ]]; then
        print_warn "Domain is set to a raw IP address ('$domain'), not a hostname."
        print_warn "Cloudflare proxying only applies to actual domain names — a raw IP"
        print_warn "can NEVER be behind Cloudflare. The firewall will only allow port"
        print_warn "80/443 from Cloudflare IPs, so this site will be UNREACHABLE from"
        print_warn "the public internet after setup (SSH on port 22 is unaffected)."
        _cf_confirm_continue
        return
    fi

    local resolved_ip
    resolved_ip=$(getent ahostsv4 "$domain" 2>/dev/null | awk '{print $1}' | head -1)
    if [[ -z "$resolved_ip" ]]; then
        print_warn "Could not resolve '$domain' to an IP address right now."
        print_warn "If you just created the DNS record, this may just be propagation"
        print_warn "delay — but if it doesn't resolve, or doesn't resolve through"
        print_warn "Cloudflare (orange-cloud enabled), the site will be UNREACHABLE"
        print_warn "after setup, since UFW only allows Cloudflare IPs on port 80/443."
        _cf_confirm_continue
        return
    fi

    # The ranges go through the environment, never into the Python code itself.
    if command -v python3 &>/dev/null && CF_RANGES="$CF_IPV4_LIST $CF_IPV6_LIST" python3 -I - "$resolved_ip" <<'PYEOF'
import ipaddress, os, sys
ip = ipaddress.ip_address(sys.argv[1])
ranges = os.environ.get("CF_RANGES", "").split()
for r in ranges:
    r = r.strip()
    if not r:
        continue
    try:
        if ip in ipaddress.ip_network(r, strict=False):
            sys.exit(0)
    except ValueError:
        continue
sys.exit(1)
PYEOF
    then
        print_info "Domain '$domain' resolves to $resolved_ip — confirmed behind Cloudflare."
    else
        # Supported workflow: proxy (orange cloud) OFF during setup so Let's
        # Encrypt validates directly, then ON afterwards. The firewall lock is
        # applied after the certificate, so this is a reminder, not an error.
        CF_PROXY_OFF_AT_INSTALL=true
        print_warn "Domain '$domain' resolves to $resolved_ip — not a Cloudflare IP (proxy is OFF)."
        print_warn "OK for setup: the certificate is requested first, then the firewall is"
        print_warn "locked to Cloudflare. Turn the orange cloud ON right after installation,"
        print_warn "otherwise the site will be unreachable."
    fi
}

# Final decision on the Cloudflare-only firewall lock (both modes):
#   no Nginx        → not applicable
#   raw IP          → off (no domain to proxy; nothing to hide)
#   domain + auto   → on  (default: protect the VPS origin IP)
resolve_cloudflare_lock() {
    if ! [[ "$NGINX_CHOICE" =~ ^(y|yes)$ ]]; then
        CLOUDFLARE_LOCK="false"
        return
    fi
    if is_ip_address "$NGINX_DOMAIN"; then
        [[ "$CLOUDFLARE_LOCK" == "true" ]] && \
            print_warn "Cloudflare lock ignored — '$NGINX_DOMAIN' is an IP address, not a domain."
        CLOUDFLARE_LOCK="false"
        return
    fi
    [[ "$CLOUDFLARE_LOCK" == "auto" ]] && CLOUDFLARE_LOCK="true"
    return 0
}

# Final worker count (both modes). Odoo's guideline is 2×CPU+1 workers;
# memory is budgeted at ~350 MB per worker (mix of light requests and heavy
# reports/imports) after reserving 1 GB for the OS and PostgreSQL. The budget
# is shared with the other Odoo instances already on this server.
#   no Nginx → 0 (threaded): in prefork mode /websocket must be routed to
#              gevent_port by a reverse proxy, otherwise live features break.
resolve_workers() {
    local manual=false others share
    others=$(grep -lE '^(gevent_port|longpolling_port)' /etc/*-server.conf 2>/dev/null \
             | grep -vxF "/etc/${OE_USER}-server.conf" | wc -l || true)
    [[ "$others" =~ ^[0-9]+$ ]] || others=0
    share=$(( others + 1 ))

    if [[ "$OE_WORKERS" != "auto" ]]; then
        [[ "$OE_WORKERS" =~ ^[0-9]+$ ]] || print_error "Invalid --workers: '$OE_WORKERS' (use auto, 0 or a positive number)."
        if (( OE_WORKERS > 0 )) && ! [[ "$NGINX_CHOICE" =~ ^(y|yes)$ ]]; then
            print_warn "--workers $OE_WORKERS without Nginx: /websocket cannot be routed to the"
            print_warn "gevent port, so live features (chat, notifications, POS) will not work."
        fi
        manual=true
    elif ! [[ "$NGINX_CHOICE" =~ ^(y|yes)$ ]]; then
        OE_WORKERS=0
    else
        local cpu ram_mb by_cpu by_ram
        cpu=$(nproc 2>/dev/null || echo 1)
        ram_mb=$(awk '/^MemTotal:/ {print int($2/1024)}' /proc/meminfo 2>/dev/null || echo 1024)
        by_cpu=$(( (2 * cpu + 1) / share ))
        by_ram=$(( (ram_mb - 1024) / 350 / share ))
        OE_WORKERS=$(( by_cpu < by_ram ? by_cpu : by_ram ))
        # One worker in prefork is worse than threaded mode — fall back to 0.
        if (( OE_WORKERS < 2 )); then OE_WORKERS=0; fi
    fi
    size_db_pool "$manual" "$share"
}

# clamp <value> <min> <max>
clamp() {
    local v=$1
    if (( v < $2 )); then v=$2; fi
    if (( v > $3 )); then v=$3; fi
    echo "$v"
}

# PostgreSQL connection budget. Every Odoo process keeps its own pool of up to
# db_maxconn connections, and all instances share one PostgreSQL whose
# max_connections is 100 by default. Without a budget, a large server
# (e.g. 33 workers × db_maxconn 16) could open far more connections than
# PostgreSQL accepts and fail with "too many connections" under load.
#   budget per instance = (max_connections − 15 reserved) / instances
#   prefork : gevent pool = budget/4 (8–32); each worker and the cron worker
#             get the rest, 4–16 each (a worker serves one request at a time;
#             the pool closes idle connections when it is full).
#             Auto mode lowers the worker count until this fits.
#   threaded: one process, db_maxconn = budget (16–64; Odoo default 64).
PG_MAX_CONN=100
DB_MAXCONN=64
DB_MAXCONN_GEVENT=0
DB_CONN_TOTAL=0
size_db_pool() {
    local manual=$1 share=$2 budget v maxw
    if command -v psql >/dev/null 2>&1 && systemctl is-active --quiet postgresql 2>/dev/null; then
        v=$(timeout 5 sudo -u postgres psql -tAc 'SHOW max_connections' 2>/dev/null || true)
        if [[ "$v" =~ ^[0-9]+$ ]]; then PG_MAX_CONN=$v; fi
    fi
    budget=$(( (PG_MAX_CONN - 15) / share ))
    if (( budget < 16 )); then budget=16; fi

    if (( OE_WORKERS > 0 )); then
        DB_MAXCONN_GEVENT=$(clamp $(( budget / 4 )) 8 32)
        if ! $manual; then
            maxw=$(( (budget - DB_MAXCONN_GEVENT) / 4 - 1 ))
            if (( OE_WORKERS > maxw )); then
                if (( maxw < 2 )); then maxw=0; fi
                print_info "Workers limited to $maxw (PostgreSQL max_connections = $PG_MAX_CONN, shared by $share instance(s))."
                OE_WORKERS=$maxw
            fi
        fi
    fi

    if (( OE_WORKERS > 0 )); then
        DB_MAXCONN=$(clamp $(( (budget - DB_MAXCONN_GEVENT) / (OE_WORKERS + 1) )) 4 16)
        DB_CONN_TOTAL=$(( (OE_WORKERS + 1) * DB_MAXCONN + DB_MAXCONN_GEVENT ))
        if $manual && (( DB_CONN_TOTAL > budget )); then
            print_warn "--workers $OE_WORKERS may open up to $DB_CONN_TOTAL PostgreSQL connections;"
            print_warn "this instance's share of max_connections ($PG_MAX_CONN) is about $budget."
        fi
    else
        DB_MAXCONN_GEVENT=0
        DB_MAXCONN=$(clamp "$budget" 16 64)
        DB_CONN_TOTAL=$DB_MAXCONN
    fi
    return 0
}

_cf_confirm_continue() {
    if [[ "$CONFIG_MODE" != "interactive" ]]; then
        print_warn "Continuing anyway (non-interactive mode) — review the warning above."
        return
    fi
    read -rp "  Continue anyway? (y/N): " _CF_CHOICE
    _CF_CHOICE=$(echo "$_CF_CHOICE" | tr '[:upper:]' '[:lower:]')
    if [[ "$_CF_CHOICE" != "y" && "$_CF_CHOICE" != "yes" ]]; then
        print_error "Aborted. Fix DNS/Cloudflare proxying for the domain and re-run."
    fi
}

validate_instance_name() {
    [[ "$1" =~ ^[a-z][a-z0-9_-]*$ ]]
}

validate_port_range() {
    [[ "$1" =~ ^[0-9]+$ ]] && [ "$1" -ge 1024 ] && [ "$1" -le 65535 ]
}

is_ip_address() {
    [[ "$1" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] || [[ "$1" == *:* ]]
}

# Hostname (e.g. erp.example.com) or IP. Prevents broken/injected values from
# reaching the Nginx config and the JSON manifest.
validate_domain() {
    local d="$1"
    is_ip_address "$d" && return 0
    [[ ${#d} -le 253 ]] &&
    [[ "$d" =~ ^([a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?\.)+[a-zA-Z]{2,63}$ ]]
}

# ─────────────────────────────────────────────────────────────────────────────
#  Odoo ↔ Python Compatibility
#  Source: odoo/release.py + requirements.txt of each branch
#    17.0 / 18.0 / 19.0 → Python 3.10+   (Ubuntu 22.04 and newer)
#    20.0               → Python 3.12+   (Ubuntu 24.04 and newer), PostgreSQL 16+
#  Highest Python covered by official pins: 3.14
# ─────────────────────────────────────────────────────────────────────────────
get_python_version() {
    python3 -I -c 'import sys; print("%d.%d" % sys.version_info[:2])' 2>/dev/null || echo "0.0"
}

odoo_min_python() {
    case "$1" in
        20.0) echo "3.12" ;;
        *)    echo "3.10" ;;
    esac
}

# Returns 0 when "$1" (X.Y) >= "$2" (X.Y)
version_ge() {
    local a_maj a_min b_maj b_min
    IFS='.' read -r a_maj a_min <<< "$1"
    IFS='.' read -r b_maj b_min <<< "$2"
    (( a_maj > b_maj || (a_maj == b_maj && a_min >= b_min) ))
}

# Returns 0 if the given Odoo version can run on this server's python3.
check_odoo_python_compat() {
    local ver="$1" py min
    py=$(get_python_version)
    min=$(odoo_min_python "$ver")
    version_ge "$py" "$min"
}

warn_if_python_too_new() {
    local py
    py=$(get_python_version)
    if version_ge "$py" "3.15"; then
        print_warn "Python $py is newer than any version covered by Odoo's official pins (max 3.14)."
        print_warn "Python dependencies may need to be compiled and could fail to install."
    elif [[ "$py" == "3.14" ]]; then
        print_warn "Python 3.14 (Ubuntu 26.04): some dependencies may lack prebuilt wheels and be compiled from source."
    fi
}

# ─────────────────────────────────────────────────────────────────────────────
#  CLI Argument Parsing
# ─────────────────────────────────────────────────────────────────────────────
parse_arguments() {
    while [[ $# -gt 0 ]]; do
        case $1 in
            --non-interactive)  CONFIG_MODE="non-interactive"; shift ;;
            --dry-run)          DRY_RUN=true; CONFIG_MODE="non-interactive"; shift ;;
            --instance)         require_value "$@"; OE_USER="$2"; shift 2 ;;
            --version)          require_value "$@"; OE_VERSION="$2"; shift 2 ;;
            --port)             require_value "$@"; OE_PORT="$2"; shift 2 ;;
            --nginx)            NGINX_CHOICE="y"; shift ;;
            --domain)           require_value "$@"; NGINX_DOMAIN="$2"; shift 2 ;;
            --ssl)              SSL_CHOICE="y"; shift ;;
            --email)            require_value "$@"; LETSENCRYPT_EMAIL="$2"; shift 2 ;;
            --wkhtmltopdf)      INSTALL_WKHTMLTOPDF="True"; shift ;;
            --no-wkhtmltopdf)   INSTALL_WKHTMLTOPDF="False"; shift ;;
            --queue-job)        INSTALL_QUEUE_JOB="True"; shift ;;
            --workers)          require_value "$@"; OE_WORKERS="$2"; shift 2 ;;
            --cloudflare)       CLOUDFLARE_LOCK="true"; shift ;;
            --no-cloudflare)    CLOUDFLARE_LOCK="false"; shift ;;
            --help|-h)          show_help; exit 0 ;;
            *)                  ERROR_SHOWN=true; echo -e "${RED}[✖ ERROR]${NC} Unknown option: '$1' (see --help)" >&2; exit 1 ;;
        esac
    done
}

# Options that take a value must actually receive one (otherwise set -u
# aborts with an unhelpful FATAL message).
require_value() {
    if [[ $# -lt 2 || -z "$2" || "$2" == --* ]]; then
        ERROR_SHOWN=true
        echo -e "${RED}[✖ ERROR]${NC} Option '$1' requires a value (see --help)" >&2
        exit 1
    fi
}

show_help() {
    print_banner
    echo -e "${BOLD}Usage:${NC}"
    echo ""
    echo "  Interactive (default):"
    echo "    sudo ./install_odoo.sh"
    echo ""
    echo "  Non-Interactive:"
    echo "    sudo ./install_odoo.sh --non-interactive \\"
    echo "      --instance <name> --version <17.0|18.0|19.0|20.0> --port <port> \\"
    echo "      [--nginx] [--domain <domain>] [--ssl] [--email <email>] \\"
    echo "      [--no-cloudflare] [--no-wkhtmltopdf] [--queue-job] [--workers <N|auto>]"
    echo ""
    echo "  Dry-Run (simulate only):"
    echo "    sudo ./install_odoo.sh --dry-run --instance test --version 18.0 --port 8069"
    echo ""
    echo -e "${BOLD}Options:${NC}"
    printf "  %-22s %s\n" "--instance"      "Instance name (e.g., odoo-prod)"
    printf "  %-22s %s\n" "--version"       "Odoo version: 20.0 | 19.0 | 18.0 | 17.0 (20.0 needs Ubuntu 24.04+)"
    printf "  %-22s %s\n" "--port"          "HTTP port (default: 8069; gevent/websocket port = port + 3)"
    printf "  %-22s %s\n" "--nginx"         "Enable Nginx reverse proxy"
    printf "  %-22s %s\n" "--domain"        "Domain name for Nginx (default: server IP)"
    printf "  %-22s %s\n" "--ssl"           "Enable Let's Encrypt SSL (requires a real domain)"
    printf "  %-22s %s\n" "--email"         "Email for SSL notifications"
    printf "  %-22s %s\n" "--cloudflare"    "Force Cloudflare-only firewall for 80/443 (default with a domain)"
    printf "  %-22s %s\n" "--no-cloudflare" "Do not restrict 80/443 to Cloudflare IPs"
    printf "  %-22s %s\n" "--wkhtmltopdf"   "Install wkhtmltopdf (default: on — required for PDF reports)"
    printf "  %-22s %s\n" "--no-wkhtmltopdf" "Skip wkhtmltopdf (PDF reports will NOT work)"
    printf "  %-22s %s\n" "--queue-job"     "Install OCA queue_job and enable it as a server-wide module"
    printf "  %-22s %s\n" "--workers"       "Odoo worker processes: auto (default, from CPU/RAM with Nginx) | 0 | N"
    printf "  %-22s %s\n" "--dry-run"       "Simulate without making changes"
    printf "  %-22s %s\n" "--help, -h"      "Show this help message"
}

# ─────────────────────────────────────────────────────────────────────────────
#  Handle Existing Instance (with optional backup)
# ─────────────────────────────────────────────────────────────────────────────
handle_existing_instance() {
    local user="$1"

    # Defense in depth: never delete anything unless this is confirmed to be a
    # real Odoo instance created by this script (see is_odoo_instance()). The
    # caller already gates on this, but this function must never trust that
    # alone — a future caller or copy-paste elsewhere must not be able to turn
    # this into a generic "delete any system user" primitive.
    if is_reserved_name "$user" || { ! is_odoo_instance "$user" && ! is_partial_install "$user"; }; then
        print_error "'$user' is an existing system user/service but does not look like an Odoo instance created by this script (missing config, systemd unit, source dir, or odoo-bin). Refusing to delete it — choose a different instance name."
    fi

    # The actual removal is delegated to delete_odoo.sh (same directory) so
    # there is ONE tested deletion path: it backs up / drops every database
    # owned by the instance role (not only one named after the instance),
    # removes Nginx, logrotate, manifests and UFW rules, and asks the user to
    # type the instance name before deleting anything.
    local DELETE_SCRIPT="$SCRIPT_DIR/delete_odoo.sh"
    [[ -f "$DELETE_SCRIPT" ]] || print_error "delete_odoo.sh not found next to this script ($DELETE_SCRIPT). Download it to reinstall an existing instance."

    local DEL_ARGS=(--instance "$user")

    read -rp "  Create automatic backup before deletion? (Y/n): " BACKUP_CHOICE
    BACKUP_CHOICE=$(echo "${BACKUP_CHOICE:-y}" | tr '[:upper:]' '[:lower:]')
    [[ "$BACKUP_CHOICE" =~ ^(y|yes)$ ]] && DEL_ARGS+=(--backup)

    read -rp "  Also delete the PostgreSQL databases and role? (y/N): " DROP_DB_CHOICE
    if ! [[ "$(echo "$DROP_DB_CHOICE" | tr '[:upper:]' '[:lower:]')" =~ ^(y|yes)$ ]]; then
        # Keep the role and its databases: the reinstalled instance (same
        # name → same role) finds its existing data again.
        DEL_ARGS+=(--keep-db)
    fi

    bash "$DELETE_SCRIPT" "${DEL_ARGS[@]}" \
        || print_error "Deletion of '$user' did not complete — installation aborted."

    if is_odoo_instance "$user" || id "$user" &>/dev/null || is_partial_install "$user"; then
        print_error "Instance '$user' still exists after deletion — installation aborted."
    fi
    print_info "Instance '$user' removed — continuing with a fresh installation."
}

# ─────────────────────────────────────────────────────────────────────────────
#  Phase 1: Gather Inputs
# ─────────────────────────────────────────────────────────────────────────────
gather_inputs() {
    clear
    print_banner

    # ── Instance Name ──────────────────────────────────────────────────────
    print_section "Instance Configuration"
    while true; do
        read -rp "  Instance name (e.g., odoo-prod): " OE_USER
        if ! validate_instance_name "$OE_USER"; then
            print_warn "Invalid name. Must start with a lowercase letter and contain only: a-z 0-9 - _"
            OE_USER=""
            continue
        fi
        if is_reserved_name "$OE_USER"; then
            print_warn "'$OE_USER' is a system directory name (/$OE_USER) and cannot be used as an instance name."
            OE_USER=""
            continue
        fi
        if home_path_conflict "$OE_USER"; then
            print_warn "/$OE_USER already exists and is not an Odoo instance — choose another name."
            OE_USER=""
            continue
        fi
        if check_instance_exists "$OE_USER" || is_partial_install "$OE_USER"; then
            echo ""
            if is_partial_install "$OE_USER" && ! is_odoo_instance "$OE_USER"; then
                print_warn "A previous installation of '$OE_USER' did not finish."
                echo "  What would you like to do?"
                echo "    1) Clean it up and install again"
                echo "    2) Enter a different instance name"
                read -rp "  Choice (1/2): " CONFLICT_CHOICE
                case $CONFLICT_CHOICE in
                    1) handle_existing_instance "$OE_USER"; break ;;
                    2) OE_USER=""; continue ;;
                    *) print_warn "Invalid choice. Please enter 1 or 2."; OE_USER=""; continue ;;
                esac
            elif is_odoo_instance "$OE_USER"; then
                print_warn "Instance '$OE_USER' already exists!"
                echo "  What would you like to do?"
                echo "    1) Delete the existing instance and reinstall"
                echo "    2) Enter a different instance name"
                read -rp "  Choice (1/2): " CONFLICT_CHOICE
                case $CONFLICT_CHOICE in
                    1) handle_existing_instance "$OE_USER"; break ;;
                    2) OE_USER=""; continue ;;
                    *) print_warn "Invalid choice. Please enter 1 or 2." ;;
                esac
            else
                # A system user/service with this name exists but it is NOT a valid
                # Odoo instance created by this script — never offer to delete it.
                print_warn "'$OE_USER' is already in use by an existing system user or service that does not appear to be an Odoo instance. For safety, this name cannot be reused or auto-deleted."
                OE_USER=""
                continue
            fi
        else
            break
        fi
    done

    # ── Odoo Version ───────────────────────────────────────────────────────
    print_section "Odoo Version"
    local _py
    _py=$(get_python_version)
    echo "    1) 20.0  — Latest (requires Python 3.12+ / Ubuntu 24.04+)"
    echo "    2) 19.0  — Stable"
    echo "    3) 18.0  — Stable"
    echo "    4) 17.0  — Older stable"
    echo ""
    echo "  Server Python: $_py"
    echo ""
    while true; do
        read -rp "  Select version (1-4): " VER_CHOICE
        case $VER_CHOICE in
            1) OE_VERSION="20.0" ;;
            2) OE_VERSION="19.0" ;;
            3) OE_VERSION="18.0" ;;
            4) OE_VERSION="17.0" ;;
            *) print_warn "Please select 1, 2, 3 or 4."; continue ;;
        esac
        if ! check_odoo_python_compat "$OE_VERSION"; then
            print_warn "Odoo $OE_VERSION requires Python $(odoo_min_python "$OE_VERSION")+, but this server has Python $_py."
            print_warn "Choose an older Odoo version, or upgrade the server to Ubuntu 24.04+."
            OE_VERSION=""
            continue
        fi
        break
    done
    warn_if_python_too_new
    print_info "Selected Odoo version: $OE_VERSION"

    # ── HTTP Port ──────────────────────────────────────────────────────────
    print_section "Port Configuration"
    while true; do
        read -rp "  HTTP port [default: 8069]: " OE_PORT
        OE_PORT="${OE_PORT:-8069}"
        if ! validate_port_range "$OE_PORT"; then
            print_warn "Port must be between 1024 and 65535."
            continue
        fi
        ports_available "$OE_PORT" || continue
        break
    done
    GEVENT_PORT=$((OE_PORT + 3))
    print_info "HTTP port: $OE_PORT  |  Gevent/WebSocket port: $GEVENT_PORT"

    # ── Nginx ──────────────────────────────────────────────────────────────
    print_section "Nginx Reverse Proxy"
    read -rp "  Configure Nginx for this instance? (y/N): " NGINX_CHOICE
    NGINX_CHOICE=$(echo "$NGINX_CHOICE" | tr '[:upper:]' '[:lower:]')

    if [[ "$NGINX_CHOICE" == "y" || "$NGINX_CHOICE" == "yes" ]]; then
        while true; do
            read -rp "  Domain name (leave empty to use server IP $SERVER_IP): " NGINX_DOMAIN
            NGINX_DOMAIN="${NGINX_DOMAIN:-$SERVER_IP}"
            validate_domain "$NGINX_DOMAIN" && break
            print_warn "Invalid domain. Example: erp.example.com"
        done

        if is_ip_address "$NGINX_DOMAIN"; then
            # No domain → nothing to hide behind Cloudflare, and Let's Encrypt
            # cannot issue a certificate for a bare IP.
            CLOUDFLARE_LOCK="false"
            SSL_CHOICE="n"
            print_info "No domain — Cloudflare lock and Let's Encrypt SSL are not applicable."
        else
            if [[ "$CLOUDFLARE_LOCK" == "auto" ]]; then
                echo ""
                echo "  Cloudflare hides this server's real IP. When enabled, ports 80/443"
                echo "  accept traffic ONLY from Cloudflare — the DNS record must be proxied"
                echo "  (orange cloud), otherwise the site will be unreachable."
                read -rp "  Is this domain proxied through Cloudflare? (Y/n): " _CF_ANS
                _CF_ANS=$(echo "${_CF_ANS:-y}" | tr '[:upper:]' '[:lower:]')
                if [[ "$_CF_ANS" =~ ^(y|yes)$ ]]; then CLOUDFLARE_LOCK="true"; else CLOUDFLARE_LOCK="false"; fi
            fi
            read -rp "  Enable Let's Encrypt SSL? (y/N): " SSL_CHOICE
            SSL_CHOICE=$(echo "$SSL_CHOICE" | tr '[:upper:]' '[:lower:]')
        fi

        if [[ "$SSL_CHOICE" == "y" || "$SSL_CHOICE" == "yes" ]]; then
            while true; do
                read -rp "  Email for SSL notifications: " LETSENCRYPT_EMAIL
                if [[ "$LETSENCRYPT_EMAIL" =~ ^[^@]+@[^@]+\.[^@]+$ ]]; then
                    break
                fi
                print_warn "Please enter a valid email address (e.g., user@example.com)."
            done
        fi
    fi

    # ── wkhtmltopdf ────────────────────────────────────────────────────────
    print_section "PDF Rendering (wkhtmltopdf)"
    echo "  wkhtmltopdf is the PDF engine used by Odoo 17–20. Without it,"
    echo "  PDF reports and invoices (including ZATCA invoices) cannot be"
    echo "  generated. The patched-Qt 0.12.6.1 build is installed."
    echo ""
    local _WK_CODENAME _WK_ARCH
    _WK_CODENAME=$(lsb_release -cs 2>/dev/null || echo "unknown")
    _WK_ARCH=$(dpkg --print-architecture 2>/dev/null || echo "amd64")

    if [[ ! "$_WK_CODENAME" =~ ^(jammy|noble)$ ]]; then
        print_warn "Ubuntu '${_WK_CODENAME}' has not been tested with wkhtmltopdf — the Jammy build will be attempted."
    fi
    if [[ ! "$_WK_ARCH" =~ ^(amd64|arm64)$ ]]; then
        print_warn "No wkhtmltopdf build for architecture '${_WK_ARCH}' — it will be skipped."
    fi
    read -rp "  Install wkhtmltopdf? (Y/n): " WKHTML_CHOICE
    WKHTML_CHOICE=$(echo "${WKHTML_CHOICE:-y}" | tr '[:upper:]' '[:lower:]')
    if [[ "$WKHTML_CHOICE" =~ ^(y|yes)$ ]]; then
        INSTALL_WKHTMLTOPDF="True"
        print_info "wkhtmltopdf will be installed."
    else
        INSTALL_WKHTMLTOPDF="False"
        print_warn "Skipping wkhtmltopdf — PDF reports will NOT work until it is installed."
    fi

    # ── queue_job (OCA) ───────────────────────────────────────────────────
    print_section "Background Job Queue (OCA queue_job)"
    echo "  queue_job (OCA) lets Odoo modules run methods asynchronously via"
    echo "  .with_delay() instead of blocking the request. Optional — only"
    echo "  needed if a module you plan to install actually uses it."
    echo ""
    read -rp "  Install and enable OCA queue_job? (y/N): " QJ_CHOICE
    QJ_CHOICE=$(echo "$QJ_CHOICE" | tr '[:upper:]' '[:lower:]')
    if [[ "$QJ_CHOICE" =~ ^(y|yes)$ ]]; then
        INSTALL_QUEUE_JOB="True"
        print_info "queue_job will be installed and enabled as a server-wide module."
    else
        INSTALL_QUEUE_JOB="False"
        print_info "Skipping queue_job."
    fi
}

# ─────────────────────────────────────────────────────────────────────────────
#  Phase 2: Validation Summary
# ─────────────────────────────────────────────────────────────────────────────
validate_configuration() {
    echo ""
    box_top
    box_title "Installation Summary"
    box_mid
    box_row "Instance Name"  "$OE_USER"
    box_row "Odoo Version"   "$OE_VERSION"
    box_row "HTTP Port"      "$OE_PORT"
    box_row "Gevent/WS Port" "$GEVENT_PORT"
    box_row "Python"         "$(get_python_version)"
    local _wrk_disp="0 (threaded mode)"; (( OE_WORKERS > 0 )) && _wrk_disp="$OE_WORKERS (+1 cron, +gevent)"
    box_row "Workers"        "$_wrk_disp"
    box_row "DB Connections" "up to $DB_CONN_TOTAL (PostgreSQL max $PG_MAX_CONN)"
    local _nginx_disp="No"; [[ "$NGINX_CHOICE" =~ ^(y|yes)$ ]] && _nginx_disp="Yes"
    box_row "Nginx"          "$_nginx_disp"
    if [[ "$NGINX_CHOICE" =~ ^(y|yes)$ ]]; then
        box_row "Domain"     "$NGINX_DOMAIN"
        local _cf_disp="No (80/443 open to all)"; [[ "$CLOUDFLARE_LOCK" == "true" ]] && _cf_disp="Yes (80/443 Cloudflare IPs only)"
        box_row "Cloudflare Lock" "$_cf_disp"
        if [[ "$SSL_CHOICE" =~ ^(y|yes)$ ]]; then
            box_row "SSL"       "Let's Encrypt"
            box_row "SSL Email" "$LETSENCRYPT_EMAIL"
        else
            box_row "SSL"       "None"
        fi
    fi
    if [[ "$INSTALL_WKHTMLTOPDF" == "True" ]]; then box_row "wkhtmltopdf" "Yes"
    else box_row "wkhtmltopdf" "No - PDF reports will NOT work" "$YELLOW"; fi
    local _qj_disp="No"; [[ "$INSTALL_QUEUE_JOB" == "True" ]] && _qj_disp="Yes"
    box_row "queue_job"      "$_qj_disp"
    box_bottom
    echo ""

    if [[ "$CONFIG_MODE" == "non-interactive" ]]; then
        print_info "Non-interactive mode — proceeding automatically."
        return 0
    fi

    read -rp "Proceed with installation? (y/N): " CONFIRM
    CONFIRM=$(echo "$CONFIRM" | tr '[:upper:]' '[:lower:]')
    if [[ "$CONFIRM" != "y" && "$CONFIRM" != "yes" ]]; then
        print_info "Installation cancelled."
        exit 0
    fi
}

# ─────────────────────────────────────────────────────────────────────────────
#  Execute Step Helper
# ─────────────────────────────────────────────────────────────────────────────
execute_step() {
    local name="$1"
    local func="$2"
    CURRENT_STEP="$name"
    print_step "$name"
    if $DRY_RUN; then
        print_info "[DRY RUN] Would execute: $func"
        return 0
    fi
    $func
}

# ─────────────────────────────────────────────────────────────────────────────
#  Installation Steps
# ─────────────────────────────────────────────────────────────────────────────
step_check_tools() {
    for cmd in wget git gpg curl lsb_release; do
        command -v "$cmd" &>/dev/null || print_error "'$cmd' is required but not installed."
    done
    print_info "All required tools are present."
}

step_check_ubuntu() {
    UBUNTU_VERSION=$(lsb_release -r -s 2>/dev/null || echo "unknown")
    [[ "$UBUNTU_VERSION" == "unknown" ]] && print_error "Cannot detect Ubuntu version."
    local major minor
    IFS='.' read -r major minor _ <<< "$UBUNTU_VERSION"
    if (( major > 22 || (major == 22 && minor >= 4) )); then
        print_info "Ubuntu $UBUNTU_VERSION is supported."
    else
        print_error "Ubuntu 22.04+ is required. Detected: $UBUNTU_VERSION"
    fi
}

step_update_system() {
    sudo apt-get update -y \
        || print_error "Could not read the package lists (apt-get update). Check the server's internet and DNS, then run the installer again."
    if ! sudo apt-get full-upgrade -y; then
        # Ubuntu's mirrors sometimes list a new update before its files arrive
        # (404 Not Found), often only on their IPv6 addresses. Retry once over IPv4.
        print_warn "Some updates could not be downloaded. Trying again over IPv4 in 60 seconds..."
        sleep 60
        sudo apt-get -o Acquire::ForceIPv4=true update -y || true
        sudo apt-get -o Acquire::ForceIPv4=true full-upgrade -y \
            || print_error "System update failed. If the errors above say '404 Not Found', Ubuntu's mirror is still being updated: wait 15–30 minutes and run the installer again. Nothing of Odoo has been installed yet."
    fi
    sudo apt-get autoremove -y
    sudo apt-get autoclean -y
    print_info "System packages updated."
}

step_install_packages() {
    # Required — the install fails if any of these is missing.
    #   libmagic1 : needed by python-magic (Odoo 19+)
    sudo apt-get install -y \
        curl wget gnupg ca-certificates git build-essential \
        libxml2-dev libxslt1-dev libzip-dev libldap2-dev libsasl2-dev \
        libjpeg-dev libpng-dev libpq-dev libffi-dev libssl-dev libmagic1 \
        adduser vim \
        python3 python3-dev python3-venv python3-wheel \
        lsb-release \
        || print_error "Failed to install required system packages."

    # Fonts from Odoo's debian/control (PDF rendering). Package names change
    # between Ubuntu releases (gsfonts is transitional/removed on newer ones),
    # so each is installed only if the archive still provides it.
    #   fonts-noto-core : Noto Naskh/Kufi Arabic — Arabic text in PDF reports
    local OPTIONAL_PKGS=(fonts-dejavu-core fonts-noto-core fonts-inconsolata
                         fonts-font-awesome fonts-roboto-unhinted gsfonts)
    local AVAILABLE=() p
    for p in "${OPTIONAL_PKGS[@]}"; do
        if apt-cache show "$p" &>/dev/null; then
            AVAILABLE+=("$p")
        else
            print_warn "Package '$p' not available on this Ubuntu release — skipped."
        fi
    done
    if [[ ${#AVAILABLE[@]} -gt 0 ]]; then
        sudo apt-get install -y "${AVAILABLE[@]}" \
            || print_warn "Some font packages failed to install — PDF fonts may differ."
    fi
    print_info "System packages installed."
}

NODE_MAJOR=22   # Node.js 22 LTS (Node 20 reached end-of-life in April 2026)
# Fingerprint of NodeSource's repository signing key (the key in use since 2023).
# A different key is refused: if NodeSource ever replaces it, this line is updated
# in a new release after checking the new key.
NODESOURCE_KEY_FPR="6F71F525282841EEDAF851B42F59B5F99B1BE0B4"

step_install_nodejs() {
    local have
    have=$(node --version 2>/dev/null || true)
    if [[ "$have" == "v${NODE_MAJOR}."* ]] && command -v rtlcss &>/dev/null; then
        print_info "Node.js $have and rtlcss already installed."
        return
    fi

    # NodeSource's APT repository, added the way PostgreSQL's is: its signing key
    # in its own keyring, used for this repository only. No setup script from the
    # internet runs as root (the old 'curl … | sudo -E bash -'). Files left by that
    # script (nodesource.list, possibly another Node major) are replaced.
    local key fpr
    work_tmp
    key="$WORK_TMP/nodesource-repo.gpg.key"
    curl -fsSL --proto '=https' "https://deb.nodesource.com/gpgkey/nodesource-repo.gpg.key" -o "$key" \
        || print_error "Could not download the NodeSource signing key. Check the server's internet and DNS, then run the installer again."
    fpr=$(gpg --show-keys --with-colons "$key" 2>/dev/null | awk -F: '$1 == "fpr" && !f { print $10; f = 1 }' || true)
    [[ "$fpr" == "$NODESOURCE_KEY_FPR" ]] \
        || print_error "NodeSource's signing key is not the expected one (fingerprint ${fpr:-unreadable}) — nothing was added. Check for a newer release of this installer."
    print_security "NodeSource signing key verified (fingerprint ${NODESOURCE_KEY_FPR:0:8}…${NODESOURCE_KEY_FPR: -8})."
    sudo install -d -m 755 /etc/apt/keyrings
    gpg --dearmor < "$key" | sudo tee /etc/apt/keyrings/nodesource.gpg > /dev/null \
        || print_error "Failed to store the NodeSource signing key."
    sudo chmod 644 /etc/apt/keyrings/nodesource.gpg
    sudo rm -f /etc/apt/sources.list.d/nodesource.list
    sudo tee /etc/apt/sources.list.d/nodesource.sources > /dev/null <<EOF
Types: deb
URIs: https://deb.nodesource.com/node_${NODE_MAJOR}.x
Suites: nodistro
Components: main
Signed-By: /etc/apt/keyrings/nodesource.gpg
EOF
    print_security "NodeSource repository added with its own signing key (no remote script runs as root)."
    sudo apt-get update -y || print_error "Could not read the NodeSource repository (apt-get update)."
    sudo apt-get install -y nodejs || print_error "Failed to install Node.js ${NODE_MAJOR}."
    sudo npm install -g rtlcss || print_error "Failed to install rtlcss."
    print_info "Node.js $(node --version 2>/dev/null) and rtlcss installed."
}

step_install_wkhtmltopdf() {
    if [[ "$INSTALL_WKHTMLTOPDF" != "True" ]]; then
        print_warn "wkhtmltopdf skipped — PDF reports will NOT work until it is installed."
        return
    fi

    # Already installed (shared by all instances on this server)?
    if command -v wkhtmltopdf &>/dev/null && wkhtmltopdf --version 2>/dev/null | grep -c "with patched qt" >/dev/null; then
        print_info "wkhtmltopdf already installed: $(wkhtmltopdf --version 2>/dev/null | head -n1)"
        return
    fi

    local CODENAME ARCH WKHTML_URL WKHTML_DEB WKHTML_SHA256 got
    CODENAME=$(lsb_release -cs 2>/dev/null || echo "unknown")
    ARCH=$(dpkg --print-architecture 2>/dev/null || echo "amd64")
    work_tmp
    WKHTML_DEB="$WORK_TMP/wkhtmltox.deb"
    local BASE_URL="https://github.com/wkhtmltopdf/packaging/releases/download/0.12.6.1-3"

    # The last official build targets Jammy; the same package installs on
    # Noble (24.04) too — apt resolves its dependencies (xfonts-*, libssl3…).
    # The release is final (2023), so its checksums are pinned: a package that
    # was replaced or corrupted on the way is never installed as root.
    case "$ARCH" in
        amd64) WKHTML_SHA256="4f723b2691ad8638a9df960e0421d346d7315083e3583a334f33362280ddba15" ;;
        arm64) WKHTML_SHA256="2095f20256661ebf0983b9311168596c9d012666e21a94bc24f304db6ac69ec5" ;;
    esac
    case "$ARCH" in
        amd64|arm64) WKHTML_URL="${BASE_URL}/wkhtmltox_0.12.6.1-3.jammy_${ARCH}.deb" ;;
        *)
            print_warn "wkhtmltopdf: no build for architecture '${ARCH}'. Skipping — PDF reports will NOT work."
            return
            ;;
    esac
    [[ "$CODENAME" =~ ^(jammy|noble)$ ]] || \
        print_warn "Ubuntu '${CODENAME}' not tested with wkhtmltopdf — trying the Jammy build."

    print_step "Downloading wkhtmltopdf (jammy build) for Ubuntu ${CODENAME} / ${ARCH}..."
    if ! wget -q "$WKHTML_URL" -O "$WKHTML_DEB"; then
        print_warn "Failed to download wkhtmltopdf. PDF reports will NOT work until it is installed."
        rm -f "$WKHTML_DEB"
        return
    fi

    got=$(sha256sum "$WKHTML_DEB" | awk '{print $1}')
    if [[ "$got" != "$WKHTML_SHA256" ]]; then
        print_warn "wkhtmltopdf package checksum mismatch — NOT installed (expected ${WKHTML_SHA256:0:16}…, got ${got:0:16}…)."
        print_warn "PDF reports will NOT work until wkhtmltopdf is installed."
        rm -f "$WKHTML_DEB"
        return
    fi
    print_security "wkhtmltopdf package checksum verified (sha256)."

    # apt-get installs a local .deb and pulls its dependencies (replaces gdebi)
    if ! sudo apt-get install -y "$WKHTML_DEB"; then
        print_warn "Failed to install wkhtmltopdf (dependency error). PDF reports will NOT work until it is installed."
        rm -f "$WKHTML_DEB"
        return
    fi

    rm -f "$WKHTML_DEB"

    if command -v wkhtmltopdf &>/dev/null; then
        print_info "wkhtmltopdf installed: $(wkhtmltopdf --version 2>/dev/null | head -n1)"
    else
        print_warn "wkhtmltopdf package applied but binary not found in PATH. Check manually."
    fi
}

step_setup_postgresql() {
    if dpkg -l postgresql-16 2>/dev/null | grep -c "^ii" >/dev/null; then
        print_info "PostgreSQL 16 is already installed."
        sudo systemctl is-active --quiet postgresql || {
            sudo systemctl start postgresql
            sudo systemctl enable postgresql
        }
    else
        curl -fsSL https://www.postgresql.org/media/keys/ACCC4CF8.asc \
            | gpg --dearmor \
            | sudo tee /usr/share/keyrings/postgresql.gpg > /dev/null \
            || print_error "Failed to import PostgreSQL GPG key. Check network and try again."
        echo "deb [signed-by=/usr/share/keyrings/postgresql.gpg] \
http://apt.postgresql.org/pub/repos/apt $(lsb_release -cs)-pgdg main" \
            | sudo tee /etc/apt/sources.list.d/pgdg.list > /dev/null
        sudo apt-get update -y
        sudo apt-get install -y postgresql-16 || print_error "Failed to install PostgreSQL 16."
        print_info "PostgreSQL 16 installed."
    fi
}

step_create_pg_user() {
    if ! sudo -u postgres psql -d postgres -tAc \
        "SELECT 1 FROM pg_roles WHERE rolname='$OE_USER'" 2>/dev/null | grep -c 1 >/dev/null
    then
        sudo -u postgres createuser --createdb "$OE_USER"
        print_info "PostgreSQL user '$OE_USER' created."
    else
        print_warn "PostgreSQL user '$OE_USER' already exists."
    fi
}

step_create_system_user() {
    if id "$OE_USER" &>/dev/null; then
        print_warn "System user '$OE_USER' already exists."
    else
        sudo adduser --system --quiet --shell=/bin/bash \
            --home="/$OE_USER" --gecos 'ODOO' --group "$OE_USER"
        print_info "System user '$OE_USER' created."
    fi
}

step_setup_log_dir() {
    sudo mkdir -p "/var/log/$OE_USER"
    sudo chown "$OE_USER:$OE_USER" "/var/log/$OE_USER"
    print_info "Log directory: /var/log/$OE_USER"

    # Configure automatic log rotation
    sudo tee "/etc/logrotate.d/${OE_USER}-odoo" > /dev/null <<EOF
/var/log/${OE_USER}/${OE_USER}-server.log {
    daily
    missingok
    rotate 14
    compress
    delaycompress
    notifempty
    copytruncate
}
EOF
    print_info "Log rotation configured: /etc/logrotate.d/${OE_USER}-odoo"
}

step_clone_odoo() {
    local OE_HOME_EXT="/$OE_USER/${OE_USER}-server"
    if [ -d "$OE_HOME_EXT" ]; then
        print_warn "Odoo source directory exists. Skipping clone."
    else
        local rc=0
        sudo -u "$OE_USER" git clone --depth 1 --branch "$OE_VERSION" \
            https://github.com/odoo/odoo "$OE_HOME_EXT" || rc=$?
        if (( rc != 0 )); then
            sudo rm -rf "${OE_HOME_EXT:?}"   # a partial clone would be skipped on the next run
            if (( rc == 130 || rc == 143 )) || $INTERRUPTED; then on_interrupt; fi
            print_error "Failed to clone Odoo $OE_VERSION from GitHub (exit $rc) — check the network; the output above shows the reason."
        fi
        print_info "Odoo $OE_VERSION cloned."
    fi
}

step_create_addons_dir() {
    sudo -u "$OE_USER" mkdir -p "/$OE_USER/custom/addons"
    print_info "Custom addons directory: /$OE_USER/custom/addons"
}

# Reinstall with kept databases: put back the filestore that
# delete_odoo.sh --keep-db moved aside (ownership fixed by step_set_permissions).
step_restore_kept_filestore() {
    local kept="$KEPT_FILESTORE_DIR/$OE_USER"
    if [ ! -d "$kept" ]; then
        print_info "No kept filestore for '$OE_USER' — nothing to restore."
        return
    fi
    local fs_parent="/$OE_USER/.local/share/Odoo"
    sudo mkdir -p "$fs_parent"
    if [ -e "$fs_parent/filestore" ]; then
        print_warn "Filestore already exists at $fs_parent/filestore — kept copy left in $kept."
        return
    fi
    sudo mv "$kept" "$fs_parent/filestore"
    print_info "Restored kept filestore → $fs_parent/filestore"
}

step_install_queue_job() {
    if [[ "$INSTALL_QUEUE_JOB" != "True" ]]; then
        print_info "queue_job skipped."
        return
    fi

    local ADDONS_DIR="/$OE_USER/custom/addons"
    local QJ_DIR="$ADDONS_DIR/queue_job"
    local TMP_CLONE

    if [ -d "$QJ_DIR" ]; then
        print_warn "queue_job already present at $QJ_DIR — skipping clone."
        return
    fi

    print_step "Cloning OCA queue_job (branch $OE_VERSION)..."
    work_tmp
    TMP_CLONE=$(mktemp -d "$WORK_TMP/oca_queue.XXXXXX")
    chown "$OE_USER:$OE_USER" "$TMP_CLONE"
    if sudo -u "$OE_USER" git clone --depth 1 --branch "$OE_VERSION" \
            https://github.com/OCA/queue "$TMP_CLONE" 2>/dev/null; then
        sudo -u "$OE_USER" cp -r "$TMP_CLONE/queue_job" "$QJ_DIR"
        rm -rf "$TMP_CLONE"
        print_info "queue_job installed to $QJ_DIR"
    else
        print_warn "Could not clone OCA queue_job for branch '$OE_VERSION' (the branch may not exist yet for this Odoo version). Skipping — install it manually later if needed."
        rm -rf "$TMP_CLONE"
        # Prevent step_create_config from enabling server_wide_modules for a
        # module that was never actually installed - that would crash Odoo on boot.
        INSTALL_QUEUE_JOB="False"
    fi
}

step_set_permissions() {
    sudo chown -R "$OE_USER:$OE_USER" "/$OE_USER"
    print_info "Permissions set for /$OE_USER"
}

step_create_venv() {
    local VENV_PATH="/$OE_USER/venv"
    sudo -u "$OE_USER" python3 -m venv "$VENV_PATH"

    print_info "Upgrading pip, setuptools, and wheel..."
    sudo -u "$OE_USER" "$VENV_PATH/bin/pip" install --upgrade pip setuptools wheel

    print_info "Python virtual environment ready: $VENV_PATH"
}

step_install_python_deps() {
    local VENV_PATH="/$OE_USER/venv"
    local REQ_FILE
    local SRC_REQ="/$OE_USER/${OE_USER}-server/requirements.txt"
    work_tmp
    REQ_FILE="$WORK_TMP/odoo_requirements.txt"

    # Use the requirements.txt of the exact source tree we just cloned (no
    # second download, always matches the installed Odoo version).
    [ -f "$SRC_REQ" ] || print_error "requirements.txt not found in Odoo source: $SRC_REQ"
    cp "$SRC_REQ" "$REQ_FILE"

    # ── Python 3.10 (Ubuntu 22.04) fixes ──────────────────────────────────
    # Odoo pins these old versions for the Debian/Ubuntu *system* packages.
    # From pip they have no Python 3.10 wheels and fail to compile with the
    # current pip/setuptools/Cython. Each sed targets only the exact pinned
    # line, and the environment markers are kept, so on Python 3.12+ these
    # lines are never selected and the official pins stay untouched.
    #   gevent  21.8.0      → 23.9.1  (needs greenlet >= 2.0)
    #   greenlet 1.1.2      → 2.0.2
    #   cbor2   5.4.2[.post1] → 5.4.6 (old setup.py imports pkg_resources)
    sed -i -E \
        -e 's/^gevent==21\.8\.0([ ;])/gevent==23.9.1\1/' \
        -e 's/^greenlet==1\.1\.2([ ;])/greenlet==2.0.2\1/' \
        -e 's/^cbor2==5\.4\.2(\.post1)?([ ;])/cbor2==5.4.6\2/' \
        "$REQ_FILE"
    if [[ "$("$VENV_PATH/bin/python" -c 'import sys; print("%d.%d" % sys.version_info[:2])')" == "3.10" ]]; then
        print_warn "Python 3.10: using gevent 23.9.1 / greenlet 2.0.2 / cbor2 5.4.6 (official pins do not build via pip)."
    fi

    sudo -u "$OE_USER" "$VENV_PATH/bin/pip" install -r "$REQ_FILE" \
        || print_error "Failed to install Python dependencies. Check the output above."

    # Extras (bank QIF import, POS receipt printers) — installed AFTER Odoo's
    # pinned requirements, so pip keeps Odoo's Pillow/qrcode versions instead
    # of installing the latest ones first and downgrading them again.
    print_info "Installing extra packages (qifparse, python-escpos)..."
    sudo -u "$OE_USER" "$VENV_PATH/bin/pip" install qifparse python-escpos \
        || print_warn "Could not install extra packages (qifparse, python-escpos)."

    # queue_job declares these as external Python dependencies
    if [[ "$INSTALL_QUEUE_JOB" == "True" ]]; then
        sudo -u "$OE_USER" "$VENV_PATH/bin/pip" install requests openupgradelib \
            || print_warn "Could not install queue_job Python deps (requests, openupgradelib)."
    fi

    rm -f "$REQ_FILE"
    print_info "Python dependencies installed."
}

step_create_config() {
    local OE_HOME_EXT="/$OE_USER/${OE_USER}-server"
    local VENV_PATH="/$OE_USER/venv"
    local CONFIG_FILE="/etc/${OE_USER}-server.conf"

    local _raw_pass
    _raw_pass=$(openssl rand -base64 32 | tr -dc 'a-zA-Z0-9')
    OE_SUPERADMIN="${_raw_pass:0:20}"
    [ ${#OE_SUPERADMIN} -lt 16 ] && print_error "Failed to generate a secure admin password. Check openssl."
    [ ! -f "$SECRETS_FILE" ] && install -m 600 /dev/null "$SECRETS_FILE"
    echo "$(date '+%Y-%m-%d %H:%M:%S')  instance='$OE_USER'  master_password='$OE_SUPERADMIN'" \
        >> "$SECRETS_FILE"
    chmod 600 "$SECRETS_FILE"

    # The config keeps the master password hashed (pbkdf2-sha512, the format Odoo
    # writes itself), so reading the config does not reveal it. The plain text is
    # only in the root-only secrets file. Runs as the instance user (root never runs
    # code from the user's venv); the password goes through stdin, never argv.
    local ADMIN_PASSWD_VALUE="$OE_SUPERADMIN" _hash _py
    _py='import sys
from passlib.context import CryptContext
pw = sys.stdin.read()
ctx = CryptContext(schemes=["pbkdf2_sha512"], pbkdf2_sha512__rounds=600000)
h = ctx.hash(pw)
assert pw and ctx.verify(pw, h) and h.startswith("$pbkdf2-sha512$")
print(h)'
    if _hash=$(printf '%s' "$OE_SUPERADMIN" | sudo -u "$OE_USER" "$VENV_PATH/bin/python" -I -c "$_py" 2>/dev/null); then
        ADMIN_PASSWD_VALUE="$_hash"
        print_security "Master password stored hashed in the config (plain text only in $SECRETS_FILE)."
    else
        print_warn "Could not hash the master password (passlib missing?) — stored in plain text."
    fi

    sudo install -m 640 -o "$OE_USER" -g "$OE_USER" /dev/null "$CONFIG_FILE"

    # http_interface: always explicit. Odoo 20 defaults to 127.0.0.1 (19 warns
    # when unset). Behind Nginx bind to loopback so the Odoo ports are never
    # reachable from outside; without Nginx listen on all interfaces.
    local HTTP_INTERFACE="0.0.0.0"
    [[ "$NGINX_CHOICE" =~ ^(y|yes)$ ]] && HTTP_INTERFACE="127.0.0.1"

    # gevent_port replaces longpolling_port (alias removed in Odoo 18 — it is
    # silently ignored there, so every instance would fall back to 8072).
    sudo tee "$CONFIG_FILE" > /dev/null <<EOF
[options]
admin_passwd       = ${ADMIN_PASSWD_VALUE}
http_interface     = ${HTTP_INTERFACE}
http_port          = ${OE_PORT}
gevent_port        = ${GEVENT_PORT}
logfile            = /var/log/${OE_USER}/${OE_USER}-server.log
addons_path        = ${OE_HOME_EXT}/addons,/$OE_USER/custom/addons
workers            = ${OE_WORKERS}
EOF

    if (( OE_WORKERS > 0 )); then
        # Prefork mode.
        #  • Time: Odoo's default CPU/real limits (60 s / 120 s) kill large PDF
        #    reports and imports — raised.
        #  • Memory: Odoo's defaults (soft 2 GB / hard 2.5 GB PER worker) do not
        #    match the ~350 MB/worker sizing of resolve_workers — 6 workers could
        #    reach 15 GB and trigger the kernel OOM killer. Odoo's documented
        #    values: a worker above 600 MB is recycled after its request; one
        #    above 1.6 GB is stopped at once.
        #  • DB pool: sized by size_db_pool so that all processes of all
        #    instances stay within PostgreSQL's max_connections.
        sudo tee -a "$CONFIG_FILE" > /dev/null <<EOF
max_cron_threads   = 1
limit_time_cpu     = 600
limit_time_real    = 1200
limit_memory_soft  = 629145600
limit_memory_hard  = 1677721600
db_maxconn         = ${DB_MAXCONN}
db_maxconn_gevent  = ${DB_MAXCONN_GEVENT}
EOF
        print_info "Prefork mode: workers = ${OE_WORKERS}, max_cron_threads = 1, memory 600 MB soft / 1.6 GB hard."
        print_info "DB pool: db_maxconn = ${DB_MAXCONN}, db_maxconn_gevent = ${DB_MAXCONN_GEVENT} (up to ${DB_CONN_TOTAL} of ${PG_MAX_CONN} connections)."
    else
        echo "db_maxconn         = ${DB_MAXCONN}" | sudo tee -a "$CONFIG_FILE" > /dev/null
        print_info "Threaded mode: db_maxconn = ${DB_MAXCONN} (PostgreSQL max_connections = ${PG_MAX_CONN})."
    fi

    if [[ "$INSTALL_QUEUE_JOB" == "True" ]]; then
        # queue_job's jobrunner thread only starts if it is loaded as a server-wide
        # module (imported at process boot, before any per-database install state
        # is checked) - see step_install_queue_job for where the addon is cloned.
        # Odoo 19+ default is base,rpc,web — dropping 'rpc' would disable the
        # XML-RPC/JSON-RPC external API, so keep the version's defaults.
        local SWM="base,web,queue_job"
        version_ge "$OE_VERSION" "19.0" && SWM="base,rpc,web,queue_job"
        echo "server_wide_modules = ${SWM}" | sudo tee -a "$CONFIG_FILE" > /dev/null
        print_info "server_wide_modules = ${SWM} added to config."
    fi

    print_info "Config file: $CONFIG_FILE"
}

step_create_service() {
    local OE_HOME_EXT="/$OE_USER/${OE_USER}-server"
    local VENV_PATH="/$OE_USER/venv"
    local CONFIG_FILE="/etc/${OE_USER}-server.conf"
    local SERVICE_FILE="/etc/systemd/system/${OE_USER}-server.service"

    sudo tee "$SERVICE_FILE" > /dev/null <<EOF
[Unit]
Description=Odoo Instance: $OE_USER
Documentation=https://www.odoo.com
After=network.target postgresql.service
Requires=postgresql.service

[Service]
Type=simple
User=$OE_USER
ExecStart=$VENV_PATH/bin/python $OE_HOME_EXT/odoo-bin --config=$CONFIG_FILE
WorkingDirectory=$OE_HOME_EXT
StandardOutput=journal
StandardError=journal
Restart=always
RestartSec=5
LimitNOFILE=65536
PrivateTmp=yes
NoNewPrivileges=yes

[Install]
WantedBy=multi-user.target
EOF

    sudo systemctl daemon-reload
    sudo systemctl enable "${OE_USER}-server"
    print_info "Systemd service: ${OE_USER}-server"
}

step_start_service() {
    sudo systemctl start "${OE_USER}-server"
    print_step "Waiting for Odoo service to become active (up to 60s)..."
    wait_for_service_active "${OE_USER}-server" \
        || print_error "Odoo service did not start within 60 seconds. Run: journalctl -u ${OE_USER}-server -n 50"
    # "active" only means the process started. On the first start Odoo also
    # compiles its whole source tree, so wait until it really accepts
    # connections before reporting success.
    wait_for_http_port "$OE_PORT"
}

# Poll until something listens on the TCP port (up to 120s). A timeout is a
# warning, not an error: a slow first start is not a failed installation.
wait_for_http_port() {
    local port="$1" i
    print_step "Waiting for Odoo to accept connections on port $port (up to 120s)..."
    for i in $(seq 1 60); do
        if ss -ltnH "sport = :$port" 2>/dev/null | grep -c . >/dev/null; then
            print_info "Odoo is listening on port $port (after $(( (i - 1) * 2 ))s)."
            return 0
        fi
        sleep 2
    done
    print_warn "Odoo is running but not listening on port $port yet. Check: sudo tail -n 50 /var/log/${OE_USER}/${OE_USER}-server.log"
    return 0
}

# Populate CF_IPV4_LIST / CF_IPV6_LIST (live list, built-in fallback for IPv4).
# cf_list_valid "<list>" <min>: every entry is a CIDR and there are at least <min>
# of them. The list comes from the network and ends up in UFW rules, the Nginx
# real-IP config and a Python check: never use it unchecked (same test as
# odoo-manage cf-refresh).
cf_list_valid() {
    local c n=0
    for c in $1; do
        [[ "$c" =~ ^[0-9a-fA-F:.]+/[0-9]+$ ]] || return 1
        n=$((n + 1))
    done
    (( n >= $2 ))
}

_fetch_cloudflare_ips() {
    local fallback_v4="173.245.48.0/20
103.21.244.0/22
103.22.200.0/22
103.31.4.0/22
141.101.64.0/18
108.162.192.0/18
190.93.240.0/20
188.114.96.0/20
197.234.240.0/22
198.41.128.0/17
162.158.0.0/15
104.16.0.0/13
104.24.0.0/14
172.64.0.0/13
131.0.72.0/22"
    print_step "Fetching current Cloudflare IP ranges..."
    CF_IPV4_LIST=$(curl -fsSL --max-time 10 https://www.cloudflare.com/ips-v4 2>/dev/null) || CF_IPV4_LIST=""
    if ! cf_list_valid "$CF_IPV4_LIST" 10; then
        print_warn "Could not fetch a valid Cloudflare IPv4 list — using the built-in fallback list."
        CF_IPV4_LIST="$fallback_v4"
    fi
    CF_IPV6_LIST=$(curl -fsSL --max-time 10 https://www.cloudflare.com/ips-v6 2>/dev/null) || CF_IPV6_LIST=""
    if ! cf_list_valid "$CF_IPV6_LIST" 3; then
        print_warn "Could not fetch a valid Cloudflare IPv6 list — skipping IPv6 rules."
        CF_IPV6_LIST=""
    fi
}

# Restrict 80/443 to Cloudflare IPs. Called at the END of step_configure_nginx,
# after Let's Encrypt, so issuing the certificate never depends on the
# firewall: it works with the orange cloud ON (validation through Cloudflare)
# or temporarily OFF during setup (direct validation). Renewals later run with
# the proxy ON, i.e. from Cloudflare IPs, which this lock allows.
# Real visitor IP behind Cloudflare. Without this, Nginx and Odoo see a
# Cloudflare edge IP as the client: logs are useless and Odoo's per-IP login
# cooldown can lock out real users who share that edge. Trusted only from
# Cloudflare's ranges, so the header cannot be spoofed by anyone else.
# Server-wide (http context); odoo-manage cf-refresh rewrites it.
CF_REALIP_CONF="/etc/nginx/conf.d/cloudflare_realip.conf"
write_cf_realip_conf() {
    local tmp cidr
    tmp=$(mktemp)
    {
        echo "# Managed by InstallOdooScript (install_odoo.sh / odoo-manage cf-refresh)."
        echo "# Real visitor IP from Cloudflare — trusted only from Cloudflare's ranges."
        echo "real_ip_header CF-Connecting-IP;"
        for cidr in $CF_IPV4_LIST $CF_IPV6_LIST; do
            [[ "$cidr" =~ ^[0-9a-fA-F:.]+/[0-9]+$ ]] && echo "set_real_ip_from $cidr;"
        done
    } > "$tmp"
    sudo install -m 644 "$tmp" "$CF_REALIP_CONF"
    rm -f "$tmp"
    if sudo nginx -t >/dev/null 2>&1; then
        sudo systemctl reload nginx
        print_security "Nginx: real visitor IP restored from Cloudflare (CF-Connecting-IP)."
    else
        sudo rm -f "$CF_REALIP_CONF"
        print_warn "Nginx real-IP config failed the syntax test — not applied (visitor IPs will show as Cloudflare)."
    fi
}

apply_cloudflare_lock() {
    sudo ufw delete allow 'Nginx Full'  >/dev/null 2>&1 || true
    sudo ufw delete allow 'Nginx HTTP'  >/dev/null 2>&1 || true
    sudo ufw delete allow 'Nginx HTTPS' >/dev/null 2>&1 || true
    sudo ufw delete allow 80/tcp        >/dev/null 2>&1 || true
    sudo ufw delete allow 443/tcp       >/dev/null 2>&1 || true
    while IFS= read -r cfip; do
        [[ -z "$cfip" ]] && continue
        sudo ufw allow from "$cfip" to any port 80  proto tcp >/dev/null 2>&1 || true
        sudo ufw allow from "$cfip" to any port 443 proto tcp >/dev/null 2>&1 || true
    done <<< "$CF_IPV4_LIST"
    while IFS= read -r cfip; do
        [[ -z "$cfip" ]] && continue
        sudo ufw allow from "$cfip" to any port 80  proto tcp >/dev/null 2>&1 || true
        sudo ufw allow from "$cfip" to any port 443 proto tcp >/dev/null 2>&1 || true
    done <<< "$CF_IPV6_LIST"
    print_security "UFW: HTTP/HTTPS allowed from Cloudflare IPs only (IPv4 + IPv6)."
    write_cf_realip_conf
    if [[ "${CF_PROXY_OFF_AT_INSTALL:-false}" == "true" ]]; then
        print_warn "ACTION REQUIRED: enable the Cloudflare proxy (orange cloud) for"
        print_warn "'$NGINX_DOMAIN' now — until then the site is unreachable (firewall"
        print_warn "accepts 80/443 from Cloudflare only)."
    fi
}

# Without Nginx, Odoo is reached directly on its HTTP port. When UFW is already
# active (e.g. another instance behind Nginx turned it on), that port was closed
# and the new instance was unreachable. UFW is never turned on here.
step_open_direct_port() {
    if ! command -v ufw &>/dev/null || ! sudo ufw status 2>/dev/null | grep -c "Status: active" >/dev/null; then
        print_info "UFW is not active — port ${OE_PORT} is reachable without a firewall rule."
        return
    fi
    sudo ufw allow "${OE_PORT}/tcp" comment "odoo ${OE_USER}" >/dev/null \
        || print_error "Could not open port ${OE_PORT} in UFW."
    print_security "UFW: port ${OE_PORT}/tcp opened for ${OE_USER} (no Nginx: Odoo is reached directly)."
}

step_configure_nginx() {
    if ! check_nginx_installed; then
        print_step "Installing Nginx..."
        sudo apt-get install -y nginx || print_error "Failed to install Nginx."
        print_info "Nginx installed."
    else
        print_info "Nginx is already installed."
    fi

    # ── UFW: Enable (if inactive) + Allow HTTP/HTTPS from Cloudflare only ─
    print_step "Configuring UFW firewall..."
    # Always (re)allow the real SSH port(s) BEFORE touching the firewall, so a
    # server with SSH on a non-standard port is never locked out.
    local _ssh_ports
    _ssh_ports=$(detect_ssh_ports)
    for _p in $_ssh_ports; do
        sudo ufw allow "${_p}/tcp" >/dev/null 2>&1 || true
    done
    print_security "UFW: SSH allowed on port(s): ${_ssh_ports//$'\n'/ }"
    if ! sudo ufw status | grep -c "Status: active" >/dev/null; then
        print_warn "UFW is inactive — enabling it now (SSH already allowed)."
        sudo ufw --force enable
        print_security "UFW enabled."
    fi

    if [[ "$CLOUDFLARE_LOCK" != "true" ]]; then
        # No domain / not proxied → plain public 80/443.
        # Firewall rules are server-wide: if another instance already locked
        # 80/443 to Cloudflare, opening them here also exposes that instance.
        if sudo ufw status 2>/dev/null | grep -cE '^(80|443)(/tcp)?[[:space:]]+ALLOW[[:space:]]+[0-9a-f.:]+/[0-9]+' >/dev/null; then
            print_warn "This server already restricts 80/443 to Cloudflare IPs (another instance)."
            print_warn "Opening 80/443 to everyone will also expose the origin IP of those instances."
            _cf_confirm_continue
        fi
        sudo ufw allow 80/tcp  2>/dev/null || true
        sudo ufw allow 443/tcp 2>/dev/null || true
        print_security "UFW: HTTP/HTTPS (80/443) open to all (Cloudflare lock not used)."
    else
        # The Cloudflare-only lock itself is applied by apply_cloudflare_lock at
        # the END of this step — AFTER Let's Encrypt — so the certificate can be
        # issued whether the orange cloud is on or temporarily off during setup.
        _fetch_cloudflare_ips
        print_step "Verifying domain is proxied through Cloudflare..."
        warn_if_domain_not_behind_cloudflare "$NGINX_DOMAIN"
    fi  # CLOUDFLARE_LOCK

    # Ensure www-data exists
    id www-data &>/dev/null || print_error "Nginx user 'www-data' not found."

    # Global: client_max_body_size
    if ! grep -q "client_max_body_size 1G;" /etc/nginx/nginx.conf; then
        sudo sed -i '/http {/a \    client_max_body_size 1G;' /etc/nginx/nginx.conf
        print_info "Set global client_max_body_size = 1G"
    fi

    # Global: server_tokens off — hide the Nginx version (error pages + Server header).
    # Ubuntu's nginx.conf ships the line COMMENTED OUT ("# server_tokens off;"):
    # a plain grep matched the comment and the directive was never enabled.
    if ! grep -qE '^[[:space:]]*server_tokens[[:space:]]+off;' /etc/nginx/nginx.conf; then
        if grep -qE '^[[:space:]]*#[[:space:]]*server_tokens[[:space:]]+off;' /etc/nginx/nginx.conf; then
            sudo sed -i -E 's/^([[:space:]]*)#[[:space:]]*(server_tokens[[:space:]]+off;)/\1\2/' /etc/nginx/nginx.conf
        else
            sudo sed -i '/http {/a \    server_tokens off;' /etc/nginx/nginx.conf
        fi
        print_security "server_tokens off — Nginx version hidden."
    fi

    # Remove the "Server: nginx" header entirely (headers-more module, from
    # Ubuntu's archive). Optional: skipped silently if unavailable.
    if [ ! -f /etc/nginx/conf.d/hide_server_header.conf ] && \
       sudo apt-get install -y libnginx-mod-http-headers-more-filter >/dev/null 2>&1; then
        echo "more_clear_headers Server;" | sudo tee /etc/nginx/conf.d/hide_server_header.conf > /dev/null
        if sudo nginx -t >/dev/null 2>&1; then
            print_security "Server header removed (headers-more)."
        else
            sudo rm -f /etc/nginx/conf.d/hide_server_header.conf
            print_warn "headers-more module not usable — Server header shows 'nginx' (no version)."
        fi
    fi

    # ── Default server block: reject direct IP access ────────────────────
    if [ ! -f /etc/nginx/ssl/dummy.crt ]; then
        print_step "Creating dummy SSL certificate for default block..."
        sudo mkdir -p /etc/nginx/ssl
        sudo openssl req -x509 -nodes -days 3650 -newkey rsa:2048 \
            -keyout /etc/nginx/ssl/dummy.key \
            -out    /etc/nginx/ssl/dummy.crt \
            -subj "/CN=localhost" 2>/dev/null
        print_security "Dummy certificate created."
    fi
    # Remove Nginx default site (conflicts with our default block)
    sudo rm -f /etc/nginx/sites-enabled/default
    sudo rm -f /etc/nginx/sites-available/default

    if [ ! -f /etc/nginx/sites-available/000-default-block ]; then
        sudo tee /etc/nginx/sites-available/000-default-block > /dev/null <<'DEFAULTEOF'
# Block all direct IP access — return 444 (no response)
server {
    listen 80  default_server;
    listen [::]:80  default_server;
    listen 443 ssl  default_server;
    listen [::]:443 ssl default_server;
    ssl_certificate     /etc/nginx/ssl/dummy.crt;
    ssl_certificate_key /etc/nginx/ssl/dummy.key;
    server_name _;
    return 444;
}
DEFAULTEOF
        sudo ln -sf /etc/nginx/sites-available/000-default-block \
                    /etc/nginx/sites-enabled/000-default-block
        print_security "Default block: direct IP access will return 444."
    fi

    # WebSocket global map (in conf.d)
    if ! grep -rq 'map $http_upgrade $connection_upgrade' \
            /etc/nginx/nginx.conf /etc/nginx/conf.d/ 2>/dev/null; then
        sudo tee /etc/nginx/conf.d/ws_upgrade_map.conf > /dev/null <<'WSMAP'
# WebSocket upgrade map — required for Odoo Bus, Live Chat, POS, IoT
map $http_upgrade $connection_upgrade {
    default upgrade;
    ''      close;
}
WSMAP
        print_info "WebSocket upgrade map added."
    fi

    # ACME challenge directory
    sudo mkdir -p /var/www/certbot/.well-known/acme-challenge
    sudo chown -R www-data:www-data /var/www/certbot

    # Nginx cache directories
    sudo mkdir -p "/var/cache/nginx/odoo_static_${OE_USER}"
    sudo chown -R www-data:www-data /var/cache/nginx

    local NGINX_SITE="/etc/nginx/sites-available/${OE_USER}"
    local UPSTREAM_MAIN="odoo_${OE_USER}"
    local UPSTREAM_WS="odoo_${OE_USER}_ws"
    local CACHE_ZONE="static_${OE_USER}"
    # /websocket: in prefork mode (workers > 0) only the gevent process serves
    # it; in threaded mode (workers = 0) the main HTTP port does.
    local WS_TARGET="$UPSTREAM_MAIN"
    (( OE_WORKERS > 0 )) && WS_TARGET="$UPSTREAM_WS"
    # Login rate limit (same blocks as "odoo-manage login-limit"; Nginx variable
    # names cannot contain "-").
    local LL_N="${OE_USER//-/_}"
    local LL_LOCATION='^((/[a-z][a-z](_[A-Za-z0-9@]+)?)?/web/(login(/totp)?|signup|reset_password|session/authenticate)|/xmlrpc(/2)?/common)/?$'

    sudo tee "$NGINX_SITE" > /dev/null <<NGINXEOF
# ──────────────────────────────────────────────────────────────────────────
# Nginx Configuration for Odoo Instance: ${OE_USER}
# Domain: ${NGINX_DOMAIN}
# ──────────────────────────────────────────────────────────────────────────

upstream ${UPSTREAM_MAIN} {
    server 127.0.0.1:${OE_PORT};
    keepalive 32;
}

upstream ${UPSTREAM_WS} {
    server 127.0.0.1:${GEVENT_PORT};
}

proxy_cache_path /var/cache/nginx/odoo_static_${OE_USER}
    levels=1:2
    keys_zone=${CACHE_ZONE}:100m
    inactive=60m
    max_size=2g;

# odoo-manage login-limit BEGIN — slows password guessing (POSTs only, per visitor IP)
map \$request_method \$odoo_login_key_${LL_N} {
    POST    \$binary_remote_addr;
    default "";
}
limit_req_zone \$odoo_login_key_${LL_N} zone=odoo_login_${LL_N}:10m rate=10r/m;
# odoo-manage login-limit END
# ── HTTPS ──────────────────────────────────────────────────────────────────
server {
    listen 443 ssl;
    listen [::]:443 ssl;
    server_name ${NGINX_DOMAIN};
    charset utf-8;

    # ── SSL ─────────────────────────────────────────────────────────────
    # Certbot will replace these two paths automatically when SSL is enabled.
    # Until then, a self-signed dummy certificate is used so nginx -t passes.
    ssl_certificate     /etc/nginx/ssl/dummy.crt;
    ssl_certificate_key /etc/nginx/ssl/dummy.key;

    # ── Security ────────────────────────────────────────────────────────
    add_header X-Frame-Options "SAMEORIGIN" always;
    add_header X-Content-Type-Options "nosniff" always;
    add_header Referrer-Policy "strict-origin-when-cross-origin" always;
    # HSTS is added automatically after a valid SSL certificate is installed.

    # ── Reject requests not matching domain (block direct IP access) ─────
    if (\$host != "${NGINX_DOMAIN}") {
        return 444;
    }

    # ── ACME Challenge (Let's Encrypt) ──────────────────────────────────
    location ^~ /.well-known/acme-challenge/ {
        allow all;
        root /var/www/certbot;
        default_type "text/plain";
        try_files \$uri =404;
    }

    # ── Block Database Manager (security) ───────────────────────────────
    location ~* ^/web/database {
        # Plain-text body: Nginx's default error page names the server software
        default_type text/plain;
        return 403 "403 Forbidden\n";
    }

    # ── Block Sensitive Files ────────────────────────────────────────────
    location ~* \.(env|git|svn|htaccess|htpasswd|ini|log|sh|sql|conf|bak)\$ {
        default_type text/plain;
        return 404 "404 Not Found\n";
    }

    # ── Nginx-generated errors (Odoo down / restarting) without signature ─
    error_page 502 503 504 = @odoo_unavailable;
    location @odoo_unavailable {
        default_type text/plain;
        return 503 "Service temporarily unavailable. Please try again shortly.\n";
    }

    # ── Static Assets (cached) ──────────────────────────────────────────
    location /web/static/ {
        proxy_pass http://${UPSTREAM_MAIN};
        proxy_cache ${CACHE_ZONE};
        proxy_cache_valid 200 7d;
        proxy_cache_use_stale error timeout updating http_500 http_502 http_503 http_504;
        proxy_ignore_headers Cache-Control Expires;
        proxy_hide_header X-Frame-Options;
        proxy_hide_header X-Content-Type-Options;
        # Re-declare security headers — Nginx child blocks do NOT inherit
        # add_header from the parent server block when they define their own.
        add_header X-Frame-Options "SAMEORIGIN" always;
        add_header X-Content-Type-Options "nosniff" always;
        add_header Referrer-Policy "strict-origin-when-cross-origin" always;
        add_header X-Cache-Status \$upstream_cache_status;
        expires 7d;
        add_header Cache-Control "public, max-age=604800" always;
    }

    # ── WebSocket (Bus, Live Chat, Kitchen Screen, IoT) ─────────────────
    location /websocket {
        proxy_pass http://${WS_TARGET};
        proxy_http_version 1.1;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection \$connection_upgrade;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
        proxy_read_timeout 3600;
        proxy_send_timeout 3600;
        proxy_buffering off;
    }

    # ── Main Application ────────────────────────────────────────────────
    # odoo-manage login-limit BEGIN — login, 2FA code, sign-up, password reset, API login
    location ~ ${LL_LOCATION} {
        limit_req zone=odoo_login_${LL_N} burst=10 nodelay;
        limit_req_status 429;
        error_page 429 = @odoo_login_limited;
        proxy_pass http://${UPSTREAM_MAIN};
        proxy_http_version 1.1;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
        proxy_read_timeout 600;
        proxy_set_header X-Forwarded-Host \$host;
        proxy_hide_header X-Powered-By;
        proxy_hide_header Server;
        proxy_hide_header X-Frame-Options;
        proxy_hide_header X-Content-Type-Options;
    }
    location @odoo_login_limited {
        default_type text/plain;
        return 429 "Too many login attempts from your address. Wait a minute and try again.\n";
    }
    # odoo-manage login-limit END
    location / {
        proxy_pass http://${UPSTREAM_MAIN};
        proxy_http_version 1.1;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
        proxy_set_header X-Forwarded-Host \$host;
        proxy_connect_timeout 60;
        proxy_send_timeout 300;
        proxy_read_timeout 600;
        proxy_hide_header X-Powered-By;
        proxy_hide_header Server;
        # Odoo sends these too; drop its copy so each header appears once
        proxy_hide_header X-Frame-Options;
        proxy_hide_header X-Content-Type-Options;
    }

    access_log /var/log/nginx/${OE_USER}_access.log;
    error_log  /var/log/nginx/${OE_USER}_error.log warn;
}

# ── HTTP ────────────────────────────────────────────────────────────────────
# Without SSL: proxies directly to Odoo over HTTP.
# With SSL:    Certbot (--redirect) converts this block to an HTTPS redirect.
server {
    listen 80;
    listen [::]:80;
    server_name ${NGINX_DOMAIN};

    location ^~ /.well-known/acme-challenge/ {
        allow all;
        root /var/www/certbot;
        default_type "text/plain";
        try_files \$uri =404;
    }

    # ── Block Database Manager (security) ───────────────────────────────
    location ~* ^/web/database {
        # Plain-text body: Nginx's default error page names the server software
        default_type text/plain;
        return 403 "403 Forbidden\n";
    }

    # WebSocket for installs without SSL (with SSL Certbot redirects to HTTPS)
    location /websocket {
        proxy_pass http://${WS_TARGET};
        proxy_http_version 1.1;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection \$connection_upgrade;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
        proxy_read_timeout 3600;
        proxy_send_timeout 3600;
        proxy_buffering off;
    }

    # odoo-manage login-limit BEGIN — login, 2FA code, sign-up, password reset, API login
    location ~ ${LL_LOCATION} {
        limit_req zone=odoo_login_${LL_N} burst=10 nodelay;
        limit_req_status 429;
        error_page 429 = @odoo_login_limited;
        proxy_pass http://${UPSTREAM_MAIN};
        proxy_http_version 1.1;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
        proxy_read_timeout 600;
    }
    location @odoo_login_limited {
        default_type text/plain;
        return 429 "Too many login attempts from your address. Wait a minute and try again.\n";
    }
    # odoo-manage login-limit END
    location / {
        proxy_pass http://${UPSTREAM_MAIN};
        proxy_http_version 1.1;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
        proxy_connect_timeout 60;
        proxy_send_timeout 300;
        proxy_read_timeout 600;
    }
}
NGINXEOF

    sudo ln -sf "$NGINX_SITE" "/etc/nginx/sites-enabled/${OE_USER}"

    sudo nginx -t || print_error "Nginx configuration test failed!"
    sudo systemctl reload nginx
    print_info "Nginx configured for instance '$OE_USER'."
    print_security "Login rate limit: 10 attempts at once, then 10 per minute per visitor IP (odoo-manage login-limit)."

    # Enable proxy_mode in Odoo config
    local CONFIG_FILE="/etc/${OE_USER}-server.conf"
    if ! grep -q "^proxy_mode" "$CONFIG_FILE"; then
        echo "proxy_mode         = True" | sudo tee -a "$CONFIG_FILE" > /dev/null
        sudo systemctl restart "${OE_USER}-server"
        print_step "Waiting for Odoo to come back up after enabling proxy_mode (up to 60s)..."
        wait_for_service_active "${OE_USER}-server" \
            || print_error "Odoo did not come back up after enabling proxy_mode. Run: journalctl -u ${OE_USER}-server -n 50"
    fi

    # ── SSL / Let's Encrypt ────────────────────────────────────────────
    if [[ "$SSL_CHOICE" =~ ^(y|yes)$ ]]; then
        print_step "Requesting SSL certificate from Let's Encrypt..."
        sudo apt-get install -y certbot python3-certbot-nginx \
            || print_error "Failed to install Certbot."

        # Cloudflare lock mode: make sure Let's Encrypt can reach port 80 even
        # if another instance already locked it (proxy OFF → direct validation).
        # apply_cloudflare_lock removes this rule right after.
        if [[ "$CLOUDFLARE_LOCK" == "true" ]]; then
            sudo ufw allow 80/tcp >/dev/null 2>&1 || true
        fi

        if sudo certbot --nginx \
                --non-interactive --agree-tos \
                --email "$LETSENCRYPT_EMAIL" \
                --domains "$NGINX_DOMAIN" \
                --redirect 2>/dev/null; then
            print_info "SSL certificate installed. HTTPS enabled."
            # Add HSTS now that a valid certificate is in place
            local NGINX_SITE_SSL="/etc/nginx/sites-available/${OE_USER}"
            if ! grep -q "Strict-Transport-Security" "$NGINX_SITE_SSL"; then
                sudo sed -i \
                    '/add_header Referrer-Policy/a\    add_header Strict-Transport-Security "max-age=31536000; includeSubDomains" always;' \
                    "$NGINX_SITE_SSL"
                # Verify HSTS was actually injected (sed silently skips if anchor not found)
                if ! grep -q "Strict-Transport-Security" "$NGINX_SITE_SSL"; then
                    print_warn "HSTS injection failed — anchor line not found. Add it manually to $NGINX_SITE_SSL"
                elif sudo nginx -t >/dev/null 2>&1; then
                    sudo systemctl reload nginx
                    print_security "HSTS enabled (max-age=1 year, includeSubDomains)."
                else
                    print_warn "nginx -t failed after HSTS injection — HSTS not applied. Check config manually."
                fi
            fi
            NGINX_ACCESS_URL="https://${NGINX_DOMAIN}"
        else
            print_warn "SSL certificate request failed. Site accessible via HTTP only."
            NGINX_ACCESS_URL="http://${NGINX_DOMAIN}"
        fi

        # Block direct port access when using Nginx+SSL
        sudo ufw deny "$OE_PORT" >/dev/null 2>&1 || true
        print_info "Direct port $OE_PORT blocked (Nginx handles traffic)."
    else
        NGINX_ACCESS_URL="http://${NGINX_DOMAIN}"
        sudo ufw deny "$OE_PORT" >/dev/null 2>&1 || true
        print_info "Direct port $OE_PORT blocked (Nginx handles traffic)."
    fi

    # Cloudflare-only firewall — applied last, after the certificate.
    [[ "$CLOUDFLARE_LOCK" == "true" ]] && apply_cloudflare_lock
    return 0
}

step_generate_manifest() {
    sudo mkdir -p "$MANIFEST_DIR"
    local MANIFEST_FILE
    MANIFEST_FILE="$MANIFEST_DIR/${OE_USER}_$(date +%Y%m%d_%H%M%S)_manifest.json"
    local NGINX_EN="false"
    local SSL_EN="false"
    local QJ_EN="false"
    [[ "$NGINX_CHOICE" =~ ^(y|yes)$ ]] && NGINX_EN="true"
    [[ "$SSL_CHOICE"   =~ ^(y|yes)$ ]] && SSL_EN="true"
    [[ "$INSTALL_QUEUE_JOB" == "True" ]] && QJ_EN="true"

    cat > "$MANIFEST_FILE" <<EOF
{
  "instance_name":    "$OE_USER",
  "odoo_version":     "$OE_VERSION",
  "http_port":        $OE_PORT,
  "gevent_port":      $GEVENT_PORT,
  "workers":          $OE_WORKERS,
  "cloudflare_lock":  $CLOUDFLARE_LOCK,
  "wkhtmltopdf":      $( [[ "$INSTALL_WKHTMLTOPDF" == "True" ]] && echo true || echo false ),
  "script_version":   "3.3.2",
  "nginx_enabled":    $NGINX_EN,
  "domain":           "$NGINX_DOMAIN",
  "ssl_enabled":      $SSL_EN,
  "queue_job_enabled":$QJ_EN,
  "ssl_email":        "$LETSENCRYPT_EMAIL",
  "server_ip":        "$SERVER_IP",
  "installation_date":"$(date -Iseconds)"
}
EOF
    sudo chmod 600 "$MANIFEST_FILE"
    print_info "Manifest saved: $MANIFEST_FILE"
}

step_cleanup() {
    [[ -z "$WORK_TMP" ]] || rm -rf "$WORK_TMP"
    WORK_TMP=""
    print_info "Temporary files removed."
}

# Management tool (odoo_manage.sh + delete_odoo.sh) → /usr/local/sbin/odoo-manage
MANAGE_TOOL_INSTALLED=false
step_install_manage_tool() {
    if [ ! -f "$SCRIPT_DIR/odoo_manage.sh" ]; then
        print_warn "odoo_manage.sh not found next to this script — management tool not installed."
        return 0
    fi
    sudo mkdir -p /usr/local/lib/odoo-manage
    sudo install -m 755 "$SCRIPT_DIR/odoo_manage.sh" /usr/local/lib/odoo-manage/odoo_manage.sh
    [ -f "$SCRIPT_DIR/delete_odoo.sh" ] && \
        sudo install -m 755 "$SCRIPT_DIR/delete_odoo.sh" /usr/local/lib/odoo-manage/delete_odoo.sh
    sudo ln -sf /usr/local/lib/odoo-manage/odoo_manage.sh /usr/local/sbin/odoo-manage
    MANAGE_TOOL_INSTALLED=true
    print_info "Management tool installed: sudo odoo-manage"
}

# ─────────────────────────────────────────────────────────────────────────────
#  Phase 3: Execute Installation
# ─────────────────────────────────────────────────────────────────────────────
execute_installation() {
    local START_TIME
    START_TIME=$(date +%s)

    print_section "System Preparation"
    execute_step "Checking required tools"   step_check_tools
    execute_step "Checking Ubuntu version"   step_check_ubuntu
    execute_step "Updating system packages"  step_update_system
    execute_step "Installing system packages" step_install_packages
    execute_step "Installing Node.js ${NODE_MAJOR} LTS" step_install_nodejs
    execute_step "Installing wkhtmltopdf"    step_install_wkhtmltopdf

    # From here on the instance gets a user, role and files: mark it as an
    # unfinished installation until the very end (see partial_marker).
    if ! $DRY_RUN; then
        mkdir -p "$MANIFEST_DIR"; chmod 700 "$MANIFEST_DIR"
        date -Iseconds > "$(partial_marker "$OE_USER")"
        MARKER_CREATED=true
    fi

    print_section "PostgreSQL Setup"
    execute_step "Setting up PostgreSQL 16"  step_setup_postgresql
    execute_step "Creating PostgreSQL user"  step_create_pg_user

    print_section "System User & Directories"
    execute_step "Creating system user"      step_create_system_user
    execute_step "Setting up log directory"  step_setup_log_dir

    print_section "Odoo Source & Python"
    execute_step "Cloning Odoo source"       step_clone_odoo
    execute_step "Creating custom addons dir" step_create_addons_dir
    execute_step "Restoring kept filestore"  step_restore_kept_filestore
    execute_step "Installing queue_job"      step_install_queue_job
    execute_step "Setting permissions"       step_set_permissions
    execute_step "Creating Python venv"      step_create_venv
    execute_step "Installing Python deps"    step_install_python_deps

    print_section "Service Configuration"
    execute_step "Creating Odoo config file" step_create_config
    execute_step "Creating systemd service"  step_create_service
    execute_step "Starting Odoo service"     step_start_service

    if [[ "$NGINX_CHOICE" =~ ^(y|yes)$ ]]; then
        print_section "Nginx & SSL"
        execute_step "Configuring Nginx"     step_configure_nginx
    else
        NGINX_ACCESS_URL="http://${SERVER_IP}:${OE_PORT}"
        execute_step "Opening port ${OE_PORT} in UFW (if active)" step_open_direct_port
    fi

    print_section "Finalization"
    execute_step "Generating manifest"       step_generate_manifest
    execute_step "Cleaning up temp files"    step_cleanup
    execute_step "Installing management tool" step_install_manage_tool
    $DRY_RUN || rm -f "$(partial_marker "$OE_USER")"

    # Dry-run: nothing was installed — do not print a fake "Installation
    # Complete" box with an empty master password.
    if $DRY_RUN; then
        echo ""
        local BOX_C="$YELLOW"
        box_top
        box_title "DRY RUN COMPLETE - no changes were made" "🔍"
        box_bottom
        echo "  All checks passed. Run the same command without --dry-run"
        echo "  (with --non-interactive) to perform the installation."
        echo ""
        return 0
    fi

    # ── Duration ────────────────────────────────────────────────────────────
    local END_TIME DURATION
    END_TIME=$(date +%s)
    DURATION=$((END_TIME - START_TIME))

    # ── Production Security Advisory ────────────────────────────────────────
    echo -e "${PURPLE}"
    echo "  ─── Production Hardening Checklist ─────────────────────────────"
    echo ""
    if [[ "$NGINX_CHOICE" =~ ^(y|yes)$ ]]; then
        echo "  [✓] Database manager blocked via Nginx (HTTP + HTTPS)"
        echo "      location ~* ^/web/database { return 403; }"
    else
        echo "  [!] Database manager NOT blocked — Nginx not configured."
        echo "      Add to Odoo config:  list_db = False"
        echo "      Then:  sudo systemctl restart ${OE_USER}-server"
    fi
    echo ""
    echo "  [ ] Optional: Extra hardening via Odoo config (recommended for production):"
    echo "        sudo nano /etc/${OE_USER}-server.conf"
    echo "        # Add:  list_db = False"
    echo "        #        dbfilter = ^<database_name>\$   (your database name, not the instance name)"
    echo "        sudo systemctl restart ${OE_USER}-server"
    echo ""
    echo "  [ ] Review UFW firewall rules:   sudo ufw status"
    # Same detection as the security report in odoo-manage: package installed and enabled
    local auto_upd=""
    auto_upd=$(apt-config dump 2>/dev/null | sed -nE 's/^APT::Periodic::Unattended-Upgrade "([0-9]+)";/\1/p' | tail -n 1) || true
    if ! dpkg -s unattended-upgrades >/dev/null 2>&1; then
        echo "  [ ] Enable automatic OS updates: sudo apt install unattended-upgrades"
    elif [[ "${auto_upd:-0}" == 0 ]]; then
        echo "  [ ] Enable automatic OS updates: sudo dpkg-reconfigure -plow unattended-upgrades"
    else
        echo "  [✓] Automatic OS updates:        on (unattended-upgrades)"
    fi
    echo "  [✓] Log rotation configured:     /etc/logrotate.d/${OE_USER}-odoo"
    echo ""
    echo "  ─────────────────────────────────────────────────────────────────"
    echo -e "${NC}"

    # ── Final Summary Box ───────────────────────────────────────────────────
    echo ""
    local BOX_C="$GREEN"
    box_top
    box_title "Installation Complete" "✅"
    box_mid
    box_row "Instance Name"  "$OE_USER"
    box_row "Odoo Version"   "$OE_VERSION"
    box_row "Service Name"   "${OE_USER}-server"
    box_row "HTTP Port"      "$OE_PORT"
    box_row "Gevent/WS Port" "$GEVENT_PORT"
    box_row "Access URL"     "$NGINX_ACCESS_URL"
    box_row "Config File"    "/etc/${OE_USER}-server.conf"
    box_row "Log File"       "/var/log/$OE_USER/${OE_USER}-server.log"
    box_row "Source Code"    "/$OE_USER/${OE_USER}-server"
    box_row "Custom Addons"  "/$OE_USER/custom/addons"
    box_row "Workers"        "$OE_WORKERS"
    local _qj_final="No"; [[ "$INSTALL_QUEUE_JOB" == "True" ]] && _qj_final="Yes (server-wide)"
    box_row "queue_job"      "$_qj_final"
    box_row "Install Time"   "$((DURATION / 60)) min $((DURATION % 60)) sec"
    box_mid
    box_row "Master Password" "$OE_SUPERADMIN" "${BOLD}${RED}"
    box_row "Password Backup" "$SECRETS_FILE"
    box_bottom
    echo ""

    # ── Security Warning ────────────────────────────────────────────────────
    BOX_C="$YELLOW"
    box_top
    box_title "SECURITY REMINDER - ACTION REQUIRED" "🔒"
    box_mid
    box_line ""
    box_line "The master password is displayed above in plain text."
    box_line "Before leaving this terminal:"
    box_line ""
    box_line "  1. Copy the master password somewhere safe."
    box_line "  2. Clear the terminal history:  history -c && history -w"
    box_line "  3. If this output was saved to a file (e.g. | tee),"
    box_line "     delete that file - it contains the password."
    box_line ""
    box_line "The password is also saved in this root-only file:"
    box_line "  $SECRETS_FILE"
    box_line ""
    box_bottom
    echo ""

    # ── Quick Commands ───────────────────────────────────────────────────────
    echo -e "${CYAN}  Quick commands:${NC}"
    if $MANAGE_TOOL_INSTALLED; then
        echo "    Manage    : sudo odoo-manage            (menu: health, databases, backups, security)"
        echo "    First DB  : sudo odoo-manage create-db --instance ${OE_USER} --db <name>"
        echo "    Backup    : sudo odoo-manage backup --instance ${OE_USER} --all"
    else
        # Prefork binds the HTTP port, so the service is stopped while the
        # database is initialised (--no-http) and started again afterwards.
        local _mods="base"; [[ "$INSTALL_QUEUE_JOB" == "True" ]] && _mods="base,queue_job"
        echo "    First DB  : sudo systemctl stop ${OE_USER}-server && \\"
        echo "                sudo -u ${OE_USER} /${OE_USER}/venv/bin/python /${OE_USER}/${OE_USER}-server/odoo-bin \\"
        echo "                  -c /etc/${OE_USER}-server.conf -d <name> -i ${_mods} --stop-after-init --workers 0 --no-http && \\"
        echo "                sudo systemctl start ${OE_USER}-server      (then change the admin/admin password)"
    fi
    echo "    Status    : sudo systemctl status ${OE_USER}-server"
    echo "    Restart   : sudo systemctl restart ${OE_USER}-server"
    echo "    Logs      : sudo tail -f /var/log/${OE_USER}/${OE_USER}-server.log"
    echo "    Config    : sudo nano /etc/${OE_USER}-server.conf"
    echo ""
}

# ─────────────────────────────────────────────────────────────────────────────
#  Main
# ─────────────────────────────────────────────────────────────────────────────
main() {
    # Must run as root
    if [[ "$EUID" -ne 0 ]]; then
        ERROR_SHOWN=true
        echo -e "${RED}[✖ ERROR]${NC} Please run as root: sudo $0 $*"
        exit 1
    fi

    parse_arguments "$@"

    # One installation at a time: two runs would fight over apt, ports and the
    # worker/connection budget. The lock is released automatically on exit.
    if ! $DRY_RUN; then
        # /run (root-only), not the world-writable /run/lock: there any local user
        # could create this file first and block every installation.
        local lock=/run/odoo-install.lock other
        exec 9>>"$lock"
        if ! flock -n 9; then
            other=$(cat "$lock" 2>/dev/null || true)
            print_error "Another installation is already running${other:+ ($other)}. Wait for it to finish."
        fi
        echo "PID $$, started $(date '+%H:%M:%S')" > "$lock"
    fi

    if [[ "$CONFIG_MODE" == "interactive" ]]; then
        gather_inputs
    else
        # Validate non-interactive required fields
        [[ -z "$OE_USER" ]]    && print_error "--instance is required in non-interactive mode."
        [[ -z "$OE_VERSION" ]] && print_error "--version is required in non-interactive mode."
        [[ -z "$OE_PORT" ]]    && OE_PORT="8069"
        validate_instance_name "$OE_USER" || print_error "Invalid instance name: $OE_USER"
        is_reserved_name "$OE_USER" && print_error "'$OE_USER' is a system directory name (/$OE_USER) and cannot be used as an instance name."
        validate_port_range "$OE_PORT"    || print_error "Invalid port: $OE_PORT"
        if is_partial_install "$OE_USER" && ! is_odoo_instance "$OE_USER"; then
            print_error "A previous installation of '$OE_USER' did not finish. Clean it up first: sudo ./delete_odoo.sh --instance $OE_USER"
        fi
        home_path_conflict "$OE_USER" && print_error "/$OE_USER already exists and is not an Odoo instance — choose another --instance name."
        # Never silently overwrite an existing instance (config + master password)
        # in unattended mode — deletion must be an explicit, separate action.
        if check_instance_exists "$OE_USER"; then
            print_error "Instance/user '$OE_USER' already exists. Remove it first (sudo ./delete_odoo.sh --instance $OE_USER) or choose another name."
        fi
        ports_available "$OE_PORT" || print_error "Choose another --port."
        case "$OE_VERSION" in
            17.0|18.0|19.0|20.0) ;;
            *) print_error "Invalid version: '$OE_VERSION'. Supported: ${SUPPORTED_VERSIONS// / | }" ;;
        esac
        check_odoo_python_compat "$OE_VERSION" \
            || print_error "Odoo $OE_VERSION requires Python $(odoo_min_python "$OE_VERSION")+ (server has $(get_python_version)). Use Ubuntu 24.04+ or an older Odoo version."
        warn_if_python_too_new
        if [[ "$SSL_CHOICE" =~ ^(y|yes)$ ]] && ! [[ "$NGINX_CHOICE" =~ ^(y|yes)$ ]]; then
            print_error "--ssl requires --nginx. SSL works only through Nginx reverse proxy."
        fi
        if [[ "$SSL_CHOICE" =~ ^(y|yes)$ ]] && [[ -z "$LETSENCRYPT_EMAIL" ]]; then
            print_error "--email is required when --ssl is enabled."
        fi
        if [[ "$NGINX_CHOICE" =~ ^(y|yes)$ ]] && [[ -z "$NGINX_DOMAIN" ]]; then
            NGINX_DOMAIN="$SERVER_IP"
            print_warn "No --domain specified. Using server IP: $SERVER_IP"
        fi
        if [[ "$NGINX_CHOICE" =~ ^(y|yes)$ ]]; then
            validate_domain "$NGINX_DOMAIN" || print_error "Invalid --domain: '$NGINX_DOMAIN'"
            if [[ "$SSL_CHOICE" =~ ^(y|yes)$ ]] && is_ip_address "$NGINX_DOMAIN"; then
                print_error "--ssl needs a real domain name — Let's Encrypt cannot issue certificates for an IP address."
            fi
        fi
        GEVENT_PORT=$((OE_PORT + 3))
    fi

    resolve_cloudflare_lock
    resolve_workers
    validate_configuration
    execute_installation
}

main "$@"

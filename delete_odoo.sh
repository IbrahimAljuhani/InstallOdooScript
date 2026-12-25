#!/bin/bash
################################################################################
# Odoo Instance Deletion Script
# Author: Ibrahim Aljuhani
# Compatible with: install_odoo.sh v3.3.1
# Features: Safe detection, Dry-run, Non-interactive, Backup, Full cleanup
################################################################################
set -euo pipefail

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

trap 'echo -e "${RED}[FATAL]${NC} Deletion aborted unexpectedly at line $LINENO — check the output above." >&2' ERR

print_info()    { echo -e "${GREEN}[✔ DONE ]${NC} $1"; }
print_warn()    { echo -e "${YELLOW}[⚠ WARN ]${NC} $1"; }
print_error()   { echo -e "${RED}[✖ ERROR]${NC} $1"; exit 1; }
print_step()    { echo -e "${CYAN}[  ==>  ]${NC} $1"; }
print_danger()  { echo -e "${RED}[🔥 WARN ]${NC} $1"; }

# ─── Boxes (same helpers as install_odoo.sh) ──────────────────────────────────
# Padded by code, never by hand. Titles and values must be ASCII; an emoji is
# passed separately as the icon (two columns wide).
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
# Values and text are never cut: names and paths must stay readable.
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
box_line() {    # box_line <text> — long text wraps at a space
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

# Real (Let's Encrypt) certificate of an instance's Nginx site, or "".
# Every site has a 443 block with the installer's self-signed placeholder
# (/etc/nginx/ssl/dummy.crt) until certbot replaces it — that is not SSL.
site_cert() {
    local site="/etc/nginx/sites-available/$1" c
    [ -f "$site" ] || return 0
    c=$(grep -m1 -E '^[[:space:]]*ssl_certificate[[:space:]]' "$site" | awk '{print $2}' | tr -d ';' || true)
    [[ "$c" == /etc/nginx/ssl/dummy.crt ]] && c=""
    echo "$c"
}

print_banner() {
    echo ""
    box_top
    box_title "Odoo Instance Deletion Tool"
    box_title "Version 3.3.1"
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
#  Configuration
# ─────────────────────────────────────────────────────────────────────────────
DRY_RUN=false
FORCE=false
BACKUP=false
BACKUP_FAILED=false
KEEP_DB=false
OE_USER=""

BACKUP_DIR="/root/odoo-backups"
MANIFEST_DIR="/root/odoo-installs"
KEPT_FILESTORE_DIR="/root/odoo-kept-filestore"   # shared with install_odoo.sh
LOG_FILE="/root/odoo-deletion-log.txt"
TEMP_REPORT=""

# ─────────────────────────────────────────────────────────────────────────────
#  Help
# ─────────────────────────────────────────────────────────────────────────────
show_help() {
    print_banner
    echo -e "${BOLD}Usage:${NC}"
    echo ""
    echo "  Interactive (default):"
    echo "    sudo ./delete_odoo.sh"
    echo ""
    echo "  Non-Interactive:"
    echo "    sudo ./delete_odoo.sh --instance <name> [--backup] [--force] [--dry-run]"
    echo ""
    echo -e "${BOLD}Options:${NC}"
    printf "  %-20s %s\n" "--instance <name>"  "Instance name to delete"
    printf "  %-20s %s\n" "--backup"           "Create full backup before deletion"
    printf "  %-20s %s\n" "--keep-db"          "Keep the PostgreSQL role and its databases"
    printf "  %-20s %s\n" "--force"            "Skip confirmation prompt"
    printf "  %-20s %s\n" "--dry-run"          "Simulate deletion without making changes"
    printf "  %-20s %s\n" "--help, -h"         "Show this help message"
    echo ""
    echo -e "${BOLD}Examples:${NC}"
    echo "  sudo ./delete_odoo.sh"
    echo "  sudo ./delete_odoo.sh --instance prod --backup --force"
    echo "  sudo ./delete_odoo.sh --instance test --dry-run"
    exit 0
}

# ─────────────────────────────────────────────────────────────────────────────
#  Instance Detection
#  Validates all artifacts created by install_odoo.sh v3.3.1
# ─────────────────────────────────────────────────────────────────────────────
is_odoo_instance() {
    local user="$1"
    # All four artifacts must exist to qualify as a valid instance
    ! is_reserved_name "$user"                               &&
    [ -f "/etc/${user}-server.conf" ]                        &&
    [ -f "/etc/systemd/system/${user}-server.service" ]      &&
    [ -d "/$user/${user}-server" ]                           &&
    [ -f "/$user/${user}-server/odoo-bin" ]
}

# Same rules as install_odoo.sh: a name equal to a top-level system directory
# is never an instance (its home /<name> would be that directory).
RESERVED_NAMES="bin boot cdrom dev etc home lib lib32 lib64 libx32 lost+found media mnt
opt proc root run sbin snap srv swap sys tmp usr var"
is_reserved_name() {
    local n
    for n in $RESERVED_NAMES; do [[ "$1" == "$n" ]] && return 0; done
    return 1
}

# install_odoo.sh writes this marker when it starts creating the instance and
# removes it at the end: a leftover marker = an installation that failed.
partial_marker()     { echo "$MANIFEST_DIR/.installing_$1"; }
is_partial_install() { [ -f "$(partial_marker "$1")" ]; }

# Something this script may delete: a complete instance or a failed install.
is_deletable() {
    is_reserved_name "$1" && return 1
    is_odoo_instance "$1" || is_partial_install "$1"
}

# ─────────────────────────────────────────────────────────────────────────────
#  PostgreSQL helpers
#  Odoo databases are created from the web UI with ANY name the user picks —
#  never assume the database is named after the instance. Every database
#  owned by the instance's PostgreSQL role belongs to that instance.
# ─────────────────────────────────────────────────────────────────────────────
pg_sql_literal() { local s="${1//\'/\'\'}"; printf "'%s'" "$s"; }
pg_sql_ident()   { local s="${1//\"/\"\"}"; printf '"%s"' "$s"; }

pg_role_exists() {
    sudo -u postgres psql -d postgres -tAc \
        "SELECT 1 FROM pg_roles WHERE rolname = $(pg_sql_literal "$1")" 2>/dev/null | grep -c 1 >/dev/null
}

# One database name per line
list_instance_dbs() {
    sudo -u postgres psql -d postgres -tAc \
        "SELECT d.datname FROM pg_database d JOIN pg_roles r ON d.datdba = r.oid
         WHERE r.rolname = $(pg_sql_literal "$1") AND NOT d.datistemplate
         ORDER BY d.datname" 2>/dev/null || true
}

detect_instances() {
    local instances=()
    while IFS= read -r user; do
        if [[ "$user" =~ ^[a-z][a-z0-9_-]*$ ]] && id -u "$user" &>/dev/null; then
            if is_deletable "$user"; then
                instances+=("$user")
            fi
        fi
    done < <(cut -d: -f1 /etc/passwd | sort)
    # Failed installations that stopped before the system user was created
    local m n
    for m in "$MANIFEST_DIR"/.installing_*; do
        [ -f "$m" ] || continue
        n="${m##*/.installing_}"
        [[ "$n" =~ ^[a-z][a-z0-9_-]*$ ]] && ! id -u "$n" &>/dev/null && ! is_reserved_name "$n" && instances+=("$n")
    done
    [[ ${#instances[@]} -gt 0 ]] && printf '%s\n' "${instances[@]}"
}

# ─────────────────────────────────────────────────────────────────────────────
#  Instance Info Summary
# ─────────────────────────────────────────────────────────────────────────────
show_instance_info() {
    local user="$1"
    local port=""
    local lp_port=""
    local nginx_domain=""
    local has_nginx="No"
    local has_ssl="No"
    local has_manifest="No"
    local has_cache="No"

    # Read port from config
    if [ -f "/etc/${user}-server.conf" ]; then
        port=$(grep "^http_port" "/etc/${user}-server.conf" 2>/dev/null \
               | awk -F'=' '{print $2}' | tr -d ' ' || echo "N/A")
        # v3.1.0+ writes gevent_port; older installs used longpolling_port
        lp_port=$(grep -E "^(gevent_port|longpolling_port)" "/etc/${user}-server.conf" 2>/dev/null \
                  | head -1 | awk -F'=' '{print $2}' | tr -d ' ' || echo "N/A")
    fi

    # Check Nginx
    if [ -f "/etc/nginx/sites-available/${user}" ]; then
        has_nginx="Yes"
        nginx_domain=$(grep "server_name" "/etc/nginx/sites-available/${user}" 2>/dev/null \
                       | awk '{print $2}' | tr -d ';' | head -1 || echo "N/A")
        [[ -n "$(site_cert "$user")" ]] && has_ssl="Yes"
    fi

    # Check manifest files
    ls "$MANIFEST_DIR/${user}_"*"_manifest.json" &>/dev/null 2>&1 \
        && has_manifest="Yes"

    # Check Nginx cache
    [ -d "/var/cache/nginx/odoo_static_${user}" ] && has_cache="Yes"

    # Databases owned by the instance's PostgreSQL role
    local dbs
    dbs=$(list_instance_dbs "$user" | paste -sd, - | sed 's/,/, /g')

    echo ""
    box_top
    box_title "Instance Information"
    box_mid
    box_row "Instance Name"    "$user"
    box_row "HTTP Port"        "${port:-N/A}"
    box_row "Gevent/WS Port"   "${lp_port:-N/A}"
    box_row "Nginx Configured" "$has_nginx"
    box_row "Domain"           "${nginx_domain:-N/A}"
    box_row "SSL Enabled"      "$has_ssl"
    box_row "Manifest Files"   "$has_manifest"
    box_row "Nginx Cache"      "$has_cache"
    box_row "Databases"        "${dbs:-None}"
    box_bottom
    echo ""
}

# ─────────────────────────────────────────────────────────────────────────────
#  Report Helper
# ─────────────────────────────────────────────────────────────────────────────
report() {
    echo "  $1" >> "$TEMP_REPORT"
}

# ─────────────────────────────────────────────────────────────────────────────
#  Backup
# ─────────────────────────────────────────────────────────────────────────────
backup_instance() {
    local user="$1"
    local timestamp
    timestamp=$(date +%Y%m%d_%H%M%S)
    local backup_path="$BACKUP_DIR/${user}_${timestamp}"

    print_step "Creating backup at: $backup_path"
    sudo mkdir -p "$backup_path"

    # Home directory — data only. The Odoo source, the Python venv and the pip
    # cache are re-created by install_odoo.sh (often 1–2 GB that would make the
    # backup slow and large); their version is recorded in source.txt instead.
    if [ -d "/$user" ]; then
        local src="/$user/${user}-server"
        if [ -d "$src/.git" ]; then
            # The repository belongs to the instance user; as root, git refuses
            # it ("dubious ownership") unless the directory is marked safe.
            local g=(git -c "safe.directory=$src" -C "$src")
            {
                echo "odoo_branch=$("${g[@]}" rev-parse --abbrev-ref HEAD 2>/dev/null || echo '?')"
                echo "odoo_commit=$("${g[@]}" rev-parse HEAD 2>/dev/null || echo '?')"
                echo "note=Source, venv and pip cache are not in home.tar.gz; reinstall with install_odoo.sh."
            } | sudo tee "$backup_path/source.txt" > /dev/null
        fi
        print_step "Compressing home directory (filestore, custom addons — without source and venv)..."
        if sudo tar -czf "$backup_path/home.tar.gz" -C / --anchored \
                --exclude="$user/${user}-server" --exclude="$user/venv" --exclude="$user/.cache" \
                "$user" 2>/dev/null; then
            report "✓ Home directory (filestore, custom addons) backed up → $backup_path/home.tar.gz"
            report "  Odoo source and venv not included — version recorded in source.txt"
        else
            report "✖ Home directory backup FAILED"
            print_warn "Home directory backup failed."
            BACKUP_FAILED=true
        fi
    fi

    # Config file
    if [ -f "/etc/${user}-server.conf" ]; then
        sudo cp "/etc/${user}-server.conf" "$backup_path/" 2>/dev/null || true
        report "✓ Config file backed up"
    fi

    # Systemd service
    if [ -f "/etc/systemd/system/${user}-server.service" ]; then
        sudo cp "/etc/systemd/system/${user}-server.service" "$backup_path/" 2>/dev/null || true
        report "✓ Systemd service file backed up"
    fi

    # PostgreSQL databases — every database owned by the instance role.
    # (The filestore — attachments — lives in the home directory archive:
    #  /<instance>/.local/share/Odoo/filestore/<db>.)
    local db dbs
    dbs=$(list_instance_dbs "$user")
    if [[ -z "$dbs" ]]; then
        report "⚠ No PostgreSQL databases owned by '$user' — nothing to dump"
    fi
    while IFS= read -r db; do
        [[ -z "$db" ]] && continue
        local dump_file="$backup_path/db_${db//[^A-Za-z0-9._-]/_}.dump"
        print_step "Dumping PostgreSQL database '$db'..."
        # Custom format (-Fc): compressed, restore with pg_restore
        if sudo -u postgres pg_dump -Fc "$db" > "$dump_file" 2>/dev/null; then
            report "✓ PostgreSQL database '$db' backed up → $dump_file"
        else
            report "✖ PostgreSQL database '$db' backup FAILED"
            print_warn "Backup of database '$db' failed."
            BACKUP_FAILED=true
        fi
    done <<< "$dbs"

    # Nginx config
    if [ -f "/etc/nginx/sites-available/$user" ]; then
        sudo cp "/etc/nginx/sites-available/$user" "$backup_path/nginx_${user}" 2>/dev/null || true
        report "✓ Nginx config backed up"
    fi

    # Manifest files (new in install_odoo.sh v3.0.0)
    local manifests
    manifests=$(ls "$MANIFEST_DIR/${user}_"*"_manifest.json" 2>/dev/null || true)
    if [ -n "$manifests" ]; then
        while IFS= read -r mf; do
            [[ -z "$mf" ]] && continue
            sudo cp "$mf" "$backup_path/" 2>/dev/null || true
        done <<< "$manifests"
        report "✓ Manifest JSON files backed up"
    fi

    # Root-only: directory 700, files 600 (600 on a directory makes it untraversable)
    sudo chmod 700 "$BACKUP_DIR" "$backup_path"
    sudo find "$backup_path" -type f -exec chmod 600 {} +
    print_info "Backup complete: $backup_path"
    report ""
}

# ─────────────────────────────────────────────────────────────────────────────
#  Deletion Steps (each is an isolated function — no eval)
# ─────────────────────────────────────────────────────────────────────────────

step_stop_service() {
    if $DRY_RUN; then
        print_info "[DRY RUN] Would stop: ${OE_USER}-server"
        report "[DRY RUN] Stop service ${OE_USER}-server"
        return
    fi
    # Graceful shutdown first
    sudo systemctl stop "${OE_USER}-server" 2>/dev/null || true
    # Wait up to 10 seconds for graceful shutdown
    for i in $(seq 1 5); do
        sleep 2
        sudo systemctl is-active --quiet "${OE_USER}-server" 2>/dev/null || break
    done
    # Force kill if still running
    sudo systemctl kill --signal=SIGKILL "${OE_USER}-server" 2>/dev/null || true
    sleep 1
    sudo pkill -9 -u "$OE_USER" 2>/dev/null || true
    report "✓ Service stopped and processes killed"
    print_info "Service stopped."
}

step_remove_service_files() {
    if $DRY_RUN; then
        print_info "[DRY RUN] Would remove: /etc/systemd/system/${OE_USER}-server.service"
        report "[DRY RUN] Remove service file and config"
        return
    fi
    # Read port from config BEFORE removing it (needed for UFW cleanup)
    local oe_port
    oe_port=$(grep "^http_port" "/etc/${OE_USER}-server.conf" 2>/dev/null \
              | awk -F'=' '{print $2}' | tr -d ' ' || true)

    sudo systemctl disable --quiet "${OE_USER}-server" 2>/dev/null || true
    sudo rm -f "/etc/systemd/system/${OE_USER}-server.service"
    sudo rm -f "/etc/${OE_USER}-server.conf"
    sudo systemctl daemon-reload
    report "✓ Systemd service file removed"
    report "✓ Odoo config file removed"
    report "✓ Systemd daemon reloaded"

    # Remove UFW deny rule added by Nginx setup — only if it actually exists
    # (ufw prints "Could not delete non-existent rule" on stdout otherwise)
    if [[ -n "$oe_port" ]] && command -v ufw &>/dev/null \
       && sudo ufw status 2>/dev/null | grep -cE "^${oe_port}(/tcp)?[[:space:]]+DENY" >/dev/null; then
        sudo ufw delete deny "$oe_port" >/dev/null 2>&1 || true
        report "✓ UFW deny rule for port $oe_port removed"
        print_info "UFW rule for port $oe_port cleaned up."
    fi
    # Allow rule added for an instance without Nginx (install_odoo.sh 3.3.1+)
    if [[ -n "$oe_port" ]] && command -v ufw &>/dev/null \
       && sudo ufw status 2>/dev/null | grep -cE "^${oe_port}/tcp[[:space:]]+ALLOW[[:space:]]+Anywhere" >/dev/null; then
        sudo ufw delete allow "${oe_port}/tcp" >/dev/null 2>&1 || true
        report "✓ UFW allow rule for port $oe_port removed"
        print_info "UFW allow rule for port $oe_port removed."
    fi

    print_info "Service files removed."
}

step_remove_user_and_dirs() {
    if $DRY_RUN; then
        print_info "[DRY RUN] Would remove: system user '$OE_USER', /$OE_USER, /var/log/$OE_USER"
        report "[DRY RUN] Remove user, home dir, log dir"
        return
    fi
    # --keep-db: the databases stay, so their attachments (filestore, inside
    # the home directory) must survive too — otherwise the kept databases
    # point to files that no longer exist. Moved aside; install_odoo.sh
    # restores it automatically when an instance with the same name is
    # installed again.
    local fs="/$OE_USER/.local/share/Odoo/filestore"
    if $KEEP_DB && [ -d "$fs" ]; then
        local kept="$KEPT_FILESTORE_DIR/$OE_USER"
        sudo mkdir -p "$KEPT_FILESTORE_DIR"
        sudo chmod 700 "$KEPT_FILESTORE_DIR"
        sudo rm -rf "${kept:?}"
        sudo mv "$fs" "$kept"
        report "✓ Filestore kept (--keep-db) → $kept"
        print_info "Filestore moved to $kept (restored on reinstall)."
    fi

    sudo userdel -r "$OE_USER" 2>/dev/null || true
    sudo rm -rf "/${OE_USER:?}"
    sudo rm -rf "/var/log/${OE_USER:?}"
    report "✓ System user '$OE_USER' deleted"
    report "✓ Home directory /$OE_USER removed"
    report "✓ Log directory /var/log/$OE_USER removed"
    print_info "User and directories removed."
}

step_remove_postgresql() {
    local dbs db
    if $KEEP_DB; then
        print_info "PostgreSQL role and databases kept (--keep-db)."
        report "• PostgreSQL role '$OE_USER' and its databases kept (--keep-db)"
        return
    fi
    dbs=$(list_instance_dbs "$OE_USER")

    if [[ -z "$dbs" ]] && ! pg_role_exists "$OE_USER"; then
        print_warn "No PostgreSQL role or databases for '$OE_USER' — skipping."
        report "⚠ No PostgreSQL role/databases for '$OE_USER' — skipped"
        return
    fi

    if $DRY_RUN; then
        while IFS= read -r db; do
            [[ -z "$db" ]] && continue
            print_info "[DRY RUN] Would drop PostgreSQL database: '$db'"
            report "[DRY RUN] Drop PostgreSQL database '$db'"
        done <<< "$dbs"
        print_info "[DRY RUN] Would drop PostgreSQL role: '$OE_USER'"
        report "[DRY RUN] Drop PostgreSQL role '$OE_USER'"
        return
    fi

    while IFS= read -r db; do
        [[ -z "$db" ]] && continue
        # Terminate active connections first
        sudo -u postgres psql -d postgres -c \
            "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname = $(pg_sql_literal "$db");" \
            >/dev/null 2>&1 || true
        if sudo -u postgres psql -d postgres -c "DROP DATABASE IF EXISTS $(pg_sql_ident "$db");" >/dev/null 2>&1; then
            report "✓ PostgreSQL database '$db' dropped"
            print_info "Database '$db' dropped."
        else
            report "✖ Could not drop PostgreSQL database '$db'"
            print_warn "Could not drop database '$db' — manual review needed."
        fi
    done <<< "$dbs"

    if pg_role_exists "$OE_USER"; then
        if sudo -u postgres psql -d postgres -c "DROP ROLE IF EXISTS $(pg_sql_ident "$OE_USER");" >/dev/null 2>&1; then
            report "✓ PostgreSQL role '$OE_USER' dropped"
            print_info "PostgreSQL role '$OE_USER' dropped."
        else
            # Typically: the role still owns objects in another database
            report "✖ Could not drop PostgreSQL role '$OE_USER' (still owns objects?)"
            print_warn "Could not drop PostgreSQL role '$OE_USER' — it may still own objects elsewhere."
        fi
    fi
}

step_remove_nginx() {
    local has_site=false
    [ -f "/etc/nginx/sites-available/$OE_USER" ] && has_site=true
    [ -f "/etc/nginx/sites-enabled/$OE_USER" ]   && has_site=true

    if ! $has_site; then
        print_warn "No Nginx config found for '$OE_USER' — skipping."
        report "⚠ No Nginx config found — skipped"
        return
    fi

    # Let's Encrypt certificate (/etc/letsencrypt/live/<name>/fullchain.pem).
    # Kept with --keep-db (a reinstall will use it again — Let's Encrypt limits
    # how often the same certificate can be issued) or when another site uses it.
    local cert cert_name=""
    cert=$(site_cert "$OE_USER")
    if [[ "$cert" == /etc/letsencrypt/live/*/* ]]; then
        cert_name=$(basename "$(dirname "$cert")")
        if $KEEP_DB; then
            report "• SSL certificate '$cert_name' kept (--keep-db: reinstall will reuse it)"
            cert_name=""
        elif grep -lsF "/etc/letsencrypt/live/$cert_name/" /etc/nginx/sites-available/* 2>/dev/null \
                | grep -vxF "/etc/nginx/sites-available/$OE_USER" | grep -c . >/dev/null; then
            report "• SSL certificate '$cert_name' kept (used by another site)"
            cert_name=""
        fi
    fi

    if $DRY_RUN; then
        print_info "[DRY RUN] Would remove Nginx config for '$OE_USER'"
        report "[DRY RUN] Remove Nginx site config"
        if [[ -n "$cert_name" ]]; then
            print_info "[DRY RUN] Would delete SSL certificate: $cert_name"
            report "[DRY RUN] Delete SSL certificate '$cert_name' (certbot delete)"
        fi
        return
    fi

    sudo rm -f "/etc/nginx/sites-available/$OE_USER"
    sudo rm -f "/etc/nginx/sites-enabled/$OE_USER"
    report "✓ Nginx site config removed"

    if [[ -n "$cert_name" ]] && command -v certbot &>/dev/null; then
        if sudo certbot delete --cert-name "$cert_name" --non-interactive >/dev/null 2>&1; then
            report "✓ SSL certificate '$cert_name' deleted"
            print_info "SSL certificate '$cert_name' deleted."
        else
            report "⚠ Could not delete SSL certificate '$cert_name' — run: sudo certbot delete --cert-name $cert_name"
            print_warn "Could not delete SSL certificate '$cert_name'."
        fi
    fi

    if command -v nginx &>/dev/null; then
        if sudo nginx -t >/dev/null 2>&1; then
            sudo systemctl reload nginx 2>/dev/null || true
            report "✓ Nginx reloaded"
            print_info "Nginx config removed and reloaded."
        else
            report "⚠ Nginx config test failed after removal — manual review needed"
            print_warn "Nginx config test failed — manual review recommended."
        fi
    fi
}

# NEW: Remove Nginx static cache (created by install_odoo.sh v3.0.0)
step_remove_nginx_cache() {
    local cache_dir="/var/cache/nginx/odoo_static_${OE_USER}"

    if [ ! -d "$cache_dir" ]; then
        print_warn "No Nginx cache found for '$OE_USER' — skipping."
        report "⚠ No Nginx cache directory found — skipped"
        return
    fi

    if $DRY_RUN; then
        print_info "[DRY RUN] Would remove Nginx cache: $cache_dir"
        report "[DRY RUN] Remove Nginx cache: $cache_dir"
        return
    fi

    sudo rm -rf "${cache_dir:?}"
    report "✓ Nginx static cache removed: $cache_dir"
    print_info "Nginx cache removed."
}

# NEW: Remove manifest JSON files (created by install_odoo.sh v3.0.0)
step_remove_manifests() {
    local manifests
    manifests=$(ls "$MANIFEST_DIR/${OE_USER}_"*"_manifest.json" 2>/dev/null || true)

    if [ -z "$manifests" ]; then
        print_warn "No manifest files found for '$OE_USER' — skipping."
        report "⚠ No manifest files found — skipped"
        return
    fi

    if $DRY_RUN; then
        print_info "[DRY RUN] Would remove manifest files in $MANIFEST_DIR"
        report "[DRY RUN] Remove manifest JSON files"
        return
    fi

    local count=0
    while IFS= read -r f; do
        [[ -z "$f" ]] && continue
        sudo rm -f "$f"
        count=$((count + 1))
    done <<< "$manifests"

    report "✓ Removed $count manifest file(s) from $MANIFEST_DIR"
    print_info "Manifest files removed ($count file(s))."
}

# NEW: Remove logrotate config created by install_odoo.sh v3.0.0
step_remove_logrotate() {
    local logrotate_file="/etc/logrotate.d/${OE_USER}-odoo"

    if [ ! -f "$logrotate_file" ]; then
        print_warn "No logrotate config found for '$OE_USER' — skipping."
        report "⚠ No logrotate config found — skipped"
        return
    fi

    if $DRY_RUN; then
        print_info "[DRY RUN] Would remove: $logrotate_file"
        report "[DRY RUN] Remove logrotate config: $logrotate_file"
        return
    fi

    sudo rm -f "$logrotate_file"
    report "✓ Logrotate config removed: $logrotate_file"
    print_info "Logrotate config removed."
}

# NEW: Remove shared WebSocket map if this is the last Odoo instance
step_cleanup_shared_nginx_conf() {
    local ws_map="/etc/nginx/conf.d/ws_upgrade_map.conf"

    [ -f "$ws_map" ] || return 0

    # Count remaining Odoo systemd services (excluding the one being deleted).
    # This is more reliable than grepping Nginx configs for "odoo_" strings.
    # Note: "grep -c" already prints 0 when nothing matches (and exits 1), so
    # "|| echo 0" would produce "0\n0" — use "|| true" and default instead.
    local remaining
    remaining=$(systemctl list-unit-files --type=service --state=enabled,generated 2>/dev/null \
                | awk '{print $1}' \
                | grep -c '\-server\.service$' 2>/dev/null || true)
    [[ "$remaining" =~ ^[0-9]+$ ]] || remaining=0

    # Subtract the current instance (still listed in a dry run, or until
    # daemon-reload). The list is read first: "awk | grep -q" under pipefail
    # failed when grep stopped early (awk got SIGPIPE), so it was never subtracted.
    local units
    units=$(systemctl list-unit-files --type=service --state=enabled,generated 2>/dev/null | awk '{print $1}' || true)
    if grep -qxF "${OE_USER}-server.service" <<< "$units"; then
        remaining=$((remaining - 1))
    fi

    if [ "$remaining" -gt 0 ]; then
        print_warn "Other Odoo instances still active — keeping ws_upgrade_map.conf."
        report "⚠ WebSocket map kept ($remaining other Odoo instance(s) still active)"
        return
    fi

    if $DRY_RUN; then
        print_info "[DRY RUN] Would remove shared WebSocket map: $ws_map"
        report "[DRY RUN] Remove shared WebSocket map (last Odoo instance)"
        return
    fi

    sudo rm -f "$ws_map"
    report "✓ Shared WebSocket map removed (no remaining Odoo instances)"
    print_info "Shared WebSocket map removed."
}

# ─────────────────────────────────────────────────────────────────────────────
#  Main
# ─────────────────────────────────────────────────────────────────────────────
main() {
    # Must run as root
    if [[ "$EUID" -ne 0 ]]; then
        echo -e "${RED}[✖ ERROR]${NC} Please run as root: sudo $0 $*"
        exit 1
    fi

    # Parse arguments
    while [[ $# -gt 0 ]]; do
        case $1 in
            --instance)
                if [[ $# -lt 2 || -z "$2" || "$2" == --* ]]; then
                    echo -e "${RED}[✖ ERROR]${NC} Option '--instance' requires a value" >&2; exit 1
                fi
                OE_USER="$2"; shift 2 ;;
            --force)    FORCE=true; shift ;;
            --backup)   BACKUP=true; shift ;;
            --keep-db)  KEEP_DB=true; shift ;;
            --dry-run)  DRY_RUN=true; FORCE=true; shift ;;
            --help|-h)  show_help ;;
            *)          echo -e "${RED}[✖ ERROR]${NC} Unknown option: '$1' (see --help)" >&2; exit 1 ;;
        esac
    done

    # Clear the screen only for the interactive selector — when called by
    # install_odoo.sh / odoo-manage, keep their output visible.
    [[ -z "$OE_USER" && -t 1 ]] && clear
    print_banner

    if $DRY_RUN; then
        BOX_C="$YELLOW"
        box_top; box_title "DRY-RUN MODE - no changes will be made" "🔍"; box_bottom
        BOX_C="$ACCENT"
        echo ""
    fi

    # ── Detect instances ────────────────────────────────────────────────────
    print_section "Scanning for Odoo Instances"
    mapfile -t INSTANCES < <(detect_instances)

    if [ ${#INSTANCES[@]} -eq 0 ]; then
        print_info "No Odoo instances found on this server."
        exit 0
    fi

    # ── Select instance ─────────────────────────────────────────────────────
    if [[ -z "$OE_USER" ]]; then
        echo -e "  ${CYAN}Found ${#INSTANCES[@]} instance(s):${NC}"
        echo ""
        for i in "${!INSTANCES[@]}"; do
            printf "    %s) %s\n" "$((i+1))" "${INSTANCES[i]}"
        done
        echo ""
        read -rp "  Select instance number to DELETE (0 to cancel): " CHOICE

        if [[ "$CHOICE" == "0" || -z "$CHOICE" ]]; then
            print_info "Operation cancelled."
            exit 0
        fi

        if ! [[ "$CHOICE" =~ ^[0-9]+$ ]] || \
           [ "$CHOICE" -lt 1 ] || \
           [ "$CHOICE" -gt ${#INSTANCES[@]} ]; then
            print_error "Invalid choice."
        fi

        OE_USER="${INSTANCES[$((CHOICE-1))]}"
    fi

    # ── Validate ────────────────────────────────────────────────────────────
    if ! is_deletable "$OE_USER"; then
        print_error "Instance '$OE_USER' is not a valid Odoo instance or does not exist."
    fi
    if ! is_odoo_instance "$OE_USER"; then
        print_warn "'$OE_USER' is an unfinished installation — its leftovers will be removed."
    fi

    # ── Show instance info ──────────────────────────────────────────────────
    print_section "Instance Details"
    show_instance_info "$OE_USER"

    # ── Initialize report first (so backup_instance can append to it) ─────────
    TEMP_REPORT=$(mktemp)
    cat > "$TEMP_REPORT" <<EOF
Odoo Instance Deletion Report
══════════════════════════════════════════════════════════════════
Instance  : $OE_USER
Timestamp : $(date '+%Y-%m-%d %H:%M:%S')
Mode      : $($DRY_RUN && echo 'DRY RUN (simulation only)' || echo 'REAL DELETION')
Backup    : $($BACKUP && echo "YES → $BACKUP_DIR/${OE_USER}_*" || echo 'NO')
══════════════════════════════════════════════════════════════════

Actions performed:
EOF

    # ── Backup ──────────────────────────────────────────────────────────────
    if $BACKUP && ! $DRY_RUN; then
        print_section "Creating Backup"
        backup_instance "$OE_USER"
        # Never delete data whose backup did not succeed
        if $BACKUP_FAILED; then
            cat "$TEMP_REPORT"; rm -f "$TEMP_REPORT"
            print_error "Backup was incomplete — deletion aborted. Nothing was deleted."
        fi
    fi

    # ── Confirmation ────────────────────────────────────────────────────────
    if ! $FORCE && ! $DRY_RUN; then
        echo ""
        BOX_C="$RED"
        box_top
        box_title "WARNING - THIS ACTION IS IRREVERSIBLE"
        box_mid
        box_line "The following will be PERMANENTLY deleted:"
        box_line "  - Odoo source code and custom addons"
        box_line "  - Config file and systemd service"
        if $KEEP_DB; then
            box_line "  (PostgreSQL databases, filestore and SSL certificate are KEPT)"
        else
            box_line "  - PostgreSQL databases, role and filestore"
            box_line "  - SSL certificate, unless another site uses it"
        fi
        box_line "  - Nginx config and static cache"
        box_line "  - Log files and manifest JSON files"
        box_bottom
        BOX_C="$ACCENT"
        echo ""
        read -rp "  Type the instance name '${OE_USER}' to confirm: " CONFIRM
        if [ "$CONFIRM" != "$OE_USER" ]; then
            print_error "Confirmation did not match. Aborting."
        fi
        echo ""
    fi

    # ── Execute deletion ────────────────────────────────────────────────────
    print_section "Running Deletion Steps"

    print_step "Stopping service..."
    step_stop_service

    print_step "Removing service and config files..."
    step_remove_service_files

    print_step "Removing logrotate config..."
    step_remove_logrotate

    print_step "Removing system user and directories..."
    step_remove_user_and_dirs

    print_step "Removing PostgreSQL database and user..."
    step_remove_postgresql

    print_step "Removing Nginx configuration..."
    step_remove_nginx

    print_step "Removing Nginx static cache..."
    step_remove_nginx_cache

    print_step "Removing manifest JSON files..."
    step_remove_manifests

    print_step "Cleaning up shared Nginx config..."
    step_cleanup_shared_nginx_conf

    if ! $DRY_RUN && is_partial_install "$OE_USER"; then
        rm -f "$(partial_marker "$OE_USER")"
        report "✓ Unfinished-installation marker removed"
    fi

    # ── Finalize ────────────────────────────────────────────────────────────
    echo "" >> "$TEMP_REPORT"
    if $DRY_RUN; then
        echo "Result: DRY RUN complete — no changes were made." >> "$TEMP_REPORT"
    else
        echo "Result: Instance deleted successfully." >> "$TEMP_REPORT"
        # Append to master log
        echo "$(date '+%Y-%m-%d %H:%M:%S')  DELETED instance='$OE_USER'  dry_run=false  backup=$BACKUP" \
            >> "$LOG_FILE"
    fi

    # ── Final Report ────────────────────────────────────────────────────────
    echo ""
    box_top
    if $DRY_RUN; then
        box_title "DRY RUN COMPLETE - no changes made" "🔍"
    else
        box_title "Deletion Complete" "✅"
    fi
    box_bottom
    echo ""
    cat "$TEMP_REPORT"
    echo ""

    if ! $DRY_RUN; then
        print_info "Instance '$OE_USER' has been completely and permanently deleted."
        print_info "Deletion log: $LOG_FILE"
    else
        print_info "Simulation complete. No changes were made to the system."
    fi

    rm -f "$TEMP_REPORT"
}

main "$@"

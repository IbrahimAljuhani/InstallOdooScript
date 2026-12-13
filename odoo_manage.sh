#!/bin/bash
################################################################################
# Odoo Instance Manager
# Author: Ibrahim Aljuhani
# Version: 3.1.1
# Companion of install_odoo.sh / delete_odoo.sh (instances created by them)
# Modes: interactive numbered menu (no arguments) | direct commands (cron/CI)
################################################################################
set -euo pipefail

TOOL_VERSION="3.1.1"

# ─────────────────────────────────────────────────────────────────────────────
#  Colors & output helpers
# ─────────────────────────────────────────────────────────────────────────────
# Odoo theme: purple accent, teal for success, grey labels.
# Off when the output is not a terminal (| tee, cron, systemd timers) or when
# NO_COLOR is set (https://no-color.org), so logs stay free of escape codes.
if [[ -t 1 && -z "${NO_COLOR:-}" && "${TERM:-dumb}" != "dumb" ]]; then
    _ncol=$(tput colors 2>/dev/null || true); [[ "$_ncol" =~ ^[0-9]+$ ]] || _ncol=8
    if (( _ncol >= 256 )); then
        ACCENT='\033[38;5;133m'; GREEN='\033[38;5;37m'; LABEL='\033[38;5;247m'
    else
        ACCENT='\033[0;35m';     GREEN='\033[0;36m';    LABEL='\033[2m'
    fi
    YELLOW='\033[1;33m'; RED='\033[0;31m'; BOLD='\033[1m'; DIM='\033[2m'; NC='\033[0m'
else
    ACCENT=''; GREEN=''; LABEL=''; YELLOW=''; RED=''; BOLD=''; DIM=''; NC=''
fi
CYAN="$ACCENT"; BLUE="$ACCENT"; PURPLE="$ACCENT"

print_info()     { echo -e "${GREEN}[✔ DONE ]${NC} $1"; }
print_warn()     { echo -e "${YELLOW}[⚠ WARN ]${NC} $1"; }
print_error()    { echo -e "${RED}[✖ ERROR]${NC} $1" >&2; exit 1; }
print_step()     { echo -e "${CYAN}[  ==>  ]${NC} $1"; }
print_security() { echo -e "${PURPLE}[🔒 SEC  ]${NC} $1"; }

print_divider() { echo -e "${BLUE}──────────────────────────────────────────────────────────────────${NC}"; }
print_section() { echo ""; echo -e "${BOLD}${CYAN}▶ $1${NC}"; print_divider; }

# Health/report rows
row_ok()   { printf "  ${GREEN}✅${NC} %-24s %s\n" "$1" "$2"; }
row_warn() { printf "  ${YELLOW}⚠️ ${NC} %-24s %s\n" "$1" "$2"; }
row_bad()  { printf "  ${RED}❌${NC} %-24s %s\n" "$1" "$2"; }
row_info() { printf "  ${CYAN}• ${NC} %-24s %s\n" "$1" "$2"; }

# ─────────────────────────────────────────────────────────────────────────────
#  Paths (shared with install_odoo.sh / delete_odoo.sh)
# ─────────────────────────────────────────────────────────────────────────────
SELF_PATH="$(readlink -f "${BASH_SOURCE[0]}")"
SCRIPT_DIR="$(dirname "$SELF_PATH")"
MANIFEST_DIR="/root/odoo-installs"
SECRETS_FILE="/root/odoo-secrets.txt"
BACKUP_ROOT="/root/odoo-backups"          # delete_odoo.sh uses <instance>_<ts>/ here
LOG_FILE="/var/log/odoo-manage.log"
TOOL_LIB_DIR="/usr/local/lib/odoo-manage"
TOOL_BIN="/usr/local/sbin/odoo-manage"

INTERACTIVE=false
CUR=""                                     # selected instance (menu mode)

# ─────────────────────────────────────────────────────────────────────────────
#  Generic helpers
# ─────────────────────────────────────────────────────────────────────────────
log_action() {
    [ -f "$LOG_FILE" ] || install -m 600 /dev/null "$LOG_FILE"
    echo "$(date '+%Y-%m-%d %H:%M:%S')  [$1]  $2" >> "$LOG_FILE"
}

pause() { echo ""; read -rp "  Press Enter to continue..." _ || true; }

ask_yes_no() {   # ask_yes_no "question" default(y|n)
    local q="$1" def="${2:-n}" ans hint="y/N"
    [[ "$def" == "y" ]] && hint="Y/n"
    read -rp "  $q ($hint): " ans || ans=""
    ans=$(echo "${ans:-$def}" | tr '[:upper:]' '[:lower:]')
    [[ "$ans" =~ ^(y|yes)$ ]]
}

confirm_typed() {  # confirm_typed "<word>" "<what>"
    local word="$1" what="$2" typed
    echo -e "  ${RED}This will $what.${NC}"
    read -rp "  Type '$word' to confirm: " typed || typed=""
    [[ "$typed" == "$word" ]] || { print_warn "Confirmation did not match — cancelled."; return 1; }
}

gen_password() {
    local p
    p=$(openssl rand -base64 48 | tr -dc 'a-zA-Z0-9' | head -c 20 || true)
    [[ ${#p} -ge 16 ]] || print_error "Could not generate a secure password (openssl)."
    echo "$p"
}

human_size() { numfmt --to=iec --suffix=B "${1:-0}" 2>/dev/null || echo "${1:-0}B"; }

# Run an action in a subshell so a failure (print_error → exit) returns to the
# menu instead of closing the tool. errexit is re-enabled INSIDE the subshell:
# a subshell used in "if"/"||" would silently ignore set -e. Never call
# run_action itself as an if/|| condition; read LAST_RC afterwards instead.
LAST_RC=0
run_action() {
    set +e
    ( set -e; "$@" )
    LAST_RC=$?
    set -e
    [[ $LAST_RC -eq 0 ]] || print_warn "Action did not complete (exit code $LAST_RC)."
    return 0
}

# ─────────────────────────────────────────────────────────────────────────────
#  PostgreSQL helpers
# ─────────────────────────────────────────────────────────────────────────────
pg_lit()   { local s="${1//\'/\'\'}"; printf "'%s'" "$s"; }
pg_ident() { local s="${1//\"/\"\"}"; printf '"%s"' "$s"; }
# NOTICEs (e.g. "does not exist, skipping") are hidden; warnings and errors still show.
psql_pg()  { sudo -u postgres env PGOPTIONS='-c client_min_messages=warning' psql -d postgres -v ON_ERROR_STOP=1 -tAc "$1"; }

db_exists() { [[ "$(psql_pg "SELECT 1 FROM pg_database WHERE datname = $(pg_lit "$1")" 2>/dev/null)" == "1" ]]; }

db_owner() { psql_pg "SELECT r.rolname FROM pg_database d JOIN pg_roles r ON d.datdba = r.oid WHERE d.datname = $(pg_lit "$1")" 2>/dev/null || true; }

# Odoo databases get any name from the web UI: an instance owns every
# database owned by its PostgreSQL role (same rule as delete_odoo.sh).
list_instance_dbs() {
    psql_pg "SELECT d.datname FROM pg_database d JOIN pg_roles r ON d.datdba = r.oid
             WHERE r.rolname = $(pg_lit "$1") AND NOT d.datistemplate ORDER BY d.datname" 2>/dev/null || true
}

db_size_bytes() { psql_pg "SELECT pg_database_size($(pg_lit "$1"))" 2>/dev/null || echo 0; }

valid_db_name() { [[ "$1" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]{0,62}$ ]]; }

# ─────────────────────────────────────────────────────────────────────────────
#  Instance helpers
# ─────────────────────────────────────────────────────────────────────────────
# A name equal to a top-level system directory is never an instance (its home
# /<name> would be that directory) — same list as install_odoo.sh.
RESERVED_NAMES="bin boot cdrom dev etc home lib lib32 lib64 libx32 lost+found media mnt
opt proc root run sbin snap srv swap sys tmp usr var"
is_reserved_name() {
    local n
    for n in $RESERVED_NAMES; do [[ "$1" == "$n" ]] && return 0; done
    return 1
}

is_odoo_instance() {
    local u="$1"
    ! is_reserved_name "$u"                          &&
    [ -f "/etc/${u}-server.conf" ]                   &&
    [ -f "/etc/systemd/system/${u}-server.service" ] &&
    [ -d "/$u/${u}-server" ]                         &&
    [ -f "/$u/${u}-server/odoo-bin" ]
}

detect_instances() {
    local u
    while IFS= read -r u; do
        [[ "$u" =~ ^[a-z][a-z0-9_-]*$ ]] && id -u "$u" &>/dev/null && is_odoo_instance "$u" && echo "$u"
    done < <(cut -d: -f1 /etc/passwd | sort)
    return 0
}

require_instance() {
    [[ -n "${1:-}" ]] || print_error "Missing --instance <name>."
    is_odoo_instance "$1" || print_error "'$1' is not an Odoo instance created by install_odoo.sh."
}

conf_file() { echo "/etc/${1}-server.conf"; }

conf_get() {   # conf_get <instance> <key>
    sed -nE "s/^${2}[[:space:]]*=[[:space:]]*//p" "$(conf_file "$1")" 2>/dev/null | tail -n 1 | sed -E 's/[[:space:]]+$//'
}

# Rewrite in place with cat > file (keeps owner, group and mode 640).
conf_set() {   # conf_set <instance> <key> <value>
    local f tmp
    f=$(conf_file "$1"); tmp=$(mktemp)
    cp -p "$f" "${f}.bak"; chmod 600 "${f}.bak"
    # Values go through ENVIRON, not awk -v: -v interprets backslashes, which
    # broke regex values such as dbfilter = ^shop\.example$ .
    CONF_K="$2" CONF_V="$3" awk '
        BEGIN { k = ENVIRON["CONF_K"]; v = ENVIRON["CONF_V"]; done = 0 }
        $0 ~ "^" k "[ \t]*=" { if (!done) { printf "%-18s = %s\n", k, v; done = 1 }; next }
        { print }
        END { if (!done) printf "%-18s = %s\n", k, v }' "$f" > "$tmp"
    cat "$tmp" > "$f"; rm -f "$tmp"
}

conf_unset() {  # conf_unset <instance> <key>
    local f tmp
    f=$(conf_file "$1"); tmp=$(mktemp)
    cp -p "$f" "${f}.bak"; chmod 600 "${f}.bak"
    CONF_K="$2" awk 'BEGIN { k = ENVIRON["CONF_K"] } $0 !~ "^" k "[ \t]*=" { print }' "$f" > "$tmp"
    cat "$tmp" > "$f"; rm -f "$tmp"
}

inst_version() {
    local u="$1" m v=""
    m=$(ls -1t "$MANIFEST_DIR/${u}_"*_manifest.json 2>/dev/null | head -n 1 || true)
    [[ -n "$m" ]] && v=$(sed -nE 's/.*"odoo_version":[[:space:]]*"([0-9]+\.[0-9]+)".*/\1/p' "$m" | head -n 1)
    if [[ -z "$v" && -f "/$u/${u}-server/odoo/release.py" ]]; then
        v=$(grep -E '^version_info' "/$u/${u}-server/odoo/release.py" | grep -oE '[0-9]+' | head -n 2 | paste -sd. - || true)
    fi
    echo "${v:-?}"
}

inst_domain() {
    local site="/etc/nginx/sites-available/$1"
    [ -f "$site" ] || { echo ""; return 0; }
    grep -m1 -E '^[[:space:]]*server_name' "$site" | awk '{print $2}' | tr -d ';' || true
}

inst_cert() {   # path of the real (Let's Encrypt) certificate used by the instance
    # Every site has a 443 block with the installer's self-signed placeholder
    # (/etc/nginx/ssl/dummy.crt) until certbot replaces it — that is not SSL.
    local site="/etc/nginx/sites-available/$1" c
    [ -f "$site" ] || return 0
    c=$(grep -m1 -E '^[[:space:]]*ssl_certificate[[:space:]]' "$site" | awk '{print $2}' | tr -d ';' || true)
    [[ "$c" == /etc/nginx/ssl/dummy.crt ]] && c=""
    echo "$c"
}

filestore_root() { echo "/$1/.local/share/Odoo/filestore"; }

odoo_bin() {    # odoo_bin <instance> <args…>   (runs as the instance user)
    local u="$1"; shift
    sudo -u "$u" "/$u/venv/bin/python" "/$u/${u}-server/odoo-bin" "$@"
}

has_queue_job() { [[ "$(conf_get "$1" server_wide_modules)" == *queue_job* ]]; }

svc_active() { systemctl is-active --quiet "${1}-server"; }

wait_active() {
    local i
    for i in $(seq 1 20); do
        sleep 3
        svc_active "$1" && return 0
    done
    return 1
}

http_code() {
    local port
    port=$(conf_get "$1" http_port)
    curl -s -o /dev/null -m 10 -w '%{http_code}' "http://127.0.0.1:${port}/web/login" 2>/dev/null || echo "000"
}

service_start() {
    print_step "Starting ${1}-server..."
    systemctl start "${1}-server"
    wait_active "$1" || print_error "Service did not become active in 60 s — check: sudo tail -n 50 $(conf_get "$1" logfile)"
    print_info "Service ${1}-server is running."
}

service_stop() {
    print_step "Stopping ${1}-server..."
    systemctl stop "${1}-server"
    print_info "Service ${1}-server stopped."
}

service_restart() {
    print_step "Restarting ${1}-server..."
    systemctl restart "${1}-server"
    wait_active "$1" || print_error "Service did not become active in 60 s — check: sudo tail -n 50 $(conf_get "$1" logfile)"
    print_info "Service ${1}-server is running."
}

find_delete_script() {
    local c
    for c in "$SCRIPT_DIR/delete_odoo.sh" "$TOOL_LIB_DIR/delete_odoo.sh"; do
        [ -f "$c" ] && { echo "$c"; return 0; }
    done
    return 1
}

# Copy the tool to a fixed path (needed by scheduled backups). install_odoo.sh
# does the same at the end of an installation.
install_tool_copy() {
    mkdir -p "$TOOL_LIB_DIR"
    if [[ "$SELF_PATH" != "$TOOL_LIB_DIR/odoo_manage.sh" ]]; then
        install -m 755 "$SELF_PATH" "$TOOL_LIB_DIR/odoo_manage.sh"
        [ -f "$SCRIPT_DIR/delete_odoo.sh" ] && install -m 755 "$SCRIPT_DIR/delete_odoo.sh" "$TOOL_LIB_DIR/delete_odoo.sh"
    fi
    ln -sf "$TOOL_LIB_DIR/odoo_manage.sh" "$TOOL_BIN"
}

# ═════════════════════════════════════════════════════════════════════════════
#  1) STATUS & HEALTH
# ═════════════════════════════════════════════════════════════════════════════
cmd_list() {
    local insts u st dom dbs
    mapfile -t insts < <(detect_instances)
    if [[ ${#insts[@]} -eq 0 ]]; then print_info "No Odoo instances found on this server."; return 0; fi
    echo ""
    printf "  ${BOLD}%-3s %-16s %-8s %-6s %-10s %-4s %s${NC}\n" "#" "Instance" "Version" "Port" "Status" "DBs" "Domain"
    local n=1
    for u in "${insts[@]}"; do
        if svc_active "$u"; then st="${GREEN}● active ${NC}"; else st="${RED}○ stopped${NC}"; fi
        dom=$(inst_domain "$u"); dbs=$(list_instance_dbs "$u" | grep -c . || true)
        printf "  %-3s %-16s %-8s %-6s ${st}  %-4s %s\n" "$n" "$u" "$(inst_version "$u")" "$(conf_get "$u" http_port)" "${dbs:-0}" "${dom:-—}"
        n=$((n + 1))
    done
    echo ""
}

cmd_health() {
    local u="$1" svc="${1}-server" port code since rss procs dbs total=0 db fs_bytes
    require_instance "$u"
    print_section "Health check — $u (Odoo $(inst_version "$u"))"
    port=$(conf_get "$u" http_port)

    # Service
    if svc_active "$u"; then
        since=$(systemctl show -p ActiveEnterTimestamp --value "$svc" 2>/dev/null || true)
        row_ok "Service" "active since ${since:-?}"
    else
        row_bad "Service" "$(systemctl is-active "$svc" 2>/dev/null || true)"
    fi
    if systemctl is-enabled --quiet "$svc" 2>/dev/null; then row_ok "Start on boot" "enabled"; else row_warn "Start on boot" "disabled"; fi

    # Port + HTTP
    if [[ -n "$(ss -tlnH "sport = :$port" 2>/dev/null)" ]]; then row_ok "HTTP port $port" "listening ($(conf_get "$u" http_interface))"
    else row_bad "HTTP port $port" "not listening"; fi
    code=$(http_code "$u")
    case "$code" in
        200|303) row_ok  "Web response" "HTTP $code" ;;
        000)     row_bad "Web response" "no response" ;;
        *)       row_warn "Web response" "HTTP $code" ;;
    esac

    # Resources
    local psout
    psout=$(ps -u "$u" -o rss= 2>/dev/null || true)
    rss=$(awk '{s += $1} END {print s + 0}' <<< "$psout")
    procs=$(grep -c . <<< "$psout" || true)
    row_info "Memory (Odoo)" "$((rss / 1024)) MB in ${procs:-0} process(es), workers = $(conf_get "$u" workers)"
    local mem_total mem_avail
    mem_total=$(awk '/^MemTotal:/ {print $2}' /proc/meminfo)
    mem_avail=$(awk '/^MemAvailable:/ {print $2}' /proc/meminfo)
    if (( mem_avail * 10 < mem_total )); then row_warn "Server RAM" "only $((mem_avail / 1024)) MB available of $((mem_total / 1024)) MB"
    else row_ok "Server RAM" "$((mem_avail / 1024)) MB available of $((mem_total / 1024)) MB"; fi
    local use
    use=$(df -P / | awk 'NR == 2 {gsub("%", "", $5); print $5}')
    if   (( use >= 90 )); then row_bad  "Disk (/)" "${use}% used"
    elif (( use >= 80 )); then row_warn "Disk (/)" "${use}% used"
    else row_ok "Disk (/)" "${use}% used"; fi

    # Databases + filestore
    dbs=$(list_instance_dbs "$u")
    if [[ -z "$dbs" ]]; then
        row_warn "Databases" "none yet — create one: menu 3 → 2"
    else
        while IFS= read -r db; do [[ -n "$db" ]] && total=$((total + $(db_size_bytes "$db"))); done <<< "$dbs"
        row_info "Databases" "$(grep -c . <<< "$dbs") ($(human_size "$total")): $(paste -sd, - <<< "$dbs" | sed 's/,/, /g')"
    fi
    if [ -d "$(filestore_root "$u")" ]; then
        fs_bytes=$(du -sb "$(filestore_root "$u")" 2>/dev/null | awk '{print $1}')
        row_info "Filestore" "$(human_size "${fs_bytes:-0}")"
    fi

    # SSL
    local cert end days
    cert=$(inst_cert "$u")
    if [[ -n "$cert" && -f "$cert" ]]; then
        end=$(openssl x509 -enddate -noout -in "$cert" 2>/dev/null | cut -d= -f2)
        days=$(( ( $(date -d "$end" +%s) - $(date +%s) ) / 86400 ))
        if   (( days > 14 )); then row_ok   "SSL certificate" "valid, $days days left"
        elif (( days > 0 ));  then row_warn "SSL certificate" "expires in $days days — check: certbot renew --dry-run"
        else row_bad "SSL certificate" "EXPIRED"; fi
    elif [ -f "/etc/nginx/sites-available/$u" ]; then
        row_info "SSL certificate" "none (HTTP only)"
    fi

    # Backups
    local newest age
    newest=$(find "$BACKUP_ROOT/$u" -mindepth 3 -maxdepth 3 -name info.txt -printf '%T@\n' 2>/dev/null | sort -n | tail -n 1 || true)
    if [[ -n "$newest" ]]; then
        age=$(( ( $(date +%s) - ${newest%.*} ) / 86400 ))
        if   (( age <= 1 )); then row_ok   "Last backup" "$age day(s) ago"
        elif (( age <= 7 )); then row_warn "Last backup" "$age days ago"
        else row_bad "Last backup" "$age days ago"; fi
    else
        row_warn "Last backup" "no backups yet — menu 4"
    fi
    if systemctl is-active --quiet "odoo-backup-${u}.timer" 2>/dev/null; then
        row_ok "Automatic backups" "scheduled ($(systemctl show -p NextElapseUSecRealtime --value "odoo-backup-${u}.timer" 2>/dev/null | sed 's/^$/next run pending/'))"
    else
        row_warn "Automatic backups" "not scheduled"
    fi

    # Log errors
    local lf errs
    lf=$(conf_get "$u" logfile)
    if [[ -n "$lf" && -f "$lf" ]]; then
        errs=$(tail -n 2000 "$lf" | grep -cE ' (ERROR|CRITICAL) ' || true)
        [[ "$errs" =~ ^[0-9]+$ ]] || errs=0
        if (( errs == 0 )); then row_ok "Recent log errors" "none in the last 2000 lines"
        else
            row_warn "Recent log errors" "$errs in the last 2000 lines (latest below)"
            tail -n 2000 "$lf" | grep -E ' (ERROR|CRITICAL) ' | tail -n 3 | cut -c1-160 | sed 's/^/        /'
        fi
    fi
    echo ""
}

# ═════════════════════════════════════════════════════════════════════════════
#  3) DATABASES
# ═════════════════════════════════════════════════════════════════════════════
cmd_db_list() {
    local u="$1" dbs db fs
    require_instance "$u"
    dbs=$(list_instance_dbs "$u")
    print_section "Databases — $u"
    if [[ -z "$dbs" ]]; then print_info "No databases yet."; return 0; fi
    printf "  ${BOLD}%-28s %-12s %s${NC}\n" "Database" "DB size" "Filestore"
    while IFS= read -r db; do
        [[ -z "$db" ]] && continue
        fs="—"
        [ -d "$(filestore_root "$u")/$db" ] && fs=$(du -sh "$(filestore_root "$u")/$db" 2>/dev/null | awk '{print $1}')
        printf "  %-28s %-12s %s\n" "$db" "$(human_size "$(db_size_bytes "$db")")" "$fs"
    done <<< "$dbs"
    echo ""
}

# cmd_create_db <instance> <db> [admin_login]
cmd_create_db() {
    local u="$1" db="$2" login="${3:-admin}" ver major modules="base" was_active=false pw
    require_instance "$u"
    valid_db_name "$db" || print_error "Invalid database name '$db' (letters, digits, _ . - ; must start with a letter or digit)."
    [[ "$login" =~ ^[A-Za-z0-9@._+-]+$ ]] || print_error "Invalid admin login '$login'."
    db_exists "$db" && print_error "A database named '$db' already exists on this server."

    ver=$(inst_version "$u"); major=${ver%%.*}
    has_queue_job "$u" && modules="base,queue_job"
    local extra=()
    # Odoo 17/18 load demo data by default; 19+ does not.
    [[ "$major" =~ ^[0-9]+$ ]] && (( major < 19 )) && extra+=(--without-demo=all)

    print_section "Create database '$db' on $u (Odoo $ver)"
    # The running service polls every database (cron); stop it while the new
    # one is initialised, and use --no-http so the instance port is not needed.
    if svc_active "$u"; then was_active=true; service_stop "$u"; fi

    print_step "Initialising '$db' with modules: $modules (this takes 1–3 minutes)..."
    if ! odoo_bin "$u" -c "$(conf_file "$u")" -d "$db" -i "$modules" "${extra[@]}" \
            --stop-after-init --workers 0 --no-http --log-level=warn; then
        $was_active && systemctl start "${u}-server" || true
        print_error "Database creation failed — see $(conf_get "$u" logfile)"
    fi

    # A database created from the command line has admin / admin — replace it.
    local out
    pw=$(gen_password)
    print_step "Setting a random password for the administrator..."
    out=$(odoo_bin "$u" shell -c "$(conf_file "$u")" -d "$db" --no-http --log-level=warn 2>&1 <<EOF || true
admin = env.ref('base.user_admin')
admin.write({'login': '${login}', 'password': '${pw}'})
env.cr.commit()
print('ODOO_MANAGE_PWD_OK')
EOF
)
    if ! grep -q 'ODOO_MANAGE_PWD_OK' <<< "$out"; then
        $was_active && systemctl start "${u}-server" || true
        echo "$out" | tail -n 10
        print_error "Database '$db' was created but its admin password could NOT be changed (still admin/admin) — change it right after the first login."
    fi
    echo "$(date '+%Y-%m-%d %H:%M:%S')  instance='$u'  database='$db'  admin_login='$login'  admin_password='$pw'" >> "$SECRETS_FILE"
    chmod 600 "$SECRETS_FILE"

    $was_active && service_start "$u"
    log_action "$u" "create-db db=$db modules=$modules"

    echo ""
    echo -e "${GREEN}  Database '$db' created.${NC}"
    echo "    Admin login    : $login"
    echo -e "    Admin password : ${BOLD}${RED}$pw${NC}   (also saved in $SECRETS_FILE)"
    local dom; dom=$(inst_domain "$u")
    if [[ -n "$dom" ]]; then
        local scheme="http"; [[ -n "$(inst_cert "$u")" ]] && scheme="https"
        echo "    Open           : $scheme://$dom/web/login?db=$db"
    else echo "    Open           : http://$(hostname -I | awk '{print $1}'):$(conf_get "$u" http_port)/web/login?db=$db"; fi
    echo -e "  ${YELLOW}Change the password after the first login and clear this screen.${NC}"
}

# ═════════════════════════════════════════════════════════════════════════════
#  4) BACKUP & RESTORE
#  Layout: /root/odoo-backups/<instance>/<db>/<YYYYmmdd_HHMMSS>/
#            dump.pgc          pg_dump -Fc (restore with pg_restore)
#            filestore.tar.gz  attachments of that database
#            info.txt          metadata (Odoo version, checksums)
# ═════════════════════════════════════════════════════════════════════════════
info_get() { sed -nE "s/^${2}=//p" "$1/info.txt" 2>/dev/null | head -n 1; }

# backup_one_db <instance> <db>  → prints the backup directory on success
backup_one_db() {
    local u="$1" db="$2" ts dir fs need avail dsize fsize=0
    ts=$(date +%Y%m%d_%H%M%S)
    dir="$BACKUP_ROOT/$u/${db//[^A-Za-z0-9._-]/_}/$ts"
    fs="$(filestore_root "$u")/$db"

    # Free-space guard: never fill the disk that also holds PostgreSQL.
    dsize=$(db_size_bytes "$db")
    [ -d "$fs" ] && fsize=$(du -sb "$fs" 2>/dev/null | awk '{print $1}')
    need=$(( dsize + ${fsize:-0} ))
    mkdir -p "$BACKUP_ROOT"; chmod 700 "$BACKUP_ROOT"
    avail=$(df -P -B1 "$BACKUP_ROOT" | awk 'NR == 2 {print $4}')
    if (( avail < need )); then
        print_warn "Free space $(human_size "$avail") < database + filestore size $(human_size "$need")."
        if $INTERACTIVE; then ask_yes_no "Continue anyway (compressed backup may still fit)?" n || return 1
        else print_warn "Skipping '$db' (non-interactive)."; return 1; fi
    fi

    mkdir -p "$dir"; chmod 700 "$BACKUP_ROOT/$u" "$(dirname "$dir")" "$dir"
    print_step "Dumping database '$db' ($(human_size "$dsize"))..."
    if ! sudo -u postgres pg_dump -Fc "$db" > "$dir/dump.pgc"; then
        rm -rf "$dir"; print_warn "pg_dump failed for '$db'."; return 1
    fi
    if [ -d "$fs" ]; then
        print_step "Archiving filestore ($(human_size "${fsize:-0}"))..."
        if ! tar -czf "$dir/filestore.tar.gz" -C "$(filestore_root "$u")" "$db"; then
            rm -rf "$dir"; print_warn "Filestore archive failed for '$db'."; return 1
        fi
    fi
    {
        echo "instance=$u"
        echo "database=$db"
        echo "odoo_version=$(inst_version "$u")"
        echo "created=$(date -Iseconds)"
        echo "tool_version=$TOOL_VERSION"
        echo "dump_sha256=$(sha256sum "$dir/dump.pgc" | awk '{print $1}')"
        if [ -f "$dir/filestore.tar.gz" ]; then echo "filestore_sha256=$(sha256sum "$dir/filestore.tar.gz" | awk '{print $1}')"
        else echo "filestore_sha256=none"; fi
    } > "$dir/info.txt"
    find "$dir" -type f -exec chmod 600 {} +
    print_info "Backup of '$db' → $dir ($(du -sh "$dir" | awk '{print $1}'))"
    log_action "$u" "backup db=$db dir=$dir"
    return 0
}

# Keep the newest <keep> backups of one database.
rotate_backups() {
    local u="$1" db="$2" keep="$3" d old
    d="$BACKUP_ROOT/$u/${db//[^A-Za-z0-9._-]/_}"
    [ -d "$d" ] || return 0
    while IFS= read -r old; do
        [[ -z "$old" ]] && continue
        rm -rf "${d:?}/$old"
        print_info "Removed old backup: $d/$old"
    done < <(find "$d" -mindepth 1 -maxdepth 1 -type d -regextype posix-extended \
                 -regex '.*/[0-9]{8}_[0-9]{6}' -printf '%f\n' | sort -r | tail -n +$((keep + 1)))
}

# cmd_backup <instance> <db|--all> [keep]
cmd_backup() {
    local u="$1" target="$2" keep="${3:-0}" dbs db failed=0
    require_instance "$u"
    [[ "$keep" =~ ^[0-9]+$ ]] || print_error "--keep must be a number."
    if [[ "$target" == "--all" ]]; then dbs=$(list_instance_dbs "$u")
    else
        [[ "$(db_owner "$target")" == "$u" ]] || print_error "Database '$target' does not belong to instance '$u'."
        dbs="$target"
    fi
    [[ -n "$dbs" ]] || { print_warn "Instance '$u' has no databases — nothing to back up."; return 0; }
    print_section "Backup — $u"
    while IFS= read -r db; do
        [[ -z "$db" ]] && continue
        if backup_one_db "$u" "$db"; then
            (( keep > 0 )) && rotate_backups "$u" "$db" "$keep"
        else
            failed=$((failed + 1))
        fi
    done <<< "$dbs"
    (( failed == 0 )) || print_error "$failed database backup(s) failed."
}

# Fill BK_LIST with backup directories (newest first). Scope: one instance or all.
collect_backups() {
    local scope="$1"
    local base="$BACKUP_ROOT/$scope"
    [[ "$scope" == "*" ]] && base="$BACKUP_ROOT"
    mapfile -t BK_LIST < <(find "$base" -mindepth 3 -maxdepth 4 -name info.txt -printf '%T@ %h\n' 2>/dev/null \
                            | sort -rn | awk '{print $2}' | while read -r d; do
                                  [[ "$d" =~ /[0-9]{8}_[0-9]{6}$ ]] && echo "$d"; done)
}

print_backup_table() {
    local i=1 d
    printf "  ${BOLD}%-4s %-14s %-22s %-8s %-20s %s${NC}\n" "#" "Instance" "Database" "Odoo" "Created" "Size"
    for d in "${BK_LIST[@]}"; do
        printf "  %-4s %-14s %-22s %-8s %-20s %s\n" "$i" "$(info_get "$d" instance)" "$(info_get "$d" database)" \
            "$(info_get "$d" odoo_version)" "$(basename "$d" | sed -E 's/^(....)(..)(..)_(..)(..)(..)$/\1-\2-\3 \4:\5:\6/')" \
            "$(du -sh "$d" 2>/dev/null | awk '{print $1}')"
        i=$((i + 1))
    done
}

cmd_backups_list() {
    local u="$1"
    collect_backups "$u"
    print_section "Backups — $u ($BACKUP_ROOT/$u)"
    if [[ ${#BK_LIST[@]} -eq 0 ]]; then print_info "No backups yet."; return 0; fi
    print_backup_table
    echo ""
}

# cmd_restore <instance> <backup_dir> <target_db> <overwrite:true|false> <neutralize:true|false> <assume_yes>
cmd_restore() {
    local u="$1" bdir="$2" target="$3" overwrite="$4" neutralize="$5" yes="${6:-false}"
    local src_db src_ver ver was_active=false sum fs_dest tmp out rc
    require_instance "$u"
    bdir="${bdir%/}"
    [ -f "$bdir/dump.pgc" ] && [ -f "$bdir/info.txt" ] || print_error "Not a backup created by odoo-manage: $bdir"
    valid_db_name "$target" || print_error "Invalid database name '$target'."

    src_db=$(info_get "$bdir" database); src_ver=$(info_get "$bdir" odoo_version); ver=$(inst_version "$u")
    # A database from another Odoo major version cannot run on this code base.
    [[ "${src_ver%%.*}" == "${ver%%.*}" ]] || print_error "Backup is Odoo $src_ver, instance '$u' runs Odoo $ver — restore refused (a migration is required)."

    print_step "Verifying backup checksums..."
    sum=$(sha256sum "$bdir/dump.pgc" | awk '{print $1}')
    [[ "$sum" == "$(info_get "$bdir" dump_sha256)" ]] || print_error "dump.pgc checksum mismatch — backup is corrupted."
    if [ -f "$bdir/filestore.tar.gz" ]; then
        sum=$(sha256sum "$bdir/filestore.tar.gz" | awk '{print $1}')
        [[ "$sum" == "$(info_get "$bdir" filestore_sha256)" ]] || print_error "filestore.tar.gz checksum mismatch — backup is corrupted."
    fi
    print_info "Backup verified (Odoo $src_ver, database '$src_db')."

    if db_exists "$target"; then
        $overwrite || print_error "Database '$target' already exists (choose another name or overwrite)."
        [[ "$(db_owner "$target")" == "$u" ]] || print_error "Database '$target' belongs to another instance — refused."
        if ! $yes; then confirm_typed "$target" "REPLACE database '$target' of '$u' with the backup" || return 1; fi
    else
        overwrite=false
    fi

    print_section "Restore '$src_db' → '$target' on $u"
    # Overwrite: the backup is restored into a temporary database first and
    # verified; the current database is replaced only after that succeeds, so
    # a failed restore (disk full, bad dump) never destroys the original.
    local work="$target" old_db="" errs
    if $overwrite; then
        if svc_active "$u"; then was_active=true; service_stop "$u"; fi
        work="${target:0:40}_restore_$$"
        old_db="${target:0:40}_old_$$"
        psql_pg "DROP DATABASE IF EXISTS $(pg_ident "$work") WITH (FORCE)" >/dev/null
    fi

    print_step "Creating database '$work'..."
    psql_pg "CREATE DATABASE $(pg_ident "$work") OWNER $(pg_ident "$u") ENCODING 'UTF8' LC_COLLATE 'C' TEMPLATE template0" >/dev/null

    print_step "Restoring data (pg_restore)..."
    # Backups are root-only (700/600): root opens the file and streams it on
    # stdin — the postgres user must not need read access to /root.
    set +e
    out=$(sudo -u postgres pg_restore --no-owner --no-privileges --role="$u" -d "$work" < "$bdir/dump.pgc" 2>&1)
    rc=$?
    set -e
    # pg_restore exits 1 even on harmless errors (COMMENT ON EXTENSION needs the
    # extension owner). Any OTHER error — disk full, corrupt data — is a failure,
    # and Odoo's own registry table must be present.
    errs=$(grep -E '^pg_restore: error:' <<< "$out" | grep -viE 'extension' || true)
    if [[ -n "$errs" ]] || \
       [[ -z "$(sudo -u postgres psql -d "$work" -tAc "SELECT latest_version FROM ir_module_module WHERE name = 'base'" 2>/dev/null)" ]]; then
        echo "$out" | grep -E 'error|ERROR' | tail -n 15
        # WITH (FORCE): a running instance's cron thread connects to every
        # database of its role within seconds — a plain DROP then fails with
        # "being accessed by other users" and leaves an empty database behind.
        local cleanup="incomplete database '$work' removed again"
        psql_pg "DROP DATABASE IF EXISTS $(pg_ident "$work") WITH (FORCE)" >/dev/null 2>&1 \
            || cleanup="could NOT remove the incomplete database '$work' — drop it manually"
        $overwrite && cleanup="$cleanup; '$target' was NOT changed"
        $was_active && systemctl start "${u}-server" || true
        print_error "Restore failed — $cleanup."
    fi
    (( rc == 0 )) || print_warn "pg_restore reported only harmless messages (data verified OK)."

    if $overwrite; then
        print_step "Replacing '$target' with the verified copy..."
        sudo -u postgres psql -d postgres -qtAc "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname IN ($(pg_lit "$target"), $(pg_lit "$work"))" >/dev/null || true
        psql_pg "ALTER DATABASE $(pg_ident "$target") RENAME TO $(pg_ident "$old_db")" >/dev/null \
            || { $was_active && systemctl start "${u}-server" || true
                 print_error "Could not rename the current '$target' — it is unchanged; the restored copy is in '$work'."; }
        if ! psql_pg "ALTER DATABASE $(pg_ident "$work") RENAME TO $(pg_ident "$target")" >/dev/null; then
            psql_pg "ALTER DATABASE $(pg_ident "$old_db") RENAME TO $(pg_ident "$target")" >/dev/null || true
            $was_active && systemctl start "${u}-server" || true
            print_error "Could not activate the restored copy — '$target' put back unchanged; the copy is in '$work'."
        fi
    fi

    # Filestore: extracted next to the destination (same disk — no /tmp space
    # needed, and the final move is an instant rename). An existing filestore
    # is kept aside until the new one is in place.
    fs_dest="$(filestore_root "$u")/$target"
    local fs_old=""
    if [ -f "$bdir/filestore.tar.gz" ]; then
        print_step "Restoring filestore..."
        mkdir -p "$(filestore_root "$u")"
        tmp=$(mktemp -d "$(filestore_root "$u")/.restore_XXXXXX")
        tar -xzf "$bdir/filestore.tar.gz" -C "$tmp"
        if [ -e "$fs_dest" ]; then fs_old="$(filestore_root "$u")/.old_${target}_$$"; mv "$fs_dest" "$fs_old"; fi
        if [ -d "$tmp/$src_db" ]; then mv "$tmp/$src_db" "$fs_dest"
        else mv "$(find "$tmp" -mindepth 1 -maxdepth 1 -type d | head -n 1)" "$fs_dest"; fi
        rm -rf "$tmp"
        [[ -z "$fs_old" ]] || rm -rf "$fs_old"
        chown -R "$u:$u" "/$u/.local"
        print_info "Filestore restored → $fs_dest"
    fi

    if [[ -n "$old_db" ]]; then
        psql_pg "DROP DATABASE IF EXISTS $(pg_ident "$old_db") WITH (FORCE)" >/dev/null 2>&1 \
            || print_warn "Previous version kept as database '$old_db' — drop it manually when no longer needed."
    fi

    # A copy under a new name must not share the original's identity
    # (database.uuid is used by Odoo services / IAP / mail gateways).
    if [[ "$target" != "$src_db" ]]; then
        sudo -u postgres psql -d "$target" -qtAc \
            "UPDATE ir_config_parameter SET value = gen_random_uuid()::text WHERE key IN ('database.uuid', 'database.secret')" >/dev/null
        print_info "New database.uuid generated (copy of '$src_db')."
    fi
    if $neutralize; then
        print_step "Neutralizing (outgoing mail, crons, payment providers disabled)..."
        odoo_bin "$u" neutralize -c "$(conf_file "$u")" -d "$target" --log-level=warn \
            && print_info "Database neutralized (safe test copy)." \
            || print_warn "Neutralize failed — disable outgoing mail servers manually before use."
    fi

    $was_active && service_start "$u"
    log_action "$u" "restore from=$bdir to=$target overwrite=$overwrite neutralize=$neutralize"
    print_info "Restore complete: database '$target' on instance '$u'."
}

# Automatic backups: systemd service + timer per instance.
cmd_schedule() {   # cmd_schedule <instance> <daily|weekly|off> [keep] [HH:MM]
    local u="$1" mode="$2" keep="${3:-7}" at="${4:-02:30}" unit="odoo-backup-$1" cal
    require_instance "$u"
    if [[ "$mode" == "off" ]]; then
        systemctl disable --now "${unit}.timer" >/dev/null 2>&1 || true
        rm -f "/etc/systemd/system/${unit}.timer" "/etc/systemd/system/${unit}.service"
        systemctl daemon-reload
        log_action "$u" "schedule off"
        print_info "Automatic backups disabled for '$u' (existing backups kept)."
        return 0
    fi
    [[ "$keep" =~ ^[0-9]+$ ]] && (( keep >= 1 )) || print_error "Keep must be a number ≥ 1."
    [[ "$at" =~ ^([01][0-9]|2[0-3]):[0-5][0-9]$ ]] || print_error "Time must be HH:MM (24h)."
    case "$mode" in
        daily)  cal="*-*-* ${at}:00" ;;
        weekly) cal="Sun *-*-* ${at}:00" ;;
        *)      print_error "Mode must be daily, weekly or off." ;;
    esac
    install_tool_copy
    cat > "/etc/systemd/system/${unit}.service" <<EOF
[Unit]
Description=Odoo backup: $u (all databases + filestore)
After=postgresql.service

[Service]
Type=oneshot
ExecStart=$TOOL_BIN backup --instance $u --all --keep $keep
Nice=10
IOSchedulingClass=idle
EOF
    cat > "/etc/systemd/system/${unit}.timer" <<EOF
[Unit]
Description=Odoo backup schedule: $u ($mode at $at)

[Timer]
OnCalendar=$cal
RandomizedDelaySec=600
Persistent=true

[Install]
WantedBy=timers.target
EOF
    systemctl daemon-reload
    systemctl enable --now "${unit}.timer" >/dev/null
    log_action "$u" "schedule $mode at=$at keep=$keep"
    print_info "Automatic backups: $mode at $at, keeping the newest $keep per database."
    print_info "Next run: $(systemctl show -p NextElapseUSecRealtime --value "${unit}.timer" 2>/dev/null || echo '?')"
    echo "    Last run log : sudo journalctl -u ${unit}.service -n 30"
}

# ═════════════════════════════════════════════════════════════════════════════
#  6) SECURITY
# ═════════════════════════════════════════════════════════════════════════════
cmd_security_report() {
    local u="$1" conf perm owner v iface site dom
    require_instance "$u"
    conf=$(conf_file "$u"); site="/etc/nginx/sites-available/$u"
    print_section "Security report — $u"

    perm=$(stat -c '%a' "$conf"); owner=$(stat -c '%U' "$conf")
    if [[ "$perm" == "640" || "$perm" == "600" ]] && [[ "$owner" == "$u" || "$owner" == "root" ]]; then row_ok "Config permissions" "$perm $owner"
    else row_bad "Config permissions" "$perm $owner (expected 640 $u)"; fi

    v=$(conf_get "$u" admin_passwd)
    if [[ -z "$v" || "$v" == "admin" ]]; then row_bad "Master password" "default / empty"
    elif [[ "$v" == \$pbkdf2* || ${#v} -ge 16 ]]; then row_ok "Master password" "set (strong)"
    else row_warn "Master password" "short — change it (menu 6 → 4)"; fi

    v=$(conf_get "$u" list_db | tr '[:upper:]' '[:lower:]')
    if [[ "$v" == "false" || "$v" == "0" ]]; then row_ok "Database manager" "disabled (list_db = False)"
    elif [ -f "$site" ] && grep -q 'web/database' "$site"; then row_ok "Database manager" "blocked by Nginx (list_db still on)"
    else row_bad "Database manager" "reachable — disable list_db (menu 6 → 2)"; fi

    v=$(conf_get "$u" dbfilter)
    if [[ -n "$v" ]]; then row_ok "Database filter" "$v"; else row_info "Database filter" "not set"; fi

    iface=$(conf_get "$u" http_interface)
    if [ -f "$site" ]; then
        if [[ "$iface" == "127.0.0.1" ]]; then row_ok "Odoo port exposure" "loopback only (behind Nginx)"
        else row_bad "Odoo port exposure" "$iface — Odoo port reachable around Nginx"; fi
        if grep -qE '^[[:space:]]*server_tokens[[:space:]]+off;' /etc/nginx/nginx.conf 2>/dev/null; then row_ok "Nginx version" "hidden"
        else row_warn "Nginx version" "exposed (server_tokens)"; fi
        dom=$(inst_domain "$u")
        if [[ -n "$(inst_cert "$u")" ]]; then row_ok "HTTPS" "enabled ($dom)"; else row_warn "HTTPS" "not enabled"; fi
    else
        row_warn "Odoo port exposure" "direct on $iface:$(conf_get "$u" http_port), no Nginx/TLS"
    fi

    if command -v ufw &>/dev/null && ufw status 2>/dev/null | grep -q "Status: active"; then
        local ust cf
        ust=$(ufw status 2>/dev/null)
        row_ok "Firewall (UFW)" "active"
        cf=$(grep -cE '^(80|443)/tcp( \(v6\))?[[:space:]]+ALLOW( IN)?[[:space:]]+[0-9a-fA-F:.]+/[0-9]+' <<< "$ust" || true)
        if [[ "$cf" =~ ^[0-9]+$ ]] && (( cf > 0 )); then
            row_ok "Cloudflare lock (server)" "80/443 limited to $cf source range rule(s)"
            if [ -f "$CF_REALIP_CONF" ]; then row_ok "Real visitor IP" "restored from Cloudflare (CF-Connecting-IP)"
            else row_warn "Real visitor IP" "Odoo sees Cloudflare IPs — run: sudo odoo-manage cf-refresh"; fi
        else row_info "Cloudflare lock (server)" "not used (80/443 open or closed)"; fi
    else
        row_bad "Firewall (UFW)" "inactive"
    fi
    echo ""
}

cmd_list_db() {   # cmd_list_db <instance> <on|off>
    local u="$1" mode="$2" n
    require_instance "$u"
    if [[ "$mode" == "off" ]]; then
        conf_set "$u" list_db False
        n=$(list_instance_dbs "$u" | grep -c . || true)
        if [[ "$n" =~ ^[0-9]+$ ]] && (( n > 1 )) && [[ -z "$(conf_get "$u" dbfilter)" ]]; then
            print_warn "$n databases and no dbfilter: users must open /web/login?db=<name> (or set dbfilter: menu 6 → 3)."
        fi
    else
        conf_unset "$u" list_db
    fi
    service_restart "$u"
    log_action "$u" "list_db $mode"
    print_security "Database manager is now $([[ "$mode" == off ]] && echo DISABLED || echo ENABLED) for '$u'."
}

cmd_dbfilter() {  # cmd_dbfilter <instance> <regex|--clear>
    local u="$1" val="$2"
    require_instance "$u"
    if [[ "$val" == "--clear" ]]; then conf_unset "$u" dbfilter
    else
        case "$val" in
            ''|*[[:space:]=\"\']*) print_error "dbfilter must be a regex without spaces, quotes or '='." ;;
        esac
        conf_set "$u" dbfilter "$val"
    fi
    service_restart "$u"
    log_action "$u" "dbfilter ${val}"
    print_security "dbfilter for '$u': $([[ "$val" == --clear ]] && echo 'removed' || echo "$val")"
}

cmd_master_password() {
    local u="$1" pw
    require_instance "$u"
    pw=$(gen_password)
    conf_set "$u" admin_passwd "$pw"
    echo "$(date '+%Y-%m-%d %H:%M:%S')  instance='$u'  master_password='$pw'  (changed by odoo-manage)" >> "$SECRETS_FILE"
    chmod 600 "$SECRETS_FILE"
    service_restart "$u"
    log_action "$u" "master password changed"
    echo ""
    echo -e "  New master password: ${BOLD}${RED}$pw${NC}"
    echo "  Saved in $SECRETS_FILE (root only). Clear this screen after copying it."
}

# Real visitor IP behind Cloudflare (same file as install_odoo.sh writes).
CF_REALIP_CONF="/etc/nginx/conf.d/cloudflare_realip.conf"
write_cf_realip_conf() {   # write_cf_realip_conf "<cidr list>"
    local tmp cidr old=""
    command -v nginx &>/dev/null || return 0
    tmp=$(mktemp)
    {
        echo "# Managed by InstallOdooScript (install_odoo.sh / odoo-manage cf-refresh)."
        echo "# Real visitor IP from Cloudflare — trusted only from Cloudflare's ranges."
        echo "real_ip_header CF-Connecting-IP;"
        for cidr in $1; do echo "set_real_ip_from $cidr;"; done
    } > "$tmp"
    if [ -f "$CF_REALIP_CONF" ] && cmp -s "$tmp" "$CF_REALIP_CONF"; then
        rm -f "$tmp"; print_info "Nginx real-IP config already up to date."; return 0
    fi
    [ -f "$CF_REALIP_CONF" ] && { old=$(mktemp); cp "$CF_REALIP_CONF" "$old"; }
    install -m 644 "$tmp" "$CF_REALIP_CONF"; rm -f "$tmp"
    if nginx -t >/dev/null 2>&1; then
        systemctl reload nginx
        print_security "Nginx real-IP config updated (visitor IP from CF-Connecting-IP)."
        [[ -z "$old" ]] || rm -f "$old"
    else
        if [[ -n "$old" ]]; then mv "$old" "$CF_REALIP_CONF"; else rm -f "$CF_REALIP_CONF"; fi
        print_warn "Nginx real-IP config failed the syntax test — previous state kept."
    fi
    return 0
}

# Server-wide: bring the Cloudflare-only 80/443 rules up to date.
cmd_cf_refresh() {   # cmd_cf_refresh <prune:true|false>
    local prune="$1" v4 v6 cidr port ust added=0 stale=() s
    command -v ufw &>/dev/null || print_error "UFW is not installed."
    print_section "Cloudflare IP ranges (server-wide)"
    ust=$(ufw status 2>/dev/null)
    declare -A have=() want=()
    while read -r port cidr; do [[ -n "$cidr" ]] && have["$port $cidr"]=1; done < <(
        sed -nE 's#^(80|443)/tcp( \(v6\))?[[:space:]]+ALLOW( IN)?[[:space:]]+([0-9a-fA-F:.]+/[0-9]+).*#\1 \4#p' <<< "$ust")
    if [[ ${#have[@]} -eq 0 ]]; then
        print_info "No Cloudflare-only rules on this server (lock not used) — nothing to refresh."
        return 0
    fi
    print_step "Fetching current ranges from cloudflare.com..."
    v4=$(curl -fsSL --max-time 15 https://www.cloudflare.com/ips-v4) || print_error "Could not fetch IPv4 list — no changes made."
    v6=$(curl -fsSL --max-time 15 https://www.cloudflare.com/ips-v6) || print_error "Could not fetch IPv6 list — no changes made."
    for cidr in $v4 $v6; do
        [[ "$cidr" =~ ^[0-9a-fA-F:.]+/[0-9]+$ ]] || print_error "Unexpected content in Cloudflare list ('$cidr') — no changes made."
        want["80 $cidr"]=1; want["443 $cidr"]=1
    done
    (( ${#want[@]} >= 20 )) || print_error "Cloudflare list looks incomplete — no changes made."

    for s in "${!want[@]}"; do
        if [[ -z "${have[$s]:-}" ]]; then
            ufw allow from "${s#* }" to any port "${s%% *}" proto tcp >/dev/null
            added=$((added + 1))
        fi
    done
    for s in "${!have[@]}"; do [[ -z "${want[$s]:-}" ]] && stale+=("$s"); done
    print_info "Rules added: $added."
    if [[ ${#stale[@]} -gt 0 ]]; then
        print_warn "${#stale[@]} rule(s) allow 80/443 from ranges no longer published by Cloudflare:"
        printf '      %s\n' "${stale[@]}"
        if $prune || { $INTERACTIVE && ask_yes_no "Remove them?" n; }; then
            for s in "${stale[@]}"; do ufw delete allow from "${s#* }" to any port "${s%% *}" proto tcp >/dev/null || true; done
            print_info "Stale rules removed."
        fi
    else
        print_info "No stale rules."
    fi
    write_cf_realip_conf "$v4 $v6"
    log_action "server" "cf-refresh added=$added stale=${#stale[@]} prune=$prune"
}

# ═════════════════════════════════════════════════════════════════════════════
#  9) DELETE (delegates to delete_odoo.sh — the single tested deletion path)
# ═════════════════════════════════════════════════════════════════════════════
cmd_delete() {   # cmd_delete <instance> [delete_odoo.sh options…]
    local u="$1" del; shift
    require_instance "$u"
    del=$(find_delete_script) || print_error "delete_odoo.sh not found (looked in $SCRIPT_DIR and $TOOL_LIB_DIR)."
    bash "$del" --instance "$u" "$@"
    if ! is_odoo_instance "$u"; then
        # Scheduled backups of a deleted instance would fail every night.
        if [ -f "/etc/systemd/system/odoo-backup-${u}.timer" ]; then
            systemctl disable --now "odoo-backup-${u}.timer" >/dev/null 2>&1 || true
            rm -f "/etc/systemd/system/odoo-backup-${u}.timer" "/etc/systemd/system/odoo-backup-${u}.service"
            systemctl daemon-reload
            print_info "Automatic backup schedule of '$u' removed (backups in $BACKUP_ROOT/$u kept)."
        fi
        log_action "$u" "deleted (via delete_odoo.sh $*)"
    fi
}

# ═════════════════════════════════════════════════════════════════════════════
#  Interactive menus
# ═════════════════════════════════════════════════════════════════════════════
pick_instance() {   # pick_instance [force_menu]
    local insts c
    mapfile -t insts < <(detect_instances)
    if [[ ${#insts[@]} -eq 0 ]]; then print_info "No Odoo instances found on this server."; exit 0; fi
    if [[ ${#insts[@]} -eq 1 && -z "${1:-}" ]]; then CUR="${insts[0]}"; return 0; fi
    clear 2>/dev/null || true
    print_banner
    cmd_list
    while true; do
        read -rp "  Select instance number (0 to exit): " c || exit 0
        [[ "$c" == "0" ]] && exit 0
        if [[ "$c" =~ ^[0-9]+$ ]] && (( c >= 1 && c <= ${#insts[@]} )); then CUR="${insts[$((c - 1))]}"; return 0; fi
        print_warn "Invalid choice."
    done
}

# ─── Boxes (same helpers as install_odoo.sh) — padded by code, ASCII titles ──
BOX_W=66
BOX_C="$ACCENT"                     # frame colour
box_hr()     { local s; printf -v s '%*s' "$BOX_W" ''; echo "${s// /═}"; }
box_top()    { echo -e "${BOX_C}╔$(box_hr)╗${NC}"; }
box_bottom() { echo -e "${BOX_C}╚$(box_hr)╝${NC}"; }
box_title() {   # box_title <text>
    local text="$1" len l r
    len=${#text}; l=$(( (BOX_W - len) / 2 )); r=$(( BOX_W - len - l ))
    printf "${BOX_C}║${NC}%*s${BOLD}%s${NC}%*s${BOX_C}║${NC}\n" "$l" "" "$text" "$r" ""
}

print_banner() {
    echo ""
    box_top
    box_title "Odoo Instance Manager"
    box_title "Version ${TOOL_VERSION}"
    box_bottom
    echo ""
}

menu_header() {
    clear 2>/dev/null || true
    print_banner
    local st
    if svc_active "$CUR"; then st="${GREEN}● active${NC}"; else st="${RED}○ stopped${NC}"; fi
    echo -e "  Instance: ${BOLD}$CUR${NC}   Odoo $(inst_version "$CUR")   Port $(conf_get "$CUR" http_port)   $st"
    print_divider
}

# Choose one database of the current instance → sets PICKED_DB
pick_db() {
    local dbs c
    mapfile -t dbs < <(list_instance_dbs "$CUR")
    if [[ ${#dbs[@]} -eq 0 ]]; then print_warn "Instance '$CUR' has no databases."; return 1; fi
    local i
    for i in "${!dbs[@]}"; do printf "    %s) %s\n" "$((i + 1))" "${dbs[i]}"; done
    read -rp "  Database number (0 to cancel): " c || return 1
    [[ "$c" =~ ^[0-9]+$ ]] && (( c >= 1 && c <= ${#dbs[@]} )) || return 1
    PICKED_DB="${dbs[$((c - 1))]}"
}

menu_service() {
    local c lf
    while true; do
        menu_header
        echo "   1) Service status"
        echo "   2) Start"
        echo "   3) Stop"
        echo "   4) Restart"
        echo "   5) Live log (Ctrl+C to return)"
        echo "   6) Last 100 log lines"
        echo "   0) Back"
        read -rp "  Select: " c || return 0
        lf=$(conf_get "$CUR" logfile)
        case "$c" in
            1) systemctl status "${CUR}-server" --no-pager -n 15 || true; pause ;;
            2) run_action service_start "$CUR"; log_action "$CUR" "start"; pause ;;
            3) if ask_yes_no "Stop '$CUR'? Users will be disconnected." n; then run_action service_stop "$CUR"; log_action "$CUR" "stop"; fi; pause ;;
            4) run_action service_restart "$CUR"; log_action "$CUR" "restart"; pause ;;
            5) trap ':' INT; tail -n 30 -f "$lf" || true; trap - INT ;;
            6) tail -n 100 "$lf" || true; pause ;;
            0) return 0 ;;
            *) ;;
        esac
    done
}

menu_databases() {
    local c db login
    while true; do
        menu_header
        echo "   1) List databases"
        echo "   2) Create a new database"
        echo -e "   ${DIM}3) Duplicate / rename          (coming in a later version)${NC}"
        echo "   0) Back"
        read -rp "  Select: " c || return 0
        case "$c" in
            1) run_action cmd_db_list "$CUR"; pause ;;
            2) read -rp "  New database name: " db || db=""
               read -rp "  Administrator login [admin]: " login || login=""
               run_action cmd_create_db "$CUR" "$db" "${login:-admin}"; pause ;;
            0) return 0 ;;
            *) ;;
        esac
    done
}

menu_backup() {
    local c keep mode at dbname target ow neu
    while true; do
        menu_header
        echo "   1) Back up now"
        echo "   2) Restore a backup"
        echo "   3) List backups"
        echo "   4) Automatic backups (schedule)"
        echo "   5) Clean old backups"
        echo "   0) Back"
        read -rp "  Select: " c || return 0
        case "$c" in
            1) echo "    a) All databases of '$CUR'"; echo "    o) One database"
               read -rp "  Choice [a]: " mode || mode=""
               if [[ "${mode:-a}" == "o" ]]; then PICKED_DB=""; pick_db && run_action cmd_backup "$CUR" "$PICKED_DB"
               else run_action cmd_backup "$CUR" --all; fi
               pause ;;
            2) menu_restore; pause ;;
            3) run_action cmd_backups_list "$CUR"; pause ;;
            4) local unit="odoo-backup-${CUR}.timer"
               if systemctl is-active --quiet "$unit" 2>/dev/null; then
                   echo -e "  Current: ${GREEN}enabled${NC} — next run $(systemctl show -p NextElapseUSecRealtime --value "$unit")"
               else echo -e "  Current: ${YELLOW}not scheduled${NC}"; fi
               echo "    1) Daily   2) Weekly (Sunday)   3) Turn off   0) Back"
               read -rp "  Select: " mode || mode=0
               case "$mode" in
                   1|2) read -rp "  Time (HH:MM, 24h) [02:30]: " at || at=""
                        read -rp "  Backups to keep per database [7]: " keep || keep=""
                        run_action cmd_schedule "$CUR" "$([[ $mode == 1 ]] && echo daily || echo weekly)" "${keep:-7}" "${at:-02:30}" ;;
                   3)   run_action cmd_schedule "$CUR" off ;;
                   *)   ;;
               esac
               pause ;;
            5) read -rp "  Keep how many newest backups per database? [7]: " keep || keep=""
               keep=${keep:-7}
               if [[ "$keep" =~ ^[0-9]+$ ]] && (( keep >= 1 )); then
                   while IFS= read -r dbname; do
                       [[ -n "$dbname" ]] && run_action rotate_backups "$CUR" "$dbname" "$keep"
                   done < <(find "$BACKUP_ROOT/$CUR" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' 2>/dev/null)
                   print_info "Done."
               else print_warn "Invalid number."; fi
               pause ;;
            0) return 0 ;;
            *) ;;
        esac
    done
}

menu_restore() {
    local c scope="$CUR" bdir src target ow=false neu=false
    echo "    1) Backups of '$CUR'   2) Backups of all instances   3) Enter a backup path"
    read -rp "  Select [1]: " c || return 0
    case "${c:-1}" in
        2) scope="*" ;;
        3) read -rp "  Backup directory: " bdir || return 0 ;;
        *) ;;
    esac
    if [[ -z "${bdir:-}" ]]; then
        collect_backups "$scope"
        [[ ${#BK_LIST[@]} -gt 0 ]] || { print_warn "No backups found."; return 0; }
        print_backup_table
        read -rp "  Backup number (0 to cancel): " c || return 0
        [[ "$c" =~ ^[0-9]+$ ]] && (( c >= 1 && c <= ${#BK_LIST[@]} )) || return 0
        bdir="${BK_LIST[$((c - 1))]}"
    fi
    src=$(info_get "$bdir" database)
    read -rp "  Restore as database name [$src]: " target || target=""
    target=${target:-$src}
    if db_exists "$target"; then
        echo -e "  ${YELLOW}Database '$target' already exists.${NC}"
        ask_yes_no "Overwrite it?" n || return 0
        ow=true
        if ask_yes_no "Take a safety backup of the current '$target' first?" y; then
            run_action cmd_backup "$CUR" "$target"
            (( LAST_RC == 0 )) || { print_warn "Safety backup failed — restore cancelled."; return 0; }
        fi
    fi
    if [[ "$target" != "$src" ]] || ! $ow; then
        ask_yes_no "Neutralize this copy (disable outgoing mail, crons — for testing)?" n && neu=true
    fi
    run_action cmd_restore "$CUR" "$bdir" "$target" "$ow" "$neu"
}

menu_security() {
    local c v
    while true; do
        menu_header
        v=$(conf_get "$CUR" list_db | tr '[:upper:]' '[:lower:]')
        echo "   1) Security report"
        echo "   2) Database manager (list_db)    — now: $([[ "$v" == false || "$v" == 0 ]] && echo disabled || echo enabled)"
        v=$(conf_get "$CUR" dbfilter)
        echo "   3) Database filter (dbfilter)    — now: ${v:-not set}"
        echo "   4) Change master password"
        echo "   5) Refresh Cloudflare IP ranges  (server-wide)"
        echo "   0) Back"
        read -rp "  Select: " c || return 0
        case "$c" in
            1) run_action cmd_security_report "$CUR"; pause ;;
            2) echo "    1) Disable (recommended)   2) Enable   0) Back"
               read -rp "  Select: " v || v=0
               case "$v" in 1) run_action cmd_list_db "$CUR" off ;; 2) run_action cmd_list_db "$CUR" on ;; *) ;; esac
               pause ;;
            3) echo "    1) Only one database   2) Database named like the domain (^%d\$)   3) Remove filter   0) Back"
               read -rp "  Select: " v || v=0
               case "$v" in
                   1) PICKED_DB=""; pick_db && run_action cmd_dbfilter "$CUR" "^${PICKED_DB//./\\.}\$" ;;
                   2) run_action cmd_dbfilter "$CUR" '^%d$' ;;
                   3) run_action cmd_dbfilter "$CUR" --clear ;;
                   *) ;;
               esac
               pause ;;
            4) if ask_yes_no "Generate a new master password for '$CUR' (service restarts)?" n; then run_action cmd_master_password "$CUR"; fi; pause ;;
            5) run_action cmd_cf_refresh false; pause ;;
            0) return 0 ;;
            *) ;;
        esac
    done
}

menu_delete() {
    local args=()
    menu_header
    echo -e "  ${RED}Delete instance '$CUR'${NC}"
    ask_yes_no "Create a full backup before deletion?" y && args+=(--backup)
    ask_yes_no "Keep the PostgreSQL databases (reinstall later with the same name)?" n && args+=(--keep-db)
    run_action cmd_delete "$CUR" "${args[@]}"
    pause
    if ! is_odoo_instance "$CUR"; then CUR=""; pick_instance; fi
}

interactive_main() {
    local c
    INTERACTIVE=true
    pick_instance
    while true; do
        menu_header
        echo "   1) Status & Health check"
        echo "   2) Service control"
        echo "   3) Databases"
        echo "   4) Backup & Restore"
        echo -e "   ${DIM}5) Modules & Updates           (coming in a later version)${NC}"
        echo "   6) Security"
        echo -e "   ${DIM}7) Nginx & SSL                 (coming in a later version)${NC}"
        echo -e "   ${DIM}8) Performance                 (coming in a later version)${NC}"
        echo "   9) Delete instance"
        echo "   s) Switch instance     0) Exit"
        print_divider
        read -rp "  Select: " c || exit 0
        case "$c" in
            1) run_action cmd_health "$CUR"; pause ;;
            2) menu_service ;;
            3) menu_databases ;;
            4) menu_backup ;;
            6) menu_security ;;
            9) menu_delete ;;
            5|7|8) print_warn "Planned for a later version."; pause ;;
            s|S) pick_instance force ;;
            0|q|Q) exit 0 ;;
            *) ;;
        esac
    done
}

# ═════════════════════════════════════════════════════════════════════════════
#  Command line
# ═════════════════════════════════════════════════════════════════════════════
show_help() {
    print_banner
    cat <<EOF
Usage:
  sudo odoo-manage                       Interactive menu
  sudo odoo-manage <command> [options]

Commands:
  list                                   All instances (version, port, status, domain)
  status     --instance N                Health check
  start|stop|restart --instance N        Service control
  dbs        --instance N                List databases
  create-db  --instance N --db NAME [--login LOGIN]
  backup     --instance N (--db NAME | --all) [--keep K]
  backups    --instance N                List backups
  restore    --instance N --file DIR [--db NAME] [--overwrite] [--neutralize] [--yes]
  schedule   --instance N (--daily | --weekly | --off) [--keep K] [--time HH:MM]
  security   --instance N                Security report
  list-db    --instance N (--on | --off)
  dbfilter   --instance N (--value REGEX | --clear)
  master-password --instance N           Generate a new master password
  cf-refresh [--prune]                   Update Cloudflare-only 80/443 rules (server-wide)
  delete     --instance N [--backup] [--keep-db] [--force] [--dry-run]

Backups: $BACKUP_ROOT/<instance>/<database>/<timestamp>/  (root only)
Log:     $LOG_FILE
EOF
}

main() {
    [[ "$EUID" -eq 0 ]] || { echo -e "${RED}[✖ ERROR]${NC} Run as root: sudo $0 $*" >&2; exit 1; }
    cd /   # sudo -u postgres … must not start in /root (permission warnings)

    if [[ $# -eq 0 ]]; then interactive_main; exit 0; fi

    local cmd="$1"; shift
    local inst="" db="" all=false keep="" file="" login="admin" overwrite=false neutralize=false yes=false
    local mode="" at="02:30" value="" prune=false del_args=()
    need() { [[ $# -ge 2 && -n "$2" && "$2" != --* ]] || print_error "Option '$1' requires a value (see --help)."; }
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --instance)   need "$@"; inst="$2"; shift 2 ;;
            --db)         need "$@"; db="$2"; shift 2 ;;
            --all)        all=true; shift ;;
            --keep)       need "$@"; keep="$2"; shift 2 ;;
            --file)       need "$@"; file="$2"; shift 2 ;;
            --login)      need "$@"; login="$2"; shift 2 ;;
            --overwrite)  overwrite=true; shift ;;
            --neutralize) neutralize=true; shift ;;
            --yes)        yes=true; shift ;;
            --daily)      mode="daily"; shift ;;
            --weekly)     mode="weekly"; shift ;;
            --off)        mode="off"; shift ;;
            --on)         mode="on"; shift ;;
            --time)       need "$@"; at="$2"; shift 2 ;;
            --value)      need "$@"; value="$2"; shift 2 ;;
            --clear)      value="--clear"; shift ;;
            --prune)      prune=true; shift ;;
            --backup|--keep-db|--force|--dry-run) del_args+=("$1"); shift ;;
            -h|--help)    show_help; exit 0 ;;
            *)            print_error "Unknown option '$1' (see --help)." ;;
        esac
    done

    case "$cmd" in
        list)            cmd_list ;;
        status)          cmd_health "$inst" ;;
        start)           require_instance "$inst"; service_start "$inst"; log_action "$inst" "start" ;;
        stop)            require_instance "$inst"; service_stop "$inst"; log_action "$inst" "stop" ;;
        restart)         require_instance "$inst"; service_restart "$inst"; log_action "$inst" "restart" ;;
        dbs)             cmd_db_list "$inst" ;;
        create-db)       [[ -n "$db" ]] || print_error "Missing --db NAME."; cmd_create_db "$inst" "$db" "$login" ;;
        backup)          if $all; then cmd_backup "$inst" --all "${keep:-0}"
                         else [[ -n "$db" ]] || print_error "Use --db NAME or --all."; cmd_backup "$inst" "$db" "${keep:-0}"; fi ;;
        backups)         require_instance "$inst"; cmd_backups_list "$inst" ;;
        restore)         [[ -n "$file" ]] || print_error "Missing --file <backup dir>."
                         [[ -n "$db" ]] || db=$(info_get "${file%/}" database)
                         cmd_restore "$inst" "$file" "$db" "$overwrite" "$neutralize" "$yes" ;;
        schedule)        [[ -n "$mode" ]] || print_error "Use --daily, --weekly or --off."; cmd_schedule "$inst" "$mode" "${keep:-7}" "$at" ;;
        security)        cmd_security_report "$inst" ;;
        list-db)         [[ "$mode" == on || "$mode" == off ]] || print_error "Use --on or --off."; cmd_list_db "$inst" "$mode" ;;
        dbfilter)        [[ -n "$value" ]] || print_error "Use --value REGEX or --clear."; cmd_dbfilter "$inst" "$value" ;;
        master-password) cmd_master_password "$inst" ;;
        cf-refresh)      cmd_cf_refresh "$prune" ;;
        delete)          cmd_delete "$inst" "${del_args[@]}" ;;
        help)            show_help ;;
        *)               print_error "Unknown command '$cmd' (see --help)." ;;
    esac
}

main "$@"

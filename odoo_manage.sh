#!/bin/bash
################################################################################
# Odoo Instance Manager
# Author: Ibrahim Aljuhani
# Version: 3.3.2
# Companion of install_odoo.sh / delete_odoo.sh (instances created by them)
# Modes: interactive numbered menu (no arguments) | direct commands (cron/CI)
################################################################################
set -euo pipefail

TOOL_VERSION="3.3.2"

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
# secrets_append "<line>": the secrets file is root-only from its first byte
# (created with install -m 600, as install_odoo.sh does), never 644 for a moment.
secrets_append() {
    [ -f "$SECRETS_FILE" ] || install -m 600 /dev/null "$SECRETS_FILE"
    printf '%s\n' "$1" >> "$SECRETS_FILE"
    chmod 600 "$SECRETS_FILE"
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
# Left-overs of an action that stops half-way (error, Ctrl+C): a temporary
# database being loaded, temporary directories. Removed when the process exits.
CLEANUP_DB=""
CLEANUP_PATHS=()
cleanup_on_exit() {
    local p
    if [[ -n "$CLEANUP_DB" ]]; then
        psql_pg "DROP DATABASE IF EXISTS $(pg_ident "$CLEANUP_DB") WITH (FORCE)" >/dev/null 2>&1 || true
        CLEANUP_DB=""
    fi
    for p in "${CLEANUP_PATHS[@]}"; do rm -rf "${p:?}"; done
    return 0
}

run_action() {
    set +e
    ( set -e; trap cleanup_on_exit EXIT; "$@" )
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
            tail -n 2000 "$lf" | grep -E ' (ERROR|CRITICAL) ' | tail -n 3 | tr -d '\000-\010\013-\037\177' | cut -c1-160 | sed 's/^/        /'
            echo "        All of them: sudo odoo-manage logs --instance $u --errors"
        fi
    fi
    echo ""
}

# ─────────────────────────────────────────────────────────────────────────────
#  Logs
# ─────────────────────────────────────────────────────────────────────────────
# Log lines can contain text sent by visitors (request paths), so control
# characters are removed before anything is printed.
cmd_logs() {   # cmd_logs <instance> <errors:true|false> [lines]
    local u="$1" errors="$2" lines="${3:-}" lf py
    require_instance "$u"
    lf=$(conf_get "$u" logfile)
    [[ -n "$lf" && -f "$lf" ]] || print_error "No log file for '$u' (logfile in $(conf_file "$u"))."
    if ! $errors; then
        lines="${lines:-100}"
        [[ "$lines" =~ ^[0-9]+$ ]] && (( lines >= 1 && lines <= 1000000 )) || print_error "--lines must be a number from 1 to 1000000."
        tail -n "$lines" "$lf" | tr -d '\000-\010\013-\037\177'
        return 0
    fi
    lines="${lines:-5000}"
    [[ "$lines" =~ ^[0-9]+$ ]] && (( lines >= 1 && lines <= 1000000 )) || print_error "--lines must be a number from 1 to 1000000."
    print_section "Log errors — $u (last $lines lines of $lf)"

    py=$(cat <<'PY'
import os, re, sys
G, Y, R, B, D, N = (os.environ.get(k, "") for k in ("C_G", "C_Y", "C_R", "C_B", "C_D", "C_N"))
scanned, lf, inst = sys.argv[1], sys.argv[2], sys.argv[3]
HEAD = re.compile(r"^(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d),\d+ \d+ (\w+) (\S+) (\S+?): ?(.*)$")
MAX_GROUPS, TB_LINES = 10, 14

def clean(s):
    return "".join(c for c in s if c >= " " and c != "\x7f" and not "\x80" <= c <= "\x9f")

entries, cur = [], None
for raw in sys.stdin.buffer:
    line = clean(raw.decode("utf-8", "replace").rstrip("\r\n"))
    m = HEAD.match(line)
    if m:
        cur = None
        when, level, db, logger, msg = m.groups()
        if level in ("ERROR", "CRITICAL"):
            cur = {"when": when, "level": level, "db": db, "logger": logger, "msg": msg, "tb": []}
            entries.append(cur)
    elif cur is not None and line.strip():
        cur["tb"].append(line)

if not entries:
    print(f"  {G}✅{N} No errors in the last {scanned} lines.")
    print(f"     To look further back: sudo odoo-manage logs --instance {inst} --errors --lines 50000")
    sys.exit(0)

# Same error = same level, logger and message once numbers are ignored
groups = {}
for e in entries:
    key = (e["level"], e["logger"], re.sub(r"\d+", "#", e["msg"]))
    g = groups.setdefault(key, {"n": 0, "first": e["when"], "last": None, "dbs": set()})
    g["n"] += 1; g["last"] = e; g["dbs"].add(e["db"])
order = sorted(groups.values(), key=lambda g: g["last"]["when"])
print(f"  {len(entries)} error(s) of {len(groups)} kind(s). Oldest first; the newest is at the bottom.")
if len(order) > MAX_GROUPS:
    print(f"  {D}Showing the {MAX_GROUPS} most recent kinds; {len(order) - MAX_GROUPS} older kind(s) hidden.{N}")
    order = order[-MAX_GROUPS:]
print()
for g in order:
    e = g["last"]
    dbs = ", ".join(sorted(d for d in g["dbs"] if d != "?")) or "no database"
    times = f"at {e['when']}" if g["n"] == 1 else f"x{g['n']}, last at {e['when']} (first {g['first']})"
    print(f"  {R}❌ {e['level']}{N} {times} · {dbs}")
    print(f"     {B}{e['logger']}{N}: {e['msg']}")
    tb = e["tb"]
    if len(tb) > TB_LINES:
        print(f"     {D}… {len(tb) - TB_LINES} traceback line(s) hidden; the end shows the cause …{N}")
        tb = tb[-TB_LINES:]
    for t in tb:
        print(f"     {D}{t}{N}")
    print()
print(f"  {D}Full log: sudo tail -n 200 {lf}{N}")
PY
)
    tail -n "$lines" "$lf" | C_G="$(printf '%b' "$GREEN")" C_Y="$(printf '%b' "$YELLOW")" C_R="$(printf '%b' "$RED")" \
        C_B="$(printf '%b' "$BOLD")" C_D="$(printf '%b' "$DIM")" C_N="$(printf '%b' "$NC")" \
        python3 -I -c "$py" "$lines" "$lf" "$u" || print_error "Could not read the log."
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
    secrets_append "$(date '+%Y-%m-%d %H:%M:%S')  instance='$u'  database='$db'  admin_login='$login'  admin_password='$pw'"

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
LAST_BACKUP_DIR=""                         # set by backup_one_db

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
        rm -rf "${dir:?}"; print_warn "pg_dump failed for '$db'."; return 1
    fi
    if [ -d "$fs" ]; then
        print_step "Archiving filestore ($(human_size "${fsize:-0}"))..."
        if ! tar -czf "$dir/filestore.tar.gz" -C "$(filestore_root "$u")" "$db"; then
            rm -rf "${dir:?}"; print_warn "Filestore archive failed for '$db'."; return 1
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
    LAST_BACKUP_DIR="$dir"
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

# Messages that pg_restore / psql print for harmless reasons when a dump is
# loaded as the instance role (not a superuser) or comes from a newer pg_dump:
# extension comments/ownership, the public schema, SET transaction_timeout (17+).
HARMLESS_LOAD_RE='extension|schema "?public"? already exists|must be owner of schema "?public"?|transaction_timeout|unrecognized configuration parameter'

has_enterprise_addons() {
    local p ap
    ap=$(conf_get "$1" addons_path)
    for p in ${ap//,/ }; do [ -d "$p/web_enterprise" ] && return 0; done
    return 1
}

pg_data_dir() { psql_pg "SHOW data_directory" 2>/dev/null || echo /var/lib/postgresql; }

# space_check <path> <bytes needed> <what>  → 0 = enough (or accepted), 1 = cancelled
space_check() {
    local avail
    mkdir -p "$1" 2>/dev/null || true
    avail=$(df -P -B1 "$1" | awk 'NR == 2 {print $4}')
    (( avail >= $2 )) && return 0
    print_warn "Free space on $(df -P "$1" | awk 'NR == 2 {print $6}'): $(human_size "$avail"), needed about $(human_size "$2") ($3)."
    if $INTERACTIVE; then ask_yes_no "Continue anyway?" n && return 0; fi
    return 1
}

# load_database <inst> <target> <overwrite> <neutralize> <yes> <src_db> <kind> <data> <fs_src> <new_uuid> <major>
#   kind   pgc  : <data> is a pg_dump -Fc file (odoo-manage backup, Odoo .dump)
#          sql  : <data> is a plain SQL dump (dump.sql of an Odoo .zip)
#          copy : <data> is a database of the same instance, copied while online
#   fs_src ""  | filestore .tar.gz (odoo-manage backup) | filestore directory
#          (moved into place; copied for kind=copy)
#   major  expected Odoo major version of the data ("" = not checked)
# Overwrite: the data is loaded into a temporary database and checked first;
# the current database is replaced only after that succeeds, so a failed load
# (disk full, bad dump, wrong version) never destroys the original.
load_database() {
    local u="$1" target="$2" overwrite="$3" neutralize="$4" yes="$5" src_db="$6"
    local kind="$7" data="$8" fs_src="$9" new_uuid="${10}" major="${11}"
    local was_active=false work old_db="" out="" rc=0 errs lv why="" fs_dest tmp src fs_old=""

    if db_exists "$target"; then
        $overwrite || print_error "Database '$target' already exists (choose another name or overwrite)."
        [[ "$(db_owner "$target")" == "$u" ]] || print_error "Database '$target' belongs to another instance — refused."
        if ! $yes; then confirm_typed "$target" "REPLACE database '$target' of '$u'" || return 1; fi
    else
        overwrite=false
    fi

    work="$target"
    if $overwrite; then
        if svc_active "$u"; then was_active=true; service_stop "$u"; fi
        work="${target:0:40}_restore_$$"
        old_db="${target:0:40}_old_$$"
        psql_pg "DROP DATABASE IF EXISTS $(pg_ident "$work") WITH (FORCE)" >/dev/null
    fi

    print_step "Creating database '$work'..."
    CLEANUP_DB="$work"     # removed again if anything below stops the tool
    psql_pg "CREATE DATABASE $(pg_ident "$work") OWNER $(pg_ident "$u") ENCODING 'UTF8' LC_COLLATE 'C' TEMPLATE template0" >/dev/null

    # Root opens the files and streams them on stdin — the postgres user never
    # needs access to /root or /home. Objects are created as the instance role.
    set +e
    case "$kind" in
        pgc)  print_step "Loading data (pg_restore)..."
              out=$(sudo -u postgres pg_restore --no-owner --no-privileges --role="$u" -d "$work" < "$data" 2>&1); rc=$? ;;
        sql)  print_step "Loading data (SQL dump — this can take a while)..."
              out=$({ printf 'SET ROLE %s;\n' "$(pg_ident "$u")"; cat "$data"; } \
                    | sudo -u postgres psql -X -q -d "$work" 2>&1 >/dev/null); rc=$? ;;
        copy) print_step "Copying data from '$data' (it stays online)..."
              out=$(sudo -u postgres pg_dump -Fc "$data" \
                    | sudo -u postgres pg_restore --no-owner --no-privileges --role="$u" -d "$work" 2>&1); rc=$? ;;
    esac
    set -e

    # pg_restore exits 1 even on harmless messages. Any OTHER error is a
    # failure, Odoo's module registry must be present, and the data must be
    # from the same Odoo major version as the instance.
    errs=$(grep -E '^pg_restore: error:|ERROR:' <<< "$out" | grep -viE "$HARMLESS_LOAD_RE" || true)
    lv=$(sudo -u postgres psql -d "$work" -tAc "SELECT latest_version FROM ir_module_module WHERE name = 'base'" 2>/dev/null || true)
    if   [[ -n "$errs" ]]; then why="errors while loading the data"
    elif [[ -z "$lv" ]];   then why="this is not an Odoo database"
    elif [[ -n "$major" && "${lv%%.*}" != "$major" ]]; then
        why="the data is Odoo ${lv%%.*}, instance '$u' runs Odoo $major (a migration is required)"
    fi
    if [[ -n "$why" ]]; then
        if [[ -n "$errs" ]]; then echo "$errs" | tail -n 15; fi
        # WITH (FORCE): a running instance's cron thread connects to every
        # database of its role within seconds — a plain DROP then fails.
        local cleanup="incomplete database '$work' removed again"
        psql_pg "DROP DATABASE IF EXISTS $(pg_ident "$work") WITH (FORCE)" >/dev/null 2>&1 \
            || cleanup="could NOT remove the incomplete database '$work' — drop it manually"
        if $overwrite; then cleanup="$cleanup; '$target' was NOT changed"; fi
        if $was_active; then systemctl start "${u}-server" || true; fi
        print_error "Failed: $why — $cleanup."
    fi
    (( rc == 0 )) || print_warn "Only harmless messages while loading (data verified OK)."
    CLEANUP_DB=""          # verified: from here on the copy is kept

    if $overwrite; then
        print_step "Replacing '$target' with the verified copy..."
        sudo -u postgres psql -d postgres -qtAc "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname IN ($(pg_lit "$target"), $(pg_lit "$work"))" >/dev/null || true
        psql_pg "ALTER DATABASE $(pg_ident "$target") RENAME TO $(pg_ident "$old_db")" >/dev/null \
            || { $was_active && systemctl start "${u}-server" || true
                 print_error "Could not rename the current '$target' — it is unchanged; the new copy is in '$work'."; }
        if ! psql_pg "ALTER DATABASE $(pg_ident "$work") RENAME TO $(pg_ident "$target")" >/dev/null; then
            psql_pg "ALTER DATABASE $(pg_ident "$old_db") RENAME TO $(pg_ident "$target")" >/dev/null || true
            $was_active && systemctl start "${u}-server" || true
            print_error "Could not activate the new copy — '$target' put back unchanged; the copy is in '$work'."
        fi
    fi

    # Filestore: prepared next to the destination (same disk — the final move
    # is an instant rename). An existing filestore is kept aside until then.
    fs_dest="$(filestore_root "$u")/$target"
    if [[ -n "$fs_src" ]]; then
        print_step "Restoring filestore..."
        mkdir -p "$(filestore_root "$u")"
        tmp=$(mktemp -d "$(filestore_root "$u")/.restore_XXXXXX")
        # The database is already in place here: a filestore failure (disk full)
        # is reported, never left half done — the current filestore stays.
        src=""
        if [[ -f "$fs_src" ]]; then
            if tar -xzf "$fs_src" -C "$tmp"; then
                if [ -d "$tmp/$src_db" ]; then src="$tmp/$src_db"
                else src=$(find "$tmp" -mindepth 1 -maxdepth 1 -type d | head -n 1); fi
            fi
        elif [[ "$kind" == copy ]]; then
            if cp -a "$fs_src" "$tmp/fs"; then src="$tmp/fs"; fi
        else
            if mv "$fs_src" "$tmp/fs"; then src="$tmp/fs"; fi
        fi
        if [[ -n "$src" && -d "$src" ]]; then
            if [ -e "$fs_dest" ]; then fs_old="$(filestore_root "$u")/.old_${target}_$$"; mv "$fs_dest" "$fs_old"; fi
            mv "$src" "$fs_dest"
            rm -rf "$tmp"
            [[ -z "$fs_old" ]] || rm -rf "$fs_old"
            chown -R "$u:$u" "/$u/.local"
            print_info "Filestore restored → $fs_dest"
        else
            rm -rf "$tmp"
            print_warn "Filestore could NOT be restored (disk full?) — attachments of '$target' may be missing; source: $fs_src"
        fi
    fi

    if [[ -n "$old_db" ]]; then
        psql_pg "DROP DATABASE IF EXISTS $(pg_ident "$old_db") WITH (FORCE)" >/dev/null 2>&1 \
            || print_warn "Previous version kept as database '$old_db' — drop it manually when no longer needed."
    fi

    # A copy must not share the original's identity (database.uuid is used by
    # Odoo services, IAP and the Enterprise subscription).
    if $new_uuid; then
        sudo -u postgres psql -d "$target" -qtAc \
            "UPDATE ir_config_parameter SET value = gen_random_uuid()::text WHERE key IN ('database.uuid', 'database.secret')" >/dev/null
        print_info "New database.uuid generated (a copy, not the same identity as '$src_db')."
    fi
    if $neutralize; then
        print_step "Neutralizing (outgoing mail, crons, payment providers disabled)..."
        odoo_bin "$u" neutralize -c "$(conf_file "$u")" -d "$target" --log-level=warn \
            && print_info "Database neutralized (safe test copy)." \
            || print_warn "Neutralize failed — disable outgoing mail servers manually before use."
    fi
    if [[ "$(sudo -u postgres psql -d "$target" -tAc "SELECT 1 FROM ir_module_module WHERE name = 'web_enterprise' AND state = 'installed'" 2>/dev/null)" == "1" ]] \
       && ! has_enterprise_addons "$u"; then
        print_warn "'$target' uses Odoo Enterprise, but '$u' has no enterprise addons in addons_path — it will not open until they are added."
    fi
    if $was_active; then service_start "$u"; fi
    return 0
}

# cmd_restore <instance> <backup_dir> <target_db> <overwrite:true|false> <neutralize:true|false> <assume_yes>
cmd_restore() {
    local u="$1" bdir="$2" target="$3" overwrite="$4" neutralize="$5" yes="${6:-false}"
    local src_db src_ver ver sum fs="" new_uuid=false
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
        fs="$bdir/filestore.tar.gz"
    fi
    print_info "Backup verified (Odoo $src_ver, database '$src_db')."

    [[ "$target" != "$src_db" ]] && new_uuid=true
    print_section "Restore '$src_db' → '$target' on $u"
    load_database "$u" "$target" "$overwrite" "$neutralize" "$yes" "$src_db" pgc "$bdir/dump.pgc" "$fs" "$new_uuid" "${ver%%.*}"
    log_action "$u" "restore from=$bdir to=$target overwrite=$overwrite neutralize=$neutralize"
    print_info "Restore complete: database '$target' on instance '$u'."
}

# ─── Odoo backup files (.zip from the database manager / Odoo.sh, .dump) ─────
# Odoo's .zip: dump.sql (plain pg_dump --no-owner), filestore/…, manifest.json.
# python3 (always present on Ubuntu) reads and writes it — no zip/unzip needed.

# cmd_import <instance> <file> <target|""> <overwrite> <neutralize> <assume_yes>
cmd_import() {
    local u="$1" file="$2" target="$3" overwrite="$4" neutralize="$5" yes="${6:-false}"
    local ver major kind info total=0 src_db="" dmajor="" ent=0 tmp data fs="" fsize
    require_instance "$u"
    [ -f "$file" ] || print_error "File not found: $file"
    file=$(readlink -f "$file")
    ver=$(inst_version "$u"); major=${ver%%.*}

    case "$(head -c 5 "$file" | tr -d '\0')" in
        PK*)   kind=zip ;;
        PGDMP) kind=pgc ;;
        *)     print_error "Unsupported file — use an Odoo backup .zip (with filestore) or a pg_dump custom-format .dump file." ;;
    esac

    if [[ "$kind" == zip ]]; then
        print_step "Reading $(basename "$file")..."
        info=$(python3 -I - "$file" <<'PY'
import json, sys, zipfile
try:
    z = zipfile.ZipFile(sys.argv[1])
except zipfile.BadZipFile:
    sys.exit("not a valid .zip file")
names = set(z.namelist())
if "dump.sql" not in names:
    sys.exit("dump.sql missing - not an Odoo backup .zip (download it with 'zip (includes filestore)')")
m = {}
if "manifest.json" in names:
    try:
        m = json.loads(z.read("manifest.json"))
    except Exception:
        m = {}
mods = m.get("modules") or {}
print("total=%d" % sum(i.file_size for i in z.infolist()))
print("db_name=%s" % (m.get("db_name") or ""))
print("major=%s" % str(m.get("major_version") or m.get("version") or "").split(".")[0])
print("enterprise=%d" % (1 if "web_enterprise" in mods else 0))
PY
) || print_error "Cannot use $file."
        total=$(sed -n 's/^total=//p' <<< "$info"); src_db=$(sed -n 's/^db_name=//p' <<< "$info")
        dmajor=$(sed -n 's/^major=//p' <<< "$info"); ent=$(sed -n 's/^enterprise=//p' <<< "$info")
        if [[ -n "$dmajor" && "$dmajor" != "$major" ]]; then
            print_error "The backup is Odoo $dmajor, instance '$u' runs Odoo $ver — import refused (a migration is required)."
        fi
    else
        total=$(stat -c %s "$file")
        print_warn "A .dump file has no filestore (attachments, images) — only the database is imported."
    fi

    # Database name: --db, else the name inside the backup, else the file name.
    if [[ -z "$target" ]]; then
        target="${src_db:-$(basename "${file%.*}")}"
        target=$(printf '%s' "$target" | tr -c 'A-Za-z0-9_.-' '_')
        [[ "$target" =~ ^[A-Za-z0-9] ]] || target="db_$target"
        target=${target:0:63}
    fi
    valid_db_name "$target" || print_error "Invalid database name '$target' — choose one with --db."
    if db_exists "$target" && ! $overwrite; then
        print_error "Database '$target' already exists — choose another name with --db, or replace it with --overwrite."
    fi
    if [[ "$ent" == 1 ]] && ! has_enterprise_addons "$u"; then
        print_warn "This backup uses Odoo Enterprise, but '$u' has no enterprise addons — it will not open until they are added."
        if $INTERACTIVE; then ask_yes_no "Import anyway?" n || return 1; fi
    fi

    space_check "$(pg_data_dir)" "$(( total * 2 ))" "database" || return 1
    print_section "Import $(basename "$file") → '$target' on $u"

    if [[ "$kind" == zip ]]; then
        space_check "$BACKUP_ROOT" "$total" "unpacking the .zip" || return 1
        mkdir -p "$BACKUP_ROOT"; chmod 700 "$BACKUP_ROOT"
        tmp=$(mktemp -d "$BACKUP_ROOT/.import_XXXXXX")
        CLEANUP_PATHS+=("$tmp")
        print_step "Unpacking ($(human_size "$total"))..."
        python3 -I - "$file" "$tmp" <<'PY' || print_error "Could not unpack $file."
import os, sys, zipfile
src, dest = sys.argv[1], os.path.realpath(sys.argv[2])
with zipfile.ZipFile(src) as z:
    for m in z.infolist():
        n = m.filename
        if not (n in ("dump.sql", "manifest.json") or n.startswith("filestore/")):
            continue
        t = os.path.realpath(os.path.join(dest, n))
        if t != dest and not t.startswith(dest + os.sep):
            sys.exit("unsafe path in archive: " + n)
        z.extract(m, dest)
PY
        data="$tmp/dump.sql"
        if [ -d "$tmp/filestore" ] && [ -n "$(ls -A "$tmp/filestore")" ]; then fs="$tmp/filestore"; fi
        fsize=$( [[ -n "$fs" ]] && du -sh "$fs" | awk '{print $1}' || echo none)
        print_info "Archive OK — dump.sql $(du -sh "$data" | awk '{print $1}'), filestore $fsize."
        load_database "$u" "$target" "$overwrite" "$neutralize" "$yes" "${src_db:-$target}" sql "$data" "$fs" "$neutralize" "$major"
        rm -rf "$tmp"
    else
        load_database "$u" "$target" "$overwrite" "$neutralize" "$yes" "$target" pgc "$file" "" "$neutralize" "$major"
    fi

    log_action "$u" "import file=$file to=$target overwrite=$overwrite neutralize=$neutralize"
    print_info "Import complete: database '$target' on instance '$u'."
    echo "    Log in with the users and passwords of the original database."
    if ! $neutralize; then
        echo -e "  ${YELLOW}Not neutralized: it sends e-mails and runs scheduled actions like the original.${NC}"
        echo "  For a test copy, import again with --neutralize."
    fi
}

# cmd_export <instance> <db>  → Odoo .zip (restorable by any Odoo database manager)
cmd_export() {
    local u="$1" db="$2" ts dest owner="" home out tmp fs dsize fsize=0 ver pgv
    require_instance "$u"
    [[ -n "$db" && "$(db_owner "$db")" == "$u" ]] || print_error "Database '$db' does not belong to instance '$u'."

    # Into the home of the admin who ran sudo (ready for scp), else under /root.
    if [[ -n "${SUDO_USER:-}" && "$SUDO_USER" != root ]] && home=$(getent passwd "$SUDO_USER" | cut -d: -f6) && [ -d "$home" ]; then
        dest="$home/odoo-exports"; owner="$SUDO_USER"
    else
        dest="$BACKUP_ROOT/$u/exports"
    fi
    mkdir -p "$dest"; chmod 700 "$dest"
    if [[ -n "$owner" ]]; then chown "$owner:" "$dest"; fi

    fs="$(filestore_root "$u")/$db"
    dsize=$(db_size_bytes "$db")
    if [ -d "$fs" ]; then fsize=$(du -sb "$fs" | awk '{print $1}'); else fs=""; fi
    # Uncompressed SQL (about the database size) + the .zip
    space_check "$dest" "$(( dsize * 2 + fsize ))" "SQL dump + .zip" || return 1

    print_section "Export '$db' of $u (Odoo .zip)"
    ts=$(date +%Y%m%d_%H%M%S)
    out="$dest/${db}_${ts}.zip"
    tmp=$(mktemp -d "$dest/.export_XXXXXX")
    CLEANUP_PATHS+=("$tmp" "$out")
    print_step "Dumping database '$db' ($(human_size "$dsize"))..."
    sudo -u postgres pg_dump --no-owner --format=p "$db" > "$tmp/dump.sql" || print_error "pg_dump failed for '$db'."
    sudo -u postgres psql -d "$db" -tA -F $'\t' \
        -c "SELECT name, latest_version FROM ir_module_module WHERE state = 'installed' ORDER BY name" > "$tmp/modules.tsv"
    ver=$(inst_version "$u")
    pgv=$(psql_pg "SHOW server_version" | awk '{print $1}')

    print_step "Writing the .zip (filestore $(human_size "$fsize"))..."
    python3 -I - "$out" "$tmp" "$fs" "$db" "$ver" "$pgv" <<'PY' || print_error "Could not write $out."
import json, os, sys, zipfile
out, tmp, fs, db, ver, pgv = sys.argv[1:7]
mods = {}
with open(os.path.join(tmp, "modules.tsv")) as f:
    for line in f:
        line = line.rstrip("\n")
        if line:
            name, _, v = line.partition("\t")
            mods[name] = v
major = ver.split(".")
manifest = {
    "odoo_dump": "1", "db_name": db, "version": ver, "major_version": ver,
    "version_info": [int(major[0]) if major[0].isdigit() else major[0], int(major[1]) if len(major) > 1 and major[1].isdigit() else 0, 0, "final", 0, ""],
    "pg_version": pgv, "modules": mods,
}
with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED, allowZip64=True) as z:
    z.write(os.path.join(tmp, "dump.sql"), "dump.sql")
    z.writestr("manifest.json", json.dumps(manifest, indent=4))
    if fs and os.path.isdir(fs):
        for root, dirs, files in os.walk(fs):
            dirs.sort()
            for name in sorted(files):
                p = os.path.join(root, name)
                z.write(p, os.path.join("filestore", os.path.relpath(p, fs)))
PY
    rm -rf "$tmp"
    CLEANUP_PATHS=()       # the .zip is complete: keep it
    chmod 600 "$out"
    if [[ -n "$owner" ]]; then chown "$owner:" "$out"; fi
    log_action "$u" "export db=$db file=$out"
    print_info "Export ready: $out ($(du -sh "$out" | awk '{print $1}'))"
    if [[ -n "$owner" ]]; then
        echo "    Download (run on your computer):  scp $owner@$(hostname -I | awk '{print $1}'):$out ."
    fi
    echo "    Restore elsewhere: Odoo database manager → Restore, or  sudo odoo-manage import --instance <name> --file <zip>"
    echo -e "  ${YELLOW}The file holds all data of '$db' (users, password hashes) — keep it private, delete it when done.${NC}"
}

# cmd_duplicate <instance> <db> <new_name> <neutralize>  — the source stays online
cmd_duplicate() {
    local u="$1" db="$2" new="$3" neutralize="$4" fs dsize fsize=0
    require_instance "$u"
    [[ -n "$db" && "$(db_owner "$db")" == "$u" ]] || print_error "Database '$db' does not belong to instance '$u'."
    valid_db_name "$new" || print_error "Invalid database name '$new' (letters, digits, _ . - ; must start with a letter or digit)."
    db_exists "$new" && print_error "A database named '$new' already exists on this server."
    fs="$(filestore_root "$u")/$db"
    dsize=$(db_size_bytes "$db")
    space_check "$(pg_data_dir)" "$dsize" "copy of the database" || return 1
    if [ -d "$fs" ]; then
        fsize=$(du -sb "$fs" | awk '{print $1}')
        space_check "$(filestore_root "$u")" "$fsize" "copy of the filestore" || return 1
    else
        fs=""
    fi
    print_section "Duplicate '$db' → '$new' on $u"
    load_database "$u" "$new" false "$neutralize" true "$db" copy "$db" "$fs" true ""
    log_action "$u" "duplicate db=$db to=$new neutralize=$neutralize"
    print_info "Database '$new' created as a copy of '$db'."
    if ! $neutralize; then
        print_warn "Not neutralized: the copy sends e-mails and runs scheduled actions like the original."
    fi
}

# cmd_rename_db <instance> <db> <new_name>  — the service is stopped briefly
cmd_rename_db() {
    local u="$1" db="$2" new="$3" was_active=false fs v
    require_instance "$u"
    [[ -n "$db" && "$(db_owner "$db")" == "$u" ]] || print_error "Database '$db' does not belong to instance '$u'."
    valid_db_name "$new" || print_error "Invalid database name '$new' (letters, digits, _ . - ; must start with a letter or digit)."
    db_exists "$new" && print_error "A database named '$new' already exists on this server."

    print_section "Rename '$db' → '$new' on $u"
    # Odoo's cron connects to every database: a rename needs no open connections.
    if svc_active "$u"; then was_active=true; service_stop "$u"; fi
    psql_pg "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname = $(pg_lit "$db")" >/dev/null || true
    if ! psql_pg "ALTER DATABASE $(pg_ident "$db") RENAME TO $(pg_ident "$new")" >/dev/null; then
        if $was_active; then systemctl start "${u}-server" || true; fi
        print_error "Rename failed — '$db' is unchanged."
    fi
    fs="$(filestore_root "$u")"
    if [ -d "$fs/$db" ]; then mv "$fs/$db" "$fs/$new"; print_info "Filestore moved → $fs/$new"; fi
    v=$(conf_get "$u" dbfilter)
    if [[ "$v" == "^${db//./\\.}\$" ]]; then
        conf_set "$u" dbfilter "^${new//./\\.}\$"
        print_info "dbfilter updated → ^${new//./\\.}\$"
    fi
    if $was_active; then service_start "$u"; fi
    log_action "$u" "rename-db $db -> $new"
    print_info "Database '$db' renamed to '$new'. Users log in again; links with ?db=$db need the new name."
}

# cmd_drop_db <instance> <db> <assume_yes> <backup:true|false>
cmd_drop_db() {
    local u="$1" db="$2" yes="$3" backup="$4" v
    require_instance "$u"
    [[ -n "$db" && "$(db_owner "$db")" == "$u" ]] || print_error "Database '$db' does not belong to instance '$u'."
    if ! $yes; then confirm_typed "$db" "PERMANENTLY DELETE database '$db' of '$u' and its filestore" || return 1; fi
    if $backup; then
        backup_one_db "$u" "$db" || print_error "Backup failed — database '$db' was NOT deleted (use --no-backup to skip the backup)."
    else
        print_warn "No backup taken (--no-backup)."
    fi
    print_step "Deleting database '$db'..."
    psql_pg "DROP DATABASE $(pg_ident "$db") WITH (FORCE)" >/dev/null
    if valid_db_name "$db" && [ -d "$(filestore_root "$u")/$db" ]; then
        rm -rf "$(filestore_root "$u")/${db:?}"
    fi
    v=$(conf_get "$u" dbfilter)
    if [[ "$v" == "^${db//./\\.}\$" ]]; then
        print_warn "dbfilter of '$u' still points to '$db' — change it: sudo odoo-manage dbfilter --instance $u --clear"
    fi
    log_action "$u" "drop-db $db backup=$backup"
    print_info "Database '$db' deleted."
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
#  5) MODULES & UPDATES
#  Safe order: backup every database → stop the service → update with the
#  instance's config file (-c, so custom addons are found) → start → check.
#  Any failure rolls back: the source goes back to the previous commit and the
#  databases are restored from the backups taken just before.
# ═════════════════════════════════════════════════════════════════════════════
UPD_DBS=()      # databases being updated, in order
UPD_BKS=()      # their backup directories (same index)

wait_http() {   # wait_http <inst> → 0 once /web/login answers 200/303 (up to 60 s)
    local i c
    for i in $(seq 1 20); do
        c=$(http_code "$1")
        if [[ "$c" == 200 || "$c" == 303 ]]; then return 0; fi
        sleep 3
    done
    return 1
}

# pip_requirements <inst>: install Odoo's requirements.txt of the current source
# (with the same Python 3.10 pin fixes as install_odoo.sh).
pip_requirements() {   # pip_requirements <inst> [setsid]  (setsid: immune to Ctrl+C)
    local u="$1" req rc=0 pre=()
    if [[ "${2:-}" == setsid ]]; then pre=(setsid -w); fi
    req=$(mktemp /tmp/odoo-req.XXXXXX); chmod 644 "$req"
    cp "/$u/${u}-server/requirements.txt" "$req"
    sed -i -E \
        -e 's/^gevent==21\.8\.0([ ;])/gevent==23.9.1\1/' \
        -e 's/^greenlet==1\.1\.2([ ;])/greenlet==2.0.2\1/' \
        -e 's/^cbor2==5\.4\.2(\.post1)?([ ;])/cbor2==5.4.6\2/' "$req"
    print_step "Installing Python packages (requirements.txt)..."
    "${pre[@]}" sudo -u "$u" "/$u/venv/bin/pip" install -q -r "$req" || rc=$?
    rm -f "$req"
    return "$rc"
}

# odoo_update_db <inst> <db> <modules|all> [-i] → 0 = updated (or installed with -i).
# Odoo exits non-zero when the update fails (it rolls back its own transaction).
odoo_update_db() {
    local u="$1" db="$2" mods="$3" flag="${4:--u}" lf pos=0 rc=0 errs="" what="Updating"
    [[ "$flag" == -i ]] && what="Installing"
    lf=$(conf_get "$u" logfile)
    if [[ -n "$lf" && -f "$lf" ]]; then pos=$(stat -c %s "$lf"); fi
    print_step "$what '$mods' in '$db' (can take several minutes)..."
    odoo_bin "$u" -c "$(conf_file "$u")" -d "$db" "$flag" "$mods" \
        --stop-after-init --workers 0 --no-http --log-level=warn || rc=$?
    if [[ -n "$lf" && -f "$lf" ]]; then
        errs=$(tail -c +$((pos + 1)) "$lf" | grep -E ' (ERROR|CRITICAL) ' | tail -n 8 | tr -d '\000-\010\013-\037\177' | cut -c1-220 || true)
    fi
    if (( rc == 130 || rc == 143 )); then
        print_warn "$what in '$db' interrupted."
        return 1
    elif (( rc != 0 )); then
        print_warn "Odoo stopped with an error (exit $rc) in '$db'."
        if [[ -n "$errs" ]]; then sed 's/^/      /' <<< "$errs"; fi
        return 1
    fi
    if [[ "$flag" == -i ]]; then
        # Odoo ends without an error when a module cannot be installed (for
        # example a missing dependency): check that each one really is installed.
        local m st
        for m in ${mods//,/ }; do
            st=$(sudo -u postgres psql -d "$db" -tAc "SELECT state FROM ir_module_module WHERE name = $(pg_lit "$m")" 2>/dev/null || true)
            if [[ "$st" != installed ]]; then
                print_warn "'$m' was not installed in '$db' (state: ${st:-unknown})."
                if [[ -n "$errs" ]]; then sed 's/^/      /' <<< "$errs"; fi
                return 1
            fi
        done
    fi
    if [[ -n "$errs" ]]; then
        print_warn "'$db' done, but Odoo logged errors — check them:"
        sed 's/^/      /' <<< "$errs"
    else
        print_info "'$db' done."
    fi
    return 0
}

# From the service stop on, Ctrl+C must not leave the instance half updated: the
# running step (Odoo, pip, git) stops with an error and the normal rollback runs.
update_guard_on() {
    trap 'echo ""; print_warn "Ctrl+C — the update stops and is rolled back. Please wait."' INT TERM
}

# update_rollback <inst> <old_commit|""> <requirements_changed> <restore_count> <start>
update_rollback() {
    local u="$1" old="$2" req="$3" n="$4" start="$5" i
    # The rollback itself must run to the end. Ignoring Ctrl+C here is not
    # enough (sudo, psql and pg_restore install their own handlers), so every
    # step runs in its own session (setsid): the terminal's Ctrl+C never reaches it.
    trap '' INT TERM
    print_warn "Rolling back... (Ctrl+C is ignored until this finishes)"
    log_action "$u" "update rollback: source=${old:0:10} restore=${UPD_DBS[*]:0:$n}"
    systemctl stop "${u}-server" 2>/dev/null || true
    if [[ -n "$old" ]]; then
        if setsid -w sudo -u "$u" git -C "/$u/${u}-server" reset --quiet --hard "$old"; then
            print_info "Odoo source back at ${old:0:10}."
        else
            print_warn "Could not put the source back — run: sudo -u $u git -C /$u/${u}-server reset --hard $old"
        fi
        if $req; then pip_requirements "$u" setsid || print_warn "Could not reinstall the previous Python packages — check /$u/venv."; fi
    fi
    local rr
    for (( i = 0; i < n; i++ )); do
        # A separate process (this tool's own "restore" command): a failed
        # restore does not stop the rollback of the other databases.
        rr=0
        setsid -w bash "$SELF_PATH" restore --instance "$u" --file "${UPD_BKS[i]}" \
            --db "${UPD_DBS[i]}" --overwrite --yes </dev/null || rr=$?
        (( rr == 0 )) || print_warn "Restore of '${UPD_DBS[i]}' failed — its backup: ${UPD_BKS[i]}"
    done
    if $start; then
        systemctl start "${u}-server" || true
        if wait_active "$u"; then print_info "Service ${u}-server is running again."
        else print_warn "Service did not start — check: sudo tail -n 50 $(conf_get "$u" logfile)"; fi
    fi
    trap - INT TERM
    return 0
}

# Back up every database in UPD_DBS (fills UPD_BKS). Nothing is changed when one fails.
update_backups() {
    local db
    UPD_BKS=()
    for db in "${UPD_DBS[@]}"; do
        LAST_BACKUP_DIR=""
        backup_one_db "$1" "$db" || print_error "Backup of '$db' failed — nothing was changed."
        UPD_BKS+=("$LAST_BACKUP_DIR")
    done
}

# cmd_update_modules <inst> <db|--all> <modules|all>
cmd_update_modules() {
    local u="$1" target="$2" mods="$3" db m i was_active=false
    require_instance "$u"
    mods=$(tr -d ' ' <<< "$mods")
    [[ "$mods" =~ ^(all|[a-z0-9_]+(,[a-z0-9_]+)*)$ ]] \
        || print_error "Use --modules all, or technical names separated by commas (e.g. sale,stock)."
    if [[ "$target" == --all ]]; then
        mapfile -t UPD_DBS < <(list_instance_dbs "$u")
    else
        [[ -n "$target" && "$(db_owner "$target")" == "$u" ]] || print_error "Database '$target' does not belong to instance '$u'."
        UPD_DBS=("$target")
    fi
    [[ -n "${UPD_DBS[0]:-}" ]] || print_error "Instance '$u' has no databases."
    if [[ "$mods" != all ]]; then
        for db in "${UPD_DBS[@]}"; do
            for m in ${mods//,/ }; do
                [[ "$(sudo -u postgres psql -d "$db" -tAc "SELECT state FROM ir_module_module WHERE name = $(pg_lit "$m")" 2>/dev/null)" == installed ]] \
                    || print_error "Module '$m' is not installed in '$db'. New modules are installed from Apps (Update Apps List first)."
            done
        done
    fi

    print_section "Update modules ($mods) — $u: ${UPD_DBS[*]}"
    update_backups "$u"
    update_guard_on
    if svc_active "$u"; then was_active=true; service_stop "$u"; fi
    for i in "${!UPD_DBS[@]}"; do
        if ! odoo_update_db "$u" "${UPD_DBS[i]}" "$mods"; then
            update_rollback "$u" "" false $((i + 1)) "$was_active"
            print_error "Update failed in '${UPD_DBS[i]}' — database(s) restored from the backups taken before the update."
        fi
    done
    if $was_active; then
        systemctl start "${u}-server" || true
        if ! wait_active "$u" || ! wait_http "$u"; then
            update_rollback "$u" "" false "${#UPD_DBS[@]}" true
            print_error "Odoo did not start after the update — database(s) restored from the backups."
        fi
        print_info "Service ${u}-server is running and answering."
    fi
    trap - INT TERM
    log_action "$u" "update-modules $mods dbs=${UPD_DBS[*]}"
    print_info "Modules updated ($mods) in: ${UPD_DBS[*]}"
    echo "    Backups taken before the update: ${UPD_BKS[*]}"
}

# cmd_update_odoo <inst> <apply:true|false>   — without apply: only shows what is new
cmd_update_odoo() {
    local u="$1" apply="$2" src branch old new old_date new_date req=false was_active=false i
    local g origin
    require_instance "$u"
    src="/$u/${u}-server"
    [ -d "$src/.git" ] || print_error "$src is not a git checkout — it cannot be updated here."
    g=(sudo -u "$u" git -C "$src")
    branch=$("${g[@]}" rev-parse --abbrev-ref HEAD)
    [[ "$branch" != HEAD ]] || print_error "The Odoo source is not on a branch (detached HEAD) — update it manually."
    if [[ -n "$("${g[@]}" status --porcelain --untracked-files=no)" ]]; then
        print_error "The Odoo source has local changes (see: sudo -u $u git -C $src status) — an update would overwrite them. Move custom code to /$u/custom/addons."
    fi

    print_section "Odoo source update — $u (branch $branch)"
    print_step "Checking GitHub for a newer $branch..."
    "${g[@]}" fetch --quiet --depth 1 origin "$branch" || print_error "Could not reach GitHub (git fetch failed) — nothing was changed."
    old=$("${g[@]}" rev-parse HEAD)
    new=$("${g[@]}" rev-parse FETCH_HEAD)
    old_date=$("${g[@]}" log -1 --format=%cd --date=format:'%Y-%m-%d %H:%M' "$old")
    if [[ "$old" == "$new" ]]; then
        print_info "Already up to date: ${old:0:10} ($old_date)."
        return 0
    fi
    new_date=$("${g[@]}" log -1 --format=%cd --date=format:'%Y-%m-%d %H:%M' "$new")
    row_info "Installed" "${old:0:10}  ($old_date)"
    row_info "Available" "${new:0:10}  ($new_date)"
    origin=$("${g[@]}" remote get-url origin 2>/dev/null || true); origin=${origin%.git}
    if [[ "$origin" =~ ^https://github\.com/[^/]+/[^/]+$ ]]; then
        row_info "Changes" "$origin/compare/${old:0:12}...${new:0:12}"
    fi
    if ! "${g[@]}" diff --quiet "$old" "$new" -- requirements.txt; then
        req=true
        row_warn "Python packages" "requirements.txt changed — the venv is updated too"
    fi
    mapfile -t UPD_DBS < <(list_instance_dbs "$u")
    if [[ -z "${UPD_DBS[0]:-}" ]]; then UPD_DBS=(); fi
    row_info "Databases" "${#UPD_DBS[@]} (each is backed up, then updated with -u all)"
    echo ""
    if ! $apply; then
        if $INTERACTIVE; then
            ask_yes_no "Update Odoo now? The service stops during the update." n || return 0
        else
            echo "  Apply with:  sudo odoo-manage update-odoo --instance $u --yes"
            return 0
        fi
    fi

    update_backups "$u"
    update_guard_on
    if svc_active "$u"; then was_active=true; service_stop "$u"; fi
    print_step "Switching the source to ${new:0:10}..."
    if ! "${g[@]}" reset --quiet --hard "$new"; then
        update_rollback "$u" "$old" false 0 "$was_active"
        print_error "Could not switch the source — put back to ${old:0:10}, databases unchanged."
    fi
    if $req && ! pip_requirements "$u"; then
        update_rollback "$u" "$old" true 0 "$was_active"
        print_error "Python packages could not be installed — source put back to ${old:0:10}, databases unchanged."
    fi
    for i in "${!UPD_DBS[@]}"; do
        if ! odoo_update_db "$u" "${UPD_DBS[i]}" all; then
            update_rollback "$u" "$old" "$req" $((i + 1)) "$was_active"
            print_error "Update failed in '${UPD_DBS[i]}' — source back at ${old:0:10}, database(s) restored from the backups."
        fi
    done
    if $was_active; then
        systemctl start "${u}-server" || true
        if ! wait_active "$u" || ! wait_http "$u"; then
            update_rollback "$u" "$old" "$req" "${#UPD_DBS[@]}" true
            print_error "Odoo did not start after the update — source back at ${old:0:10}, database(s) restored."
        fi
        print_info "Service ${u}-server is running and answering."
    fi
    trap - INT TERM
    log_action "$u" "update-odoo $branch ${old:0:10} -> ${new:0:10} dbs=${UPD_DBS[*]}"
    print_info "Odoo $branch updated: ${old:0:10} ($old_date) → ${new:0:10} ($new_date)."
    if [[ ${#UPD_BKS[@]} -gt 0 ]]; then echo "    Backups taken before the update: ${UPD_BKS[*]}"; fi
}

# ─── Modules from odoo-addons (optional) ─────────────────────────────────────
# The project's own module repository (https://github.com/IbrahimAljuhani/odoo-addons),
# one branch per Odoo version. It is optional: nothing is downloaded until the
# user opens this list, and nothing is installed until they choose a module.
# - The branch is cloned (as the instance user) into /<inst>/custom/odoo-addons.
# - Listing only fetches: the code Odoo runs changes only during an install or an
#   update, which back up the databases first and roll back if anything fails.
# - Manifests are read as data (ast.literal_eval), never executed.
ADDONS_URL="${ODOO_MANAGE_ADDONS_URL:-https://github.com/IbrahimAljuhani/odoo-addons.git}"
ADDONS_PICK_FILE=""
addons_dir() { echo "/$1/custom/odoo-addons"; }
addons_git() { local u="$1"; shift; sudo -u "$u" git -C "$(addons_dir "$u")" "$@"; }

# addons_fetch <inst>: clone the first time, then fetch the version branch into
# FETCH_HEAD. The files Odoo uses are not changed.
addons_fetch() {
    local u="$1" v d
    v=$(inst_version "$u")
    [[ "$v" =~ ^[0-9]+\.0$ ]] || print_error "Unknown Odoo version for '$u'."
    d=$(addons_dir "$u")
    print_step "Reading odoo-addons (branch $v)..."
    if [ ! -d "$d/.git" ]; then
        [ ! -e "$d" ] || print_error "$d exists but is not a copy of odoo-addons — move it away first."
        sudo -u "$u" mkdir -p "/$u/custom"
        if ! sudo -u "$u" git clone --quiet --depth 1 --branch "$v" "$ADDONS_URL" "$d" 2>/dev/null; then
            rm -rf "$d"
            print_error "Could not download branch $v of odoo-addons (no internet, or no modules for Odoo $v yet). Nothing was changed."
        fi
    fi
    # Always read from ADDONS_URL, even if the copy was cloned from another address.
    addons_git "$u" remote set-url origin "$ADDONS_URL" 2>/dev/null || true
    addons_git "$u" fetch --quiet --depth 1 origin "$v" 2>/dev/null \
        || print_error "Could not reach odoo-addons on GitHub (git fetch failed). Nothing was changed."
}

# addons_catalog <inst> <ref>: one line per module at <ref>:
#   name, version, title, summary, installable (1/0), python deps, programs
#   separated by \x1f (unit separator): never collapsed, unlike tabs, when a field is empty
addons_catalog() {
    local u="$1" ref="$2" m py
    py=$(cat <<'PY'
import ast, sys
def clean(s, n):
    s = s if isinstance(s, str) else ""
    s = "".join(c if c >= " " and c != "\x7f" and not "\x80" <= c <= "\x9f" else " " for c in s)
    return " ".join(s.split())[:n]
blocks = sys.stdin.read().split("\n@@MODULE@@ ")[1:]
for b in blocks:
    name, _, text = b.partition("\n")
    try:
        m = ast.literal_eval(text)
        assert isinstance(m, dict)
    except Exception:
        continue
    ext = m.get("external_dependencies") if isinstance(m.get("external_dependencies"), dict) else {}
    lst = lambda v: ",".join(clean(x, 40) for x in v if isinstance(x, str)) if isinstance(v, list) else ""
    print("\x1f".join([name, clean(m.get("version"), 20), clean(m.get("name"), 60) or name,
                     clean(m.get("summary"), 110), "1" if m.get("installable", True) else "0",
                     lst(ext.get("python")), lst(ext.get("bin"))]))
PY
)
    while IFS= read -r m; do
        [[ "$m" =~ ^[a-z0-9_]+$ ]] || continue
        if addons_git "$u" cat-file -e "$ref:$m/__manifest__.py" 2>/dev/null; then
            printf '\n@@MODULE@@ %s\n' "$m"
            addons_git "$u" show "$ref:$m/__manifest__.py" 2>/dev/null | head -c 65536 || true
        fi
    done < <(addons_git "$u" ls-tree -d --name-only "$ref" 2>/dev/null || true) | python3 -I -c "$py"
}

# addons_state <db> <module…>: "name|state" lines for the given modules in one database
addons_state() {
    local db="$1"; shift
    local m list=""
    for m in "$@"; do list+="${list:+,}$(pg_lit "$m")"; done
    [[ -n "$list" ]] || return 0
    sudo -u postgres psql -d "$db" -tAc "SELECT name || '|' || state FROM ir_module_module WHERE name IN ($list)" 2>/dev/null || true
}

# addons_installed <inst> <module…>: "db|module" for every database where one is installed
addons_installed() {
    local u="$1" db l; shift
    while IFS= read -r db; do
        [[ -n "$db" ]] || continue
        while IFS= read -r l; do
            if [[ "$l" == *"|installed" || "$l" == *"|to upgrade" ]]; then echo "$db|${l%%|*}"; fi
        done < <(addons_state "$db" "$@")
    done < <(list_instance_dbs "$u")
    return 0
}

# cmd_addons_list <inst>: show the modules for this instance's Odoo version.
# Sets nothing; when ADDONS_PICK_FILE is set, the names are written there (menu).
cmd_addons_list() {
    local u="$1" ref=FETCH_HEAD cat=() line name ver title summ inst pydeps bins i=0 where upd head new
    require_instance "$u"
    print_section "Modules from odoo-addons — $u (Odoo $(inst_version "$u"))"
    echo -e "  ${DIM}Optional open-source modules by the author of this tool. Nothing is installed unless you choose it.${NC}"
    addons_fetch "$u"
    mapfile -t cat < <(addons_catalog "$u" "$ref")
    if [[ ${#cat[@]} -eq 0 ]]; then
        print_info "No modules for Odoo $(inst_version "$u") yet. See https://github.com/IbrahimAljuhani/odoo-addons"
        return 0
    fi
    head=$(addons_git "$u" rev-parse HEAD); new=$(addons_git "$u" rev-parse "$ref")
    local names=()
    for line in "${cat[@]}"; do names+=("${line%%$'\x1f'*}"); done
    declare -A at=()
    while IFS='|' read -r where name; do
        if [[ -n "$name" ]]; then at["$name"]+="${at[$name]:+, }$where"; fi
    done < <(addons_installed "$u" "${names[@]}")
    echo ""
    for line in "${cat[@]}"; do
        IFS=$'\x1f' read -r name ver title summ inst pydeps bins <<< "$line"
        i=$((i + 1))
        printf "  ${BOLD}%2d) %s${NC}  ${DIM}%s  v%s${NC}\n" "$i" "$title" "$name" "${ver:-?}"
        [[ -z "$summ" ]] || echo "      $summ"
        if [[ "$inst" != 1 ]]; then echo -e "      ${YELLOW}Not installable on this version yet.${NC}"
        elif [[ -n "${at[$name]:-}" ]]; then
            upd=""
            if [[ "$head" != "$new" ]] && ! addons_git "$u" diff --quiet "$head" "$new" -- "$name" 2>/dev/null; then upd="  ${YELLOW}(update available)${NC}"; fi
            echo -e "      ${GREEN}Installed in: ${at[$name]}${NC}$upd"
        else echo "      Not installed"; fi
        [[ -z "$pydeps$bins" ]] || echo -e "      ${DIM}Needs: ${pydeps:+Python $pydeps }${bins:+programs $bins}${NC}"
    done
    echo ""
    echo "  Install:  sudo odoo-manage addons --instance $u --install NAME[,NAME] (--db DB | --all)"
    echo "  Update:   sudo odoo-manage addons --instance $u --update"
    if [[ -n "${ADDONS_PICK_FILE:-}" ]]; then printf '%s\n' "${names[@]}" > "$ADDONS_PICK_FILE"; fi
    log_action "$u" "addons list"
}

# addons_path_ensure <inst>: add /<inst>/custom/odoo-addons to addons_path (once)
addons_path_ensure() {
    local u="$1" d cur
    d=$(addons_dir "$u"); cur=$(conf_get "$u" addons_path)
    [[ ",${cur// /}," == *",$d,"* ]] && return 0
    conf_set "$u" addons_path "${cur:+$cur,}$d"
    rm -f "$(conf_file "$u").bak"
    print_info "Added $d to addons_path."
}

# addons_need_check <inst> <catalog line>: the module's Python packages and programs exist
addons_need_check() {
    local u="$1" name pydeps bins x
    IFS=$'\x1f' read -r name _ _ _ _ pydeps bins <<< "$2"
    for x in ${pydeps//,/ }; do
        [[ "$x" =~ ^[A-Za-z0-9_.]+$ ]] || print_error "'$name' needs an unusual Python package name ('$x') — install it by hand."
        sudo -u "$u" "/$u/venv/bin/python" -I -c "import $x" 2>/dev/null \
            || print_error "'$name' needs the Python package '$x'. Install it first: sudo -u $u /$u/venv/bin/pip install $x — nothing was changed."
    done
    for x in ${bins//,/ }; do
        command -v "$x" >/dev/null 2>&1 || print_error "'$name' needs the program '$x' on the server (apt install …) — nothing was changed."
    done
    return 0
}

# cmd_addons_install <inst> <names> <db|--all>
cmd_addons_install() {
    local u="$1" mods="$2" target="$3" cat=() line m db head new found l was_active=false moved=false i
    local -A todo=()
    require_instance "$u"
    mods=$(tr -d ' ' <<< "$mods")
    [[ "$mods" =~ ^[a-z0-9_]+(,[a-z0-9_]+)*$ ]] || print_error "Give the module names separated by commas (e.g. --install name1,name2)."
    if [[ "$target" == --all ]]; then
        mapfile -t UPD_DBS < <(list_instance_dbs "$u")
        [[ -n "${UPD_DBS[0]:-}" ]] || UPD_DBS=()
    else
        [[ -n "$target" && "$(db_owner "$target")" == "$u" ]] || print_error "Database '$target' does not belong to instance '$u'."
        UPD_DBS=("$target")
    fi
    [[ ${#UPD_DBS[@]} -gt 0 ]] || print_error "Instance '$u' has no databases — create one first."

    print_section "Install modules from odoo-addons — $u"
    addons_fetch "$u"
    mapfile -t cat < <(addons_catalog "$u" FETCH_HEAD)
    for m in ${mods//,/ }; do
        found=""
        for line in "${cat[@]}"; do
            if [[ "${line%%$'\x1f'*}" == "$m" ]]; then found="$line"; fi
        done
        [[ -n "$found" ]] || print_error "'$m' is not in odoo-addons for Odoo $(inst_version "$u") (see: sudo odoo-manage addons --instance $u)."
        IFS=$'\x1f' read -r _ _ _ _ l _ _ <<< "$found"
        [[ "$l" == 1 ]] || print_error "'$m' is not installable on Odoo $(inst_version "$u") yet."
        addons_need_check "$u" "$found"
    done

    # Only the databases where a chosen module is missing; each gets only its missing ones.
    local dbs=()
    for db in "${UPD_DBS[@]}"; do
        local miss=""
        declare -A st=()
        while IFS='|' read -r m l; do
            if [[ -n "$m" ]]; then st["$m"]="$l"; fi
        done < <(addons_state "$db" ${mods//,/ })
        for m in ${mods//,/ }; do
            [[ "${st[$m]:-}" == installed ]] || miss+="${miss:+,}$m"
        done
        unset st
        if [[ -n "$miss" ]]; then dbs+=("$db"); todo["$db"]="$miss"
        else print_info "Already installed in '$db' — skipped."; fi
    done
    if [[ ${#dbs[@]} -eq 0 ]]; then print_info "Nothing to install."; return 0; fi
    UPD_DBS=("${dbs[@]}")

    # The files on disk follow the newest version of the branch. If modules from
    # odoo-addons are already installed and changed, they must be updated first.
    head=$(addons_git "$u" rev-parse HEAD); new=$(addons_git "$u" rev-parse FETCH_HEAD)
    if [[ "$head" != "$new" ]]; then
        local names=() changed=""
        for line in "${cat[@]}"; do names+=("${line%%$'\x1f'*}"); done
        while IFS='|' read -r db m; do
            [[ -n "$m" ]] || continue
            addons_git "$u" diff --quiet "$head" "$new" -- "$m" 2>/dev/null || changed+=" $m"
        done < <(addons_installed "$u" "${names[@]}")
        [[ -z "$changed" ]] || print_error "Installed modules from odoo-addons have a new version:${changed}. Update them first: sudo odoo-manage addons --instance $u --update"
        moved=true
    fi

    for db in "${UPD_DBS[@]}"; do row_info "$db" "install: ${todo[$db]}"; done
    echo ""
    update_backups "$u"
    update_guard_on
    if svc_active "$u"; then was_active=true; service_stop "$u"; fi
    if $moved; then addons_git "$u" reset --quiet --hard "$new"; fi
    addons_path_ensure "$u"
    for i in "${!UPD_DBS[@]}"; do
        if ! odoo_update_db "$u" "${UPD_DBS[i]}" "${todo[${UPD_DBS[i]}]}" -i; then
            if $moved; then addons_git "$u" reset --quiet --hard "$head" || true; fi
            update_rollback "$u" "" false $((i + 1)) "$was_active"
            print_error "Install failed in '${UPD_DBS[i]}' — database(s) restored from the backups taken just before."
        fi
    done
    if $was_active; then
        systemctl start "${u}-server" || true
        if ! wait_active "$u" || ! wait_http "$u"; then
            if $moved; then addons_git "$u" reset --quiet --hard "$head" || true; fi
            update_rollback "$u" "" false "${#UPD_DBS[@]}" true
            print_error "Odoo did not start after the install — database(s) restored from the backups."
        fi
        print_info "Service ${u}-server is running and answering."
    fi
    trap - INT TERM
    log_action "$u" "addons install $mods dbs=${UPD_DBS[*]} commit=${new:0:10}"
    print_info "Installed ($mods) in: ${UPD_DBS[*]}. You find them in Odoo under Apps."
    echo "    Backups taken before the install: ${UPD_BKS[*]}"
}

# cmd_addons_update <inst> <apply:true|false>: bring the modules from odoo-addons
# to the newest version of the branch and update them where they are installed.
cmd_addons_update() {
    local u="$1" apply="$2" head new d m db line cat=() names=() changed=() gone="" was_active=false i
    local -A todo=()
    require_instance "$u"
    d=$(addons_dir "$u")
    [ -d "$d/.git" ] || { print_info "odoo-addons is not used on '$u' — nothing to update."; return 0; }
    print_section "Update modules from odoo-addons — $u"
    addons_fetch "$u"
    head=$(addons_git "$u" rev-parse HEAD); new=$(addons_git "$u" rev-parse FETCH_HEAD)
    if [[ "$head" == "$new" ]]; then print_info "Already up to date (${head:0:10})."; return 0; fi

    mapfile -t cat < <(addons_catalog "$u" "$new")
    for line in "${cat[@]}"; do names+=("${line%%$'\x1f'*}"); done
    # Modules on disk now (old version), including ones removed from the branch
    while IFS= read -r m; do
        [[ "$m" =~ ^[a-z0-9_]+$ && -f "$d/$m/__manifest__.py" ]] || continue
        if [[ " ${names[*]} " != *" $m "* ]]; then names+=("$m"); gone+=" $m"; fi
    done < <(ls -1 "$d")
    while IFS='|' read -r db m; do
        [[ -n "$m" ]] || continue
        [[ " $gone " != *" $m "* ]] || print_error "'$m' was removed from odoo-addons but is installed in '$db'. Uninstall it in Odoo (Apps) first — nothing was changed."
        if ! addons_git "$u" diff --quiet "$head" "$new" -- "$m" 2>/dev/null; then
            todo["$db"]+="${todo[$db]:+,}$m"
        fi
    done < <(addons_installed "$u" "${names[@]}")

    row_info "On the server" "${head:0:10}  ($(addons_git "$u" log -1 --format=%cd --date=format:'%Y-%m-%d' "$head"))"
    row_info "Available" "${new:0:10}  ($(addons_git "$u" log -1 --format=%cd --date=format:'%Y-%m-%d' "$new"))"
    mapfile -t changed < <(addons_git "$u" diff --name-only "$head" "$new" | cut -d/ -f1 | sort -u | grep -E '^[a-z0-9_]+$' || true)
    row_info "Changed modules" "${changed[*]:-none}"
    UPD_DBS=("${!todo[@]}")
    if [[ ${#UPD_DBS[@]} -eq 0 ]]; then
        row_info "Databases" "none uses a changed module — only the files are updated"
    else
        for db in "${UPD_DBS[@]}"; do row_info "$db" "update: ${todo[$db]} (backed up first)"; done
    fi
    for line in "${cat[@]}"; do
        if [[ " ${changed[*]} " == *" ${line%%$'\x1f'*} "* ]]; then addons_need_check "$u" "$line"; fi
    done
    echo ""
    if ! $apply; then
        if $INTERACTIVE; then
            ask_yes_no "Update now?$([[ ${#UPD_DBS[@]} -gt 0 ]] && echo ' The service stops during the update.')" n || return 0
        else
            echo "  Apply with:  sudo odoo-manage addons --instance $u --update --yes"
            return 0
        fi
    fi

    if [[ ${#UPD_DBS[@]} -eq 0 ]]; then
        addons_git "$u" reset --quiet --hard "$new"
        log_action "$u" "addons update files ${head:0:10} -> ${new:0:10}"
        print_info "odoo-addons files updated to ${new:0:10}. No database needed an update."
        return 0
    fi
    update_backups "$u"
    update_guard_on
    if svc_active "$u"; then was_active=true; service_stop "$u"; fi
    addons_git "$u" reset --quiet --hard "$new"
    for i in "${!UPD_DBS[@]}"; do
        if ! odoo_update_db "$u" "${UPD_DBS[i]}" "${todo[${UPD_DBS[i]}]}"; then
            addons_git "$u" reset --quiet --hard "$head" || true
            update_rollback "$u" "" false $((i + 1)) "$was_active"
            print_error "Update failed in '${UPD_DBS[i]}' — modules back at ${head:0:10}, database(s) restored from the backups."
        fi
    done
    if $was_active; then
        systemctl start "${u}-server" || true
        if ! wait_active "$u" || ! wait_http "$u"; then
            addons_git "$u" reset --quiet --hard "$head" || true
            update_rollback "$u" "" false "${#UPD_DBS[@]}" true
            print_error "Odoo did not start after the update — modules back at ${head:0:10}, database(s) restored."
        fi
        print_info "Service ${u}-server is running and answering."
    fi
    trap - INT TERM
    log_action "$u" "addons update ${head:0:10} -> ${new:0:10} dbs=${UPD_DBS[*]}"
    print_info "Modules from odoo-addons updated to ${new:0:10} in: ${UPD_DBS[*]}"
    echo "    Backups taken before the update: ${UPD_BKS[*]}"
}

# Menu: list, then pick by number or name, then the database(s)
menu_addons() {
    local names=() sel m mods="" n
    ADDONS_PICK_FILE=$(mktemp)
    run_action cmd_addons_list "$CUR"
    mapfile -t names < "$ADDONS_PICK_FILE"; rm -f "$ADDONS_PICK_FILE"; ADDONS_PICK_FILE=""
    [[ $LAST_RC -eq 0 && ${#names[@]} -gt 0 ]] || return 0
    read -rp "  Numbers or names to install, comma-separated (Enter to go back): " sel || sel=""
    sel=$(tr -d ' ' <<< "$sel")
    [[ -n "$sel" ]] || return 0
    for m in ${sel//,/ }; do
        if [[ "$m" =~ ^[0-9]+$ ]]; then
            (( m >= 1 && m <= ${#names[@]} )) || { print_warn "No module number $m."; return 0; }
            m="${names[$((m - 1))]}"
        fi
        mods+="${mods:+,}$m"
    done
    echo "    a) All databases of '$CUR'   o) One database"
    read -rp "  Choice [o]: " n || n=""
    if [[ "${n:-o}" == a ]]; then PICKED_DB="--all"
    else PICKED_DB=""; pick_db || return 0; fi
    if ask_yes_no "Install '$mods' in $([[ "$PICKED_DB" == --all ]] && echo 'all databases' || echo "'$PICKED_DB'")? Backed up first; the service stops during the install." n; then
        run_action cmd_addons_install "$CUR" "$mods" "$PICKED_DB"
    fi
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
    elif is_hashed "$v"; then row_ok "Master password" "set, stored hashed"
    elif (( ${#v} >= 16 )); then row_warn "Master password" "stored in plain text — sudo odoo-manage master-password --instance $u --hash"
    else row_warn "Master password" "short — change it (menu 6 → 4)"; fi

    v=$(conf_get "$u" list_db | tr '[:upper:]' '[:lower:]')
    if [ -f "${DBM_STATE_PREFIX}$u" ]; then
        row_warn "Database manager" "OPEN for $(dbm_state_get "$u" ip) until $(date -d "@$(dbm_state_get "$u" until)" '+%H:%M') (temporary)"
    elif [[ "$v" == "false" || "$v" == "0" ]]; then row_ok "Database manager" "disabled (list_db = False)"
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
        cmd_login_limit "$u" status
    else
        row_warn "Odoo port exposure" "direct on $iface:$(conf_get "$u" http_port), no Nginx/TLS"
    fi

    if command -v ufw &>/dev/null && ufw status 2>/dev/null | grep -c "Status: active" >/dev/null; then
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
    server_security_rows
    echo ""
}

# Server-wide checks (report only — nothing is changed; SSH settings are never
# touched automatically, a mistake there locks the admin out).
SERVER_PREP_DOC="docs/server-preparation.md"
server_security_rows() {
    local sshd_t v kbd auto reboot cronhits swap_b tz pkgs
    echo ""
    echo -e "  ${BOLD}Server${NC}  ${DIM}(how to fix: $SERVER_PREP_DOC)${NC}"

    # Effective SSH settings (sshd -T resolves sshd_config.d/ and defaults).
    sshd_t=$(sshd -T 2>/dev/null || true)
    if [[ -n "$sshd_t" ]]; then
        v=$(awk '$1 == "passwordauthentication" {print $2}' <<< "$sshd_t")
        kbd=$(awk '$1 == "kbdinteractiveauthentication" {print $2}' <<< "$sshd_t")
        if [[ "$v" == no && "$kbd" != yes ]]; then row_ok "SSH login" "keys only (passwords refused)"
        else row_warn "SSH login" "passwords accepted — use SSH keys and set PasswordAuthentication no"; fi
        v=$(awk '$1 == "permitrootlogin" {print $2}' <<< "$sshd_t")
        case "$v" in
            no)                                  row_ok   "SSH root login" "refused" ;;
            prohibit-password|without-password)  row_ok   "SSH root login" "keys only" ;;
            forced-commands-only)                row_ok   "SSH root login" "forced commands only" ;;
            *)                                   row_bad  "SSH root login" "allowed with a password — set PermitRootLogin no" ;;
        esac
    else
        row_info "SSH" "settings could not be read (sudo sshd -T) — not checked"
    fi

    if systemctl is-active --quiet fail2ban 2>/dev/null; then
        if fail2ban-client status sshd >/dev/null 2>&1; then
            row_ok "fail2ban" "active, sshd jail on ($(fail2ban-client status sshd 2>/dev/null | awk -F: '/Currently banned/ {gsub(/[[:space:]]/, "", $2); print $2}') banned now)"
        else row_warn "fail2ban" "active, but no sshd jail"; fi
    elif command -v fail2ban-client >/dev/null 2>&1; then row_warn "fail2ban" "installed but not running"
    else row_warn "fail2ban" "not installed (sudo apt install fail2ban)"; fi

    auto=$(apt-config dump 2>/dev/null | sed -nE 's/^APT::Periodic::Unattended-Upgrade "([0-9]+)";/\1/p' | tail -n 1)
    if dpkg -s unattended-upgrades >/dev/null 2>&1 && [[ "${auto:-0}" != 0 ]]; then
        reboot=$(apt-config dump 2>/dev/null | sed -nE 's/^Unattended-Upgrade::Automatic-Reboot "([a-z]+)";/\1/p' | tail -n 1)
        if [[ "$reboot" == true ]]; then
            v=$(apt-config dump 2>/dev/null | sed -nE 's/^Unattended-Upgrade::Automatic-Reboot-Time "([^"]*)";/\1/p' | tail -n 1)
            row_ok "Security updates" "automatic, reboot when needed at ${v:-02:00}"
        else
            row_ok "Security updates" "automatic (reboot by hand when 'Reboot needed' shows)"
        fi
    else
        row_warn "Security updates" "not automatic — sudo apt install unattended-upgrades"
    fi

    # A cron job that upgrades and reboots every day fights unattended-upgrades
    # for the apt lock and restarts Odoo daily even when nothing needs it.
    cronhits=$( { crontab -l -u root 2>/dev/null; cat /etc/crontab /etc/cron.d/* 2>/dev/null; } \
                | grep -vE '^[[:space:]]*#' \
                | grep -E 'apt(-get)?[[:space:]].*upgrade|(^|[;&|[:space:]/])(reboot|shutdown[[:space:]]+-r)([[:space:];&|]|$)' | head -n 1 || true)
    if [[ -n "$cronhits" ]]; then row_warn "Cron upgrade/reboot" "a cron job upgrades or reboots the server — use unattended-upgrades instead"
    else row_ok "Cron upgrade/reboot" "none"; fi

    if [ -f /var/run/reboot-required ]; then
        pkgs=$(sort -u /var/run/reboot-required.pkgs 2>/dev/null | head -n 3 | paste -sd, - || true)
        row_warn "Reboot needed" "updates wait for a reboot${pkgs:+ ($pkgs)}"
    else
        row_ok "Reboot needed" "no"
    fi

    swap_b=$(free -b | awk '/^Swap:/ {print $2}')
    if (( ${swap_b:-0} > 0 )); then row_ok "Swap" "$(human_size "$swap_b")"
    else row_warn "Swap" "none — Odoo processes are killed when RAM runs out"; fi

    tz=$(timedatectl show -p Timezone --value 2>/dev/null || cat /etc/timezone 2>/dev/null || echo '?')
    row_info "Timezone" "$tz (backup times and logs use it)"
    echo ""
    row_info "Odoo security alerts" "check with: sudo odoo-manage alerts (reads odoo.ia.sa)"
    return 0
}

# ─────────────────────────────────────────────────────────────────────────────
#  Security alerts — news.json from the project website
# ─────────────────────────────────────────────────────────────────────────────
# Fetched only when the user runs `alerts` (never by status, cron or timers).
# The file is read as data and never executed; its texts are stripped of control
# characters, and the fix shown is built here, not taken from the file.
NEWS_URL="${ODOO_MANAGE_NEWS_URL:-https://odoo.ia.sa/news.json}"

cmd_alerts() {   # cmd_alerts [instance]
    local only="${1:-}" u json py pairs=() insts=()
    if [[ -n "$only" ]]; then require_instance "$only"; insts=("$only")
    else mapfile -t insts < <(detect_instances); fi
    # name=version=time of the newest commit in the instance's Odoo source
    # (compared with the alert's fixed_in to tell whether the fix is in).
    for u in "${insts[@]}"; do
        pairs+=("$u=$(inst_version "$u")=$(sudo -u "$u" git -C "/$u/${u}-server" log -1 --format=%ct 2>/dev/null || true)")
    done

    print_section "Odoo security alerts — odoo.ia.sa"
    print_step "Reading $NEWS_URL (nothing about this server is sent)..."
    json=$(curl -fsSL --proto '=https,file' --proto-redir '=https' --max-time 20 --max-filesize 1000000 "$NEWS_URL") \
        || print_error "Could not read the alerts (no internet?). Nothing was changed. Read them at https://odoo.ia.sa/en/news/"
    echo ""

    py=$(cat <<'PY'
import json, os, sys, textwrap
from datetime import datetime, timedelta, timezone
today = sys.argv[1]
insts = []
for a in sys.argv[2:]:
    n, v, t = (a.split("=", 2) + ["", ""])[:3]
    insts.append((n, v, int(t) if t.isdigit() else None))

def fix_time(s):
    # fixed_in value: "YYYY-MM-DDTHH:MM:SSZ" (time the fix reached the branch),
    # or "YYYY-MM-DD" (then only code from the next day on counts as fixed).
    s = clean(s, 30)
    try:
        if len(s) == 10:
            d = datetime.strptime(s, "%Y-%m-%d").replace(tzinfo=timezone.utc) + timedelta(days=1)
        else:
            d = datetime.fromisoformat(s.replace("Z", "+00:00"))
            d = d if d.tzinfo else d.replace(tzinfo=timezone.utc)
        return d.timestamp()
    except (ValueError, OverflowError):
        return None

def day(ts):
    return datetime.fromtimestamp(ts, timezone.utc).strftime("%Y-%m-%d")
G, Y, R, B, D, N = (os.environ.get(k, "") for k in ("C_G", "C_Y", "C_R", "C_B", "C_D", "C_N"))
SITE = "https://odoo.ia.sa/"

def clean(s, n=400):
    # Texts come from the network: drop control characters (terminal escapes)
    s = s if isinstance(s, str) else ""
    s = "".join(c for c in s if c >= " " and c != "\x7f" and not "\x80" <= c <= "\x9f")
    return s[:n]

def en(v):
    return clean(v.get("en") if isinstance(v, dict) else v)

try:
    items = json.load(sys.stdin)["items"]
    assert isinstance(items, list)
except Exception:
    print(f"  {R}❌{N} The alerts file is not in the expected format. Nothing to show.")
    print(f"     Read the alerts at {SITE}en/news/")
    sys.exit(3)

shown = hits = 0
pad = " " * 6
for it in items:
    if not isinstance(it, dict) or it.get("type") not in ("security", "addon"):
        continue
    if it.get("status") != "active":
        continue
    exp = clean(it.get("expires"), 10)
    if exp and exp < today:
        continue
    affected = it.get("odoo_affected")
    fixed = it.get("fixed_in") if isinstance(it.get("fixed_in"), dict) else {}
    patched, unknown = [], []
    if isinstance(affected, list) and affected:
        vers = sorted({clean(v, 10) for v in affected})
        mine = []
        for n, v, t in insts:
            if v not in vers:
                continue
            ft = fix_time(fixed.get(v)) if v in fixed else None
            if ft is not None and t is not None and t >= ft:
                patched.append((n, v, t))      # the instance's code is newer than the fix
            else:
                mine.append((n, v))
                if ft is None:
                    unknown.append(n)
        icon = f"{R}❌{N}" if mine else f"{G}✅{N}"
    else:
        vers, mine, icon = [], None, f"{Y}⚠️ {N}"
    meta = [clean(it.get("severity"), 10).upper() or "INFO"]
    cves = [clean(c, 30) for c in (it.get("cves") or []) if isinstance(c, str)]
    if cves:
        meta.append(", ".join(cves))
    if clean(it.get("date"), 10):
        meta.append("published " + clean(it.get("date"), 10))
    url = en(it.get("url"))
    if not url.startswith(SITE):
        url = SITE + "en/news/"

    print(f"  {icon} {B}{en(it.get('title'))}{N}")
    print(f"{pad}{' · '.join(meta)}")
    summary = en(it.get("summary"))
    if summary:
        print(D + textwrap.fill(summary, 66, initial_indent=pad, subsequent_indent=pad) + N)
    if mine is None:
        print(f"{pad}Affects you only if you use the tool it names.")
    else:
        for n, v, t in patched:
            print(f"{pad}{G}Fixed:{N}   {n} (Odoo {v}) — its Odoo code dates from {day(t)}, after the fix")
        if mine:
            hits += 1
            print(f"{pad}{R}Affects:{N} " + ", ".join(f"{n} (Odoo {v})" for n, v in mine))
            for n, _ in mine:
                print(f"{pad}Fix:     sudo odoo-manage update-odoo --instance {n}   (shows what is new first)")
            if unknown:
                print(f"{pad}{D}No fix date published for this version yet, so updating is the safe choice.{N}")
        elif not patched:
            print(f"{pad}Does not affect your instances (it concerns Odoo {', '.join(vers)}).")
    print(f"{pad}Details: {url}")
    print()
    shown += 1

if shown == 0:
    print(f"  {G}✅{N} No active security alerts.")
elif hits:
    print(f"  {R}{hits} alert(s) affect your instances.{N} Run the Fix command, read what it shows, then add --yes.")
else:
    print(f"  {G}✅{N} No active alert affects your Odoo versions.")
PY
)
    printf '%s' "$json" | C_G="$(printf '%b' "$GREEN")" C_Y="$(printf '%b' "$YELLOW")" C_R="$(printf '%b' "$RED")" \
        C_B="$(printf '%b' "$BOLD")" C_D="$(printf '%b' "$DIM")" C_N="$(printf '%b' "$NC")" \
        python3 -I -c "$py" "$(date +%F)" "${pairs[@]}" \
        || print_error "Could not read the alerts file."
    log_action "${only:-all}" "alerts"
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

# The config keeps the master password hashed (pbkdf2-sha512, the format Odoo
# writes itself when the password is changed in the database manager). Anyone
# who can read the config then cannot read the password. The plain text stays
# only in the root-only secrets file.
# - It runs as the instance user, never as root: the venv belongs to that user, so
#   root must not run code from it.
# - The password goes through stdin, never the command line (visible in ps).
HASH_PY='import sys
from passlib.context import CryptContext
pw = sys.stdin.read()
ctx = CryptContext(schemes=["pbkdf2_sha512"], pbkdf2_sha512__rounds=600000)
h = ctx.hash(pw)
assert pw and ctx.verify(pw, h) and h.startswith("$pbkdf2-sha512$")
print(h)'
hash_master_password() {   # hash_master_password <instance> <plain> → prints the hash, or fails
    local u="$1"
    printf '%s' "$2" | sudo -u "$u" "/$u/venv/bin/python" -I -c "$HASH_PY" 2>/dev/null
}
is_hashed() { [[ "$1" == \$pbkdf2-sha512\$* ]]; }

cmd_master_password() {   # cmd_master_password <instance> [hash]
    local u="$1" only_hash="${2:-}" pw cur h
    require_instance "$u"
    if [[ "$only_hash" == hash ]]; then
        # Same password, stored hashed instead of in plain text.
        cur=$(conf_get "$u" admin_passwd)
        if is_hashed "$cur"; then print_info "The master password of '$u' is already stored hashed."; return 0; fi
        [[ -n "$cur" && "$cur" != admin ]] || print_error "No master password set — generate one: sudo odoo-manage master-password --instance $u"
        h=$(hash_master_password "$u" "$cur") || print_error "Could not hash the password (passlib missing in /$u/venv?) — nothing changed."
        conf_set "$u" admin_passwd "$h"
        rm -f "$(conf_file "$u").bak"   # the backup copy would keep the plain text
        service_restart "$u"
        log_action "$u" "master password hashed"
        print_security "The master password of '$u' is now stored hashed. It is unchanged: keep using the one you have."
        grep -qF "instance='$u'" "$SECRETS_FILE" 2>/dev/null \
            || print_warn "It is not in $SECRETS_FILE — make sure you have it saved somewhere safe."
        return 0
    fi
    pw=$(gen_password)
    if h=$(hash_master_password "$u" "$pw"); then
        conf_set "$u" admin_passwd "$h"
    else
        print_warn "Could not hash the password (passlib missing?) — stored in plain text."
        conf_set "$u" admin_passwd "$pw"
    fi
    rm -f "$(conf_file "$u").bak"
    secrets_append "$(date '+%Y-%m-%d %H:%M:%S')  instance='$u'  master_password='$pw'  (changed by odoo-manage)"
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

# ─── Login rate limit (Nginx limit_req) ──────────────────────────────────────
# Slows password guessing. Each visitor IP may send LL_BURST login POSTs at once,
# then <rate> per minute. This covers login, the 2FA code, sign-up, password
# reset and API login. Page loads (GET) are never counted. The blocks live
# between markers in the instance's own site file, so deleting the instance
# removes them too. install_odoo.sh writes the same blocks.
LL_MARK="odoo-manage login-limit"
LL_BURST=10
ll_name() { echo "${1//-/_}"; }   # Nginx variable names cannot contain "-"
ll_rate() {
    sed -nE "s/^limit_req_zone .* zone=odoo_login_$(ll_name "$1"):[0-9]+m rate=([0-9]+)r\/m;.*/\1/p" \
        "/etc/nginx/sites-available/$1" 2>/dev/null | head -n 1 || true
}

ll_write_blocks() {   # ll_write_blocks <instance> <upstream> <rate> <dir>
    local n up="$2" rate="$3" d="$4" port
    n=$(ll_name "$1")
    printf '%s\n' \
        "# $LL_MARK BEGIN — slows password guessing (POSTs only, per visitor IP)" \
        "map \$request_method \$odoo_login_key_$n {" \
        "    POST    \$binary_remote_addr;" \
        "    default \"\";" \
        "}" \
        "limit_req_zone \$odoo_login_key_$n zone=odoo_login_$n:10m rate=${rate}r/m;" \
        "# $LL_MARK END" > "$d/top"
    for port in 443 80; do
        {
            printf '%s\n' \
                "    # $LL_MARK BEGIN — login, 2FA code, sign-up, password reset, API login" \
                '    location ~ ^((/[a-z][a-z](_[A-Za-z0-9@]+)?)?/web/(login(/totp)?|signup|reset_password|session/authenticate)|/xmlrpc(/2)?/common)/?$ {' \
                "        limit_req zone=odoo_login_$n burst=$LL_BURST nodelay;" \
                '        limit_req_status 429;' \
                '        error_page 429 = @odoo_login_limited;' \
                "        proxy_pass http://$up;" \
                '        proxy_http_version 1.1;' \
                '        proxy_set_header Host $host;' \
                '        proxy_set_header X-Real-IP $remote_addr;' \
                '        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;' \
                '        proxy_set_header X-Forwarded-Proto $scheme;' \
                '        proxy_read_timeout 600;'
            # Same as this server's "location /": the HTTPS server adds its own
            # security headers, so Odoo's copies are dropped there only.
            [[ "$port" == 443 ]] && printf '%s\n' \
                '        proxy_set_header X-Forwarded-Host $host;' \
                '        proxy_hide_header X-Powered-By;' \
                '        proxy_hide_header Server;' \
                '        proxy_hide_header X-Frame-Options;' \
                '        proxy_hide_header X-Content-Type-Options;'
            printf '%s\n' \
                '    }' \
                '    location @odoo_login_limited {' \
                '        default_type text/plain;' \
                '        return 429 "Too many login attempts from your address. Wait a minute and try again.\n";' \
                '    }' \
                "    # $LL_MARK END"
        } > "$d/loc$port"
    done
}

# ll_insert <site> <dir>: print the site with the blocks added — the zone before
# the first server, the locations before each server's "location /".
ll_insert() {
    awk -v d="$2" '
        function put(f,   l) { while ((getline l < f) > 0) print l; close(f) }
        !top && (/^# ── HTTPS/ || /^server[[:space:]]*[{]/)    { put(d "/top"); top = 1 }
        /^[[:space:]]*server[[:space:]]*[{]/                   { srv = "" }
        /^[[:space:]]*listen[[:space:]]+(\[::\]:)?443[^0-9]/   { srv = "443" }
        /^[[:space:]]*listen[[:space:]]+(\[::\]:)?80[^0-9]/    { if (srv == "") srv = "80" }
        /^[[:space:]]*location[[:space:]]+\/[[:space:]]*[{]/   { put(d "/loc" (srv == "443" ? "443" : "80")); n++ }
        { print }
        END { exit (n > 0 && top ? 0 : 3) }' "$1"
}

ll_remove() {   # ll_remove <site>: print the site without the marked blocks
    awk -v m="$LL_MARK" '
        index($0, m " BEGIN") { skip = 1; next }
        skip { if (index($0, m " END")) skip = 0; next }
        { print }' "$1"
}

cmd_login_limit() {   # cmd_login_limit <instance> <on|off|status> [per-minute]
    local u="$1" mode="$2" rate="${3:-}" site cur up d bak
    require_instance "$u"
    site="/etc/nginx/sites-available/$u"
    cur=$(ll_rate "$u")
    if [[ "$mode" == status ]]; then
        if [ ! -f "$site" ]; then row_info "Login rate limit" "not available (no Nginx)"
        elif [[ -n "$cur" ]]; then row_ok "Login rate limit" "on: $LL_BURST at once, then $cur per minute per IP"
        else row_warn "Login rate limit" "off — sudo odoo-manage login-limit --instance $u"; fi
        return 0
    fi
    [ -f "$site" ] || print_error "'$u' has no Nginx site. The limit works only through Nginx."
    print_section "Login rate limit — $u"
    if [[ "$mode" == off ]]; then
        if [[ -z "$cur" ]]; then print_info "Already off."; return 0; fi
    else
        rate="${rate:-${cur:-10}}"
        [[ "$rate" =~ ^[0-9]+$ ]] && (( rate >= 2 && rate <= 600 )) \
            || print_error "--rate must be the attempts per minute, from 2 to 600."
        if [[ "$rate" == "$cur" ]]; then print_info "Already on: $LL_BURST at once, then $cur per minute per IP."; return 0; fi
        up=$(sed -nE 's/^upstream[[:space:]]+([A-Za-z0-9_]+)[[:space:]]*[{].*/\1/p' "$site" | head -n 1)
        [[ -n "$up" ]] || print_error "Could not read the Odoo upstream from $site."
        # Behind the Cloudflare lock without the real-IP file, every visitor
        # would share Cloudflare's addresses and the same limit.
        if ufw status 2>/dev/null | grep -cE '^(80|443)/tcp( \(v6\))?[[:space:]]+ALLOW( IN)?[[:space:]]+[0-9a-fA-F:.]+/[0-9]+' >/dev/null \
           && [ ! -f "$CF_REALIP_CONF" ]; then
            print_error "Cloudflare lock without the real-IP configuration — run 'sudo odoo-manage cf-refresh' first."
        fi
    fi

    d=$(mktemp -d); bak=$(mktemp)
    cp "$site" "$bak"
    ll_remove "$bak" > "$d/clean"
    if [[ "$mode" == off ]]; then
        cat "$d/clean" > "$site"
    else
        ll_write_blocks "$u" "$up" "$rate" "$d"
        if ! ll_insert "$d/clean" "$d" > "$d/new"; then
            rm -rf "$d" "$bak"
            print_error "No 'location /' block in $site (site not created by install_odoo.sh?) — nothing changed."
        fi
        cat "$d/new" > "$site"
    fi
    rm -rf "$d"
    if ! nginx -t >/dev/null 2>&1; then
        cat "$bak" > "$site"; rm -f "$bak"
        print_error "Nginx rejected the change — site restored, nothing changed."
    fi
    rm -f "$bak"
    systemctl reload nginx
    if [[ "$mode" == off ]]; then
        print_warn "Login rate limit of '$u' is OFF."
        log_action "$u" "login-limit off"
    else
        print_security "Login rate limit of '$u' is ON: $LL_BURST attempts at once, then $rate per minute per visitor IP."
        print_info "A blocked visitor gets HTTP 429 and can try again a few seconds later. Normal browsing is not counted."
        log_action "$u" "login-limit on rate=$rate"
    fi
}

# ─── Database manager (/web/database), opened temporarily for one IP ─────────
# install_odoo.sh blocks /web/database in Nginx. "Open" lets one IP through for
# a limited time (and turns list_db on if it was off); a persistent systemd
# timer closes it again — also after a reboot.
DBM_STATE_PREFIX="$MANIFEST_DIR/.dbmanager_"
dbm_unit() { echo "odoo-dbmanager-close-$1"; }
dbm_state_get() { sed -nE "s/^${2}=//p" "${DBM_STATE_PREFIX}$1" 2>/dev/null | head -n 1; }

# dbm_rewrite <site> <443|80|any> <body file>: replace the body of the
# "location ~* ^/web/database" block(s) in the server listening on that port.
dbm_rewrite() {
    local site="$1" want="$2" body="$3" tmp
    tmp=$(mktemp)
    if ! awk -v want="$want" -v body="$body" '
        /^[[:space:]]*server[[:space:]]*[{]/                   { srv = "" }
        /^[[:space:]]*listen[[:space:]]+(\[::\]:)?443[^0-9]/   { srv = "443" }
        /^[[:space:]]*listen[[:space:]]+(\[::\]:)?80[^0-9]/    { if (srv == "") srv = "80" }
        skip { if ($0 ~ /^[[:space:]]*[}][[:space:]]*$/) { skip = 0; print }; next }
        /^[[:space:]]*location[[:space:]]+~[*][[:space:]]+\^\/web\/database[[:space:]]*[{]/ && (want == "any" || srv == want) {
            print
            while ((getline line < body) > 0) print line
            close(body); skip = 1; n++; next
        }
        { print }
        END { exit (n > 0 ? 0 : 3) }' "$site" > "$tmp"; then
        rm -f "$tmp"; return 3
    fi
    cat "$tmp" > "$site"; rm -f "$tmp"
}

dbm_close() {   # dbm_close <instance>
    local u="$1" site="/etc/nginx/sites-available/$1" state="${DBM_STATE_PREFIX}$1" unit body bak listdb="" was_open=false
    unit=$(dbm_unit "$u")
    if [ -f "$site" ] && grep -q 'odoo-manage db-manager: OPEN' "$site"; then
        was_open=true
        body=$(mktemp); bak=$(mktemp)
        printf '%s\n' \
            "        # Plain-text body: Nginx's default error page names the server software" \
            '        default_type text/plain;' \
            '        return 403 "403 Forbidden\n";' > "$body"
        cp "$site" "$bak"
        dbm_rewrite "$site" any "$body" || true
        rm -f "$body"
        if nginx -t >/dev/null 2>&1; then
            systemctl reload nginx; rm -f "$bak"
        else
            cat "$bak" > "$site"; rm -f "$bak"
            print_error "Nginx rejected the closed configuration — the database manager is still OPEN; check $site."
        fi
    fi
    if [ -f "$state" ]; then
        was_open=true
        listdb=$(dbm_state_get "$u" listdb)
        if [[ "$listdb" == off ]]; then
            conf_set "$u" list_db False
            if svc_active "$u"; then service_restart "$u"; fi
        fi
        rm -f "$state"
    fi
    if [ -f "/etc/systemd/system/$unit.timer" ]; then
        systemctl disable --now "$unit.timer" >/dev/null 2>&1 || true
        rm -f "/etc/systemd/system/$unit.timer" "/etc/systemd/system/$unit.service"
        systemctl daemon-reload
    fi
    if $was_open; then
        log_action "$u" "db-manager closed"
        print_security "Database manager of '$u' is CLOSED (/web/database blocked by Nginx$([[ "$listdb" == off ]] && echo ', list_db = False' || true))."
    else
        print_info "Database manager of '$u' is already closed."
    fi
}

# cmd_db_manager <instance> <open|close|status> [minutes] [ip]
cmd_db_manager() {
    local u="$1" action="$2" minutes="${3:-15}" ip="${4:-}" site state listen=80 scheme=http
    local upstream until until_txt body bak listdb_was=on lv unit dom
    require_instance "$u"
    site="/etc/nginx/sites-available/$u"; state="${DBM_STATE_PREFIX}$u"
    case "$action" in
        status)
            if [ -f "$state" ]; then
                row_warn "Database manager" "OPEN for $(dbm_state_get "$u" ip) until $(date -d "@$(dbm_state_get "$u" until)" '+%Y-%m-%d %H:%M')"
            else
                row_ok "Database manager" "closed"
            fi
            return 0 ;;
        close) dbm_close "$u"; return 0 ;;
        open)  ;;
        *)     print_error "Use --open, --close or --status." ;;
    esac

    [ -f "$site" ] || print_error "'$u' has no Nginx site: its database manager is reached directly on port $(conf_get "$u" http_port) and controlled only by list_db (odoo-manage list-db)."
    [[ "$minutes" =~ ^[0-9]+$ ]] && (( minutes >= 5 && minutes <= 120 )) || print_error "--minutes must be between 5 and 120."
    # The IP of this SSH session (the browser usually has the same one).
    [[ -n "$ip" ]] || ip=$(who -m 2>/dev/null | sed -nE 's/.*\(([0-9a-fA-F:.]+)\).*/\1/p' | head -n 1)
    [[ "$ip" =~ ^[0-9a-fA-F:.]+$ && "$ip" == *[.:]* ]] \
        || print_error "Could not detect your IP address — pass the address your browser uses with --ip."
    # Behind the Cloudflare lock Nginx must see the visitor's IP, not Cloudflare's.
    if ufw status 2>/dev/null | grep -cE '^(80|443)/tcp( \(v6\))?[[:space:]]+ALLOW( IN)?[[:space:]]+[0-9a-fA-F:.]+/[0-9]+' >/dev/null \
       && [ ! -f "$CF_REALIP_CONF" ]; then
        print_error "Cloudflare lock without the real-IP configuration — run 'sudo odoo-manage cf-refresh' first."
    fi
    if [[ -n "$(inst_cert "$u")" ]]; then listen=443; scheme=https; fi
    upstream=$(sed -nE 's/^upstream[[:space:]]+([A-Za-z0-9_]+)[[:space:]]*[{].*/\1/p' "$site" | head -n 1)
    [[ -n "$upstream" ]] || print_error "Could not read the Odoo upstream from $site."

    # Opened again (new IP / time): keep the list_db state saved the first time.
    if [ -f "$state" ]; then
        listdb_was=$(dbm_state_get "$u" listdb)
    else
        lv=$(conf_get "$u" list_db | tr '[:upper:]' '[:lower:]')
        if [[ "$lv" == false || "$lv" == 0 ]]; then listdb_was=off; fi
    fi
    until=$(( $(date +%s) + minutes * 60 ))
    until_txt=$(date -d "@$until" '+%Y-%m-%d %H:%M')

    body=$(mktemp); bak=$(mktemp)
    printf '%s\n' \
        "        # odoo-manage db-manager: OPEN for $ip until $until_txt — closes automatically" \
        "        allow $ip;" \
        '        deny all;' \
        "        proxy_pass http://$upstream;" \
        '        proxy_http_version 1.1;' \
        '        proxy_set_header Host $host;' \
        '        proxy_set_header X-Real-IP $remote_addr;' \
        '        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;' \
        '        proxy_set_header X-Forwarded-Proto $scheme;' \
        '        proxy_set_header X-Forwarded-Host $host;' \
        '        proxy_read_timeout 3600;' \
        '        proxy_send_timeout 3600;' \
        '        client_max_body_size 4G;' > "$body"
    cp "$site" "$bak"
    if ! dbm_rewrite "$site" "$listen" "$body"; then
        rm -f "$body" "$bak"
        print_error "No /web/database block for port $listen in $site (site not created by install_odoo.sh?)."
    fi
    rm -f "$body"
    if ! nginx -t >/dev/null 2>&1; then
        cat "$bak" > "$site"; rm -f "$bak"
        print_error "Nginx rejected the change — site restored, nothing opened."
    fi
    rm -f "$bak"
    systemctl reload nginx

    if [[ "$listdb_was" == off && ! -f "$state" ]]; then
        conf_unset "$u" list_db
        if svc_active "$u"; then service_restart "$u"; fi
    fi
    printf 'ip=%s\nuntil=%s\nlistdb=%s\n' "$ip" "$until" "$listdb_was" > "$state"
    chmod 600 "$state"

    # Close automatically. Persistent=true: after a reboot a missed close runs at once.
    install_tool_copy
    unit=$(dbm_unit "$u")
    cat > "/etc/systemd/system/$unit.service" <<EOF
[Unit]
Description=Close the Odoo database manager of $u (odoo-manage)

[Service]
Type=oneshot
ExecStart=$TOOL_BIN db-manager --instance $u --close
EOF
    cat > "/etc/systemd/system/$unit.timer" <<EOF
[Unit]
Description=Close the Odoo database manager of $u at $until_txt

[Timer]
OnCalendar=$(date -d "@$until" '+%Y-%m-%d %H:%M:%S')
Persistent=true
AccuracySec=5s

[Install]
WantedBy=timers.target
EOF
    systemctl daemon-reload
    systemctl enable "$unit.timer" >/dev/null 2>&1
    systemctl restart "$unit.timer"

    log_action "$u" "db-manager open ip=$ip until=$until_txt"
    dom=$(inst_domain "$u")
    print_security "Database manager of '$u' is OPEN for $ip until $until_txt (closes automatically)."
    echo "    Open      : $scheme://$dom/web/database/manager"
    echo "    Close now : sudo odoo-manage db-manager --instance $u --close"
    echo "    403 Forbidden? Your browser uses another IP (e.g. IPv6) — open again with --ip <that address>."
    echo "    Large backups: uploads through Cloudflare stop at 100 MB — use 'odoo-manage import' instead."
    if [[ "$scheme" == http ]]; then
        print_warn "No SSL: the master password travels unencrypted — use this only from a trusted network."
    fi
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
        local dbm; dbm=$(dbm_unit "$u")
        if [ -f "/etc/systemd/system/$dbm.timer" ]; then
            systemctl disable --now "$dbm.timer" >/dev/null 2>&1 || true
            rm -f "/etc/systemd/system/$dbm.timer" "/etc/systemd/system/$dbm.service"
            systemctl daemon-reload
        fi
        rm -f "${DBM_STATE_PREFIX}$u"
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
        echo "   7) Log errors only (with tracebacks)"
        echo "   0) Back"
        read -rp "  Select: " c || return 0
        lf=$(conf_get "$CUR" logfile)
        case "$c" in
            1) systemctl status "${CUR}-server" --no-pager -n 15 || true; pause ;;
            2) run_action service_start "$CUR"; log_action "$CUR" "start"; pause ;;
            3) if ask_yes_no "Stop '$CUR'? Users will be disconnected." n; then run_action service_stop "$CUR"; log_action "$CUR" "stop"; fi; pause ;;
            4) run_action service_restart "$CUR"; log_action "$CUR" "restart"; pause ;;
            5) trap ':' INT; tail -n 30 -f "$lf" || true; trap - INT ;;
            6) tail -n 100 "$lf" | tr -d '\000-\010\013-\037\177' || true; pause ;;
            7) run_action cmd_logs "$CUR" true; pause ;;
            0) return 0 ;;
            *) ;;
        esac
    done
}

menu_databases() {
    local c db login new neu bk f ow ip m
    while true; do
        menu_header
        echo "   1) List databases"
        echo "   2) Create a new database"
        echo "   3) Duplicate a database (test copy)"
        echo "   4) Rename a database"
        echo "   5) Delete a database"
        echo "   6) Import an Odoo backup (.zip / .dump)"
        echo "   7) Export a database (Odoo .zip)"
        echo "   8) Database manager in the browser (open temporarily)"
        echo "   0) Back"
        read -rp "  Select: " c || return 0
        case "$c" in
            1) run_action cmd_db_list "$CUR"; pause ;;
            2) read -rp "  New database name: " db || db=""
               read -rp "  Administrator login [admin]: " login || login=""
               run_action cmd_create_db "$CUR" "$db" "${login:-admin}"; pause ;;
            3) PICKED_DB=""
               if pick_db; then
                   read -rp "  Name of the copy [${PICKED_DB}_test]: " new || new=""
                   neu=false
                   ask_yes_no "Neutralize the copy (no e-mails, no scheduled actions — recommended)?" y && neu=true
                   run_action cmd_duplicate "$CUR" "$PICKED_DB" "${new:-${PICKED_DB}_test}" "$neu"
               fi
               pause ;;
            4) PICKED_DB=""
               if pick_db; then
                   read -rp "  New name for '$PICKED_DB': " new || new=""
                   if [[ -n "$new" ]] && ask_yes_no "Rename '$PICKED_DB' to '$new'? Users of '$CUR' are disconnected briefly." n; then
                       run_action cmd_rename_db "$CUR" "$PICKED_DB" "$new"
                   fi
               fi
               pause ;;
            5) PICKED_DB=""
               if pick_db; then
                   bk=true
                   ask_yes_no "Back up '$PICKED_DB' before deleting it?" y || bk=false
                   run_action cmd_drop_db "$CUR" "$PICKED_DB" false "$bk"
               fi
               pause ;;
            6) echo "  Copy the file to the server first, e.g. from your computer:"
               echo "    scp backup.zip <user>@<server>:~/"
               read -rp "  Path of the .zip or .dump file: " f || f=""
               f="${f/#\~/$(getent passwd "${SUDO_USER:-root}" | cut -d: -f6)}"
               read -rp "  Database name [name inside the backup]: " db || db=""
               ow=false; neu=false
               if [[ -n "$db" ]] && db_exists "$db"; then
                   ask_yes_no "Database '$db' exists — replace it?" n && ow=true
               fi
               ask_yes_no "Neutralize it (a test copy: no e-mails, no scheduled actions)?" n && neu=true
               if [[ -n "$f" ]] && { [[ -z "$db" ]] || ! db_exists "$db" || $ow; }; then
                   run_action cmd_import "$CUR" "$f" "$db" "$ow" "$neu" false
               fi
               pause ;;
            7) PICKED_DB=""; pick_db && run_action cmd_export "$CUR" "$PICKED_DB"; pause ;;
            8) run_action cmd_db_manager "$CUR" status
               echo "    1) Open for my IP   2) Close now   0) Back"
               read -rp "  Select: " m || m=0
               case "$m" in
                   1) ip=$(who -m 2>/dev/null | sed -nE 's/.*\(([0-9a-fA-F:.]+)\).*/\1/p' | head -n 1)
                      read -rp "  Your IP address (as your browser sees it) [${ip:-?}]: " f || f=""
                      read -rp "  Minutes to stay open (5–120) [15]: " new || new=""
                      run_action cmd_db_manager "$CUR" open "${new:-15}" "${f:-$ip}" ;;
                   2) run_action cmd_db_manager "$CUR" close ;;
                   *) ;;
               esac
               pause ;;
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

menu_updates() {
    local c mods
    while true; do
        menu_header
        echo "   1) Update modules in one database"
        echo "   2) Update modules in all databases"
        echo "   3) Update Odoo (new code from GitHub, same version)"
        echo "   4) Add modules from odoo-addons  (optional: list, choose, install)"
        echo "   5) Update modules from odoo-addons"
        echo "   0) Back"
        echo -e "  ${DIM}Every update backs up the database(s) first and rolls back if it fails.${NC}"
        read -rp "  Select: " c || return 0
        case "$c" in
            1|2) PICKED_DB="--all"
                 if [[ "$c" == 1 ]]; then PICKED_DB=""; pick_db || { pause; continue; }; fi
                 echo "  Technical names separated by commas (e.g. sale,stock), or 'all'."
                 read -rp "  Modules to update: " mods || mods=""
                 if [[ -n "$mods" ]] && ask_yes_no "Update '$mods' in $([[ "$PICKED_DB" == --all ]] && echo 'all databases' || echo "'$PICKED_DB'")? The service stops during the update." n; then
                     run_action cmd_update_modules "$CUR" "$PICKED_DB" "$mods"
                 fi
                 pause ;;
            3) run_action cmd_update_odoo "$CUR" false; pause ;;
            4) menu_addons; pause ;;
            5) run_action cmd_addons_update "$CUR" false; pause ;;
            0) return 0 ;;
            *) ;;
        esac
    done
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
        echo "   6) Odoo security alerts          (reads odoo.ia.sa)"
        echo "   7) Login rate limit              — now: $( [[ -n "$(ll_rate "$CUR")" ]] && echo "on ($(ll_rate "$CUR")/min)" || echo off )"
        echo "   8) Store master password hashed  — now: $(is_hashed "$(conf_get "$CUR" admin_passwd)" && echo hashed || echo 'plain text')"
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
            6) run_action cmd_alerts; pause ;;
            7) if [[ -n "$(ll_rate "$CUR")" ]]; then
                   if ask_yes_no "Turn the login rate limit of '$CUR' OFF?" n; then run_action cmd_login_limit "$CUR" off; fi
               elif ask_yes_no "Limit login attempts on '$CUR' ($LL_BURST at once, then 10 per minute per IP)?" y; then
                   run_action cmd_login_limit "$CUR" on 10
               fi
               pause ;;
            8) if ask_yes_no "Store the master password of '$CUR' hashed? It stays the same (service restarts)." y; then
                   run_action cmd_master_password "$CUR" hash
               fi
               pause ;;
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
        echo "   5) Modules & Updates"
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
            5) menu_updates ;;
            6) menu_security ;;
            9) menu_delete ;;
            7|8) print_warn "Planned for a later version."; pause ;;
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
  logs       --instance N [--errors] [--lines L]   Last L lines (100), or only the errors
                                         with their tracebacks (scans the last 5000)
  dbs        --instance N                List databases
  create-db  --instance N --db NAME [--login LOGIN]
  duplicate  --instance N --db NAME --to NEW [--neutralize]   Copy (source stays online)
  rename-db  --instance N --db NAME --to NEW                  Service stops briefly
  drop-db    --instance N --db NAME [--no-backup] [--yes]     Backup first by default
  import     --instance N --file FILE.zip|.dump [--db NAME] [--overwrite] [--neutralize] [--yes]
  export     --instance N --db NAME                           Odoo .zip with filestore
  db-manager --instance N (--open [--minutes M] [--ip IP] | --close | --status)
  update-modules --instance N (--db NAME | --all) --modules LIST|all
  update-odoo    --instance N [--yes]      Without --yes: only shows what is new
  addons     --instance N                Optional modules from odoo-addons for this Odoo version
  addons     --instance N --install NAME[,NAME] (--db NAME | --all)   Backup first, rollback on failure
  addons     --instance N --update [--yes]   Newest version of installed odoo-addons modules
  backup     --instance N (--db NAME | --all) [--keep K]
  backups    --instance N                List backups
  restore    --instance N --file DIR [--db NAME] [--overwrite] [--neutralize] [--yes]
  schedule   --instance N (--daily | --weekly | --off) [--keep K] [--time HH:MM]
  security   --instance N                Security report
  list-db    --instance N (--on | --off)
  dbfilter   --instance N (--value REGEX | --clear)
  master-password --instance N [--hash]  Generate a new master password (stored hashed);
                                         --hash: keep the current one, store it hashed
  cf-refresh [--prune]                   Update Cloudflare-only 80/443 rules (server-wide)
  alerts     [--instance N]              Odoo security alerts from odoo.ia.sa that affect you
  login-limit --instance N [--rate R | --off]   Limit login attempts per visitor IP
                                         ($LL_BURST at once, then R per minute; default 10)
  delete     --instance N [--backup] [--keep-db] [--force] [--dry-run]

Backups: $BACKUP_ROOT/<instance>/<database>/<timestamp>/  (root only)
Log:     $LOG_FILE
EOF
}

main() {
    [[ "$EUID" -eq 0 ]] || { echo -e "${RED}[✖ ERROR]${NC} Run as root: sudo $0 $*" >&2; exit 1; }
    cd /   # sudo -u postgres … must not start in /root (permission warnings)
    trap cleanup_on_exit EXIT

    if [[ $# -eq 0 ]]; then interactive_main; exit 0; fi

    local cmd="$1"; shift
    local inst="" db="" all=false keep="" file="" login="admin" overwrite=false neutralize=false yes=false
    local mode="" at="02:30" value="" prune=false del_args=()
    local to="" ip="" minutes="15" dbm="" backup=true modules="" errors=false lines="" rate="" hash_only=""
    local install="" update=false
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
            --to)         need "$@"; to="$2"; shift 2 ;;
            --ip)         need "$@"; ip="$2"; shift 2 ;;
            --minutes)    need "$@"; minutes="$2"; shift 2 ;;
            --open)       dbm="open"; shift ;;
            --close)      dbm="close"; shift ;;
            --status)     dbm="status"; shift ;;
            --no-backup)  backup=false; shift ;;
            --modules)    need "$@"; modules="$2"; shift 2 ;;
            --errors)     errors=true; shift ;;
            --lines)      need "$@"; lines="$2"; shift 2 ;;
            --rate)       need "$@"; rate="$2"; shift 2 ;;
            --hash)       hash_only=hash; shift ;;
            --install)    need "$@"; install="$2"; shift 2 ;;
            --update)     update=true; shift ;;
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
        duplicate)       [[ -n "$db" && -n "$to" ]] || print_error "Use --db NAME --to NEW_NAME."
                         cmd_duplicate "$inst" "$db" "$to" "$neutralize" ;;
        rename-db)       [[ -n "$db" && -n "$to" ]] || print_error "Use --db NAME --to NEW_NAME."
                         cmd_rename_db "$inst" "$db" "$to" ;;
        drop-db)         [[ -n "$db" ]] || print_error "Missing --db NAME."; cmd_drop_db "$inst" "$db" "$yes" "$backup" ;;
        import)          [[ -n "$file" ]] || print_error "Missing --file <backup .zip or .dump>."
                         cmd_import "$inst" "$file" "$db" "$overwrite" "$neutralize" "$yes" ;;
        export)          [[ -n "$db" ]] || print_error "Missing --db NAME."; cmd_export "$inst" "$db" ;;
        update-modules)  [[ -n "$modules" ]] || print_error "Missing --modules LIST (or --modules all)."
                         if $all; then cmd_update_modules "$inst" --all "$modules"
                         else [[ -n "$db" ]] || print_error "Use --db NAME or --all."; cmd_update_modules "$inst" "$db" "$modules"; fi ;;
        update-odoo)     cmd_update_odoo "$inst" "$yes" ;;
        addons)          if [[ -n "$install" ]]; then
                             if $all; then cmd_addons_install "$inst" "$install" --all
                             else [[ -n "$db" ]] || print_error "Use --db NAME or --all."; cmd_addons_install "$inst" "$install" "$db"; fi
                         elif $update; then cmd_addons_update "$inst" "$yes"
                         else cmd_addons_list "$inst"; fi ;;
        db-manager)      cmd_db_manager "$inst" "${dbm:-status}" "$minutes" "$ip" ;;
        schedule)        [[ -n "$mode" ]] || print_error "Use --daily, --weekly or --off."; cmd_schedule "$inst" "$mode" "${keep:-7}" "$at" ;;
        security)        cmd_security_report "$inst" ;;
        list-db)         [[ "$mode" == on || "$mode" == off ]] || print_error "Use --on or --off."; cmd_list_db "$inst" "$mode" ;;
        dbfilter)        [[ -n "$value" ]] || print_error "Use --value REGEX or --clear."; cmd_dbfilter "$inst" "$value" ;;
        master-password) cmd_master_password "$inst" "$hash_only" ;;
        cf-refresh)      cmd_cf_refresh "$prune" ;;
        alerts)          cmd_alerts "$inst" ;;
        logs)            cmd_logs "$inst" "$errors" "$lines" ;;
        login-limit)     if [[ "$mode" == off ]]; then cmd_login_limit "$inst" off
                         else [[ -z "$mode" ]] || print_error "Use --rate R or --off."; cmd_login_limit "$inst" on "$rate"; fi ;;
        delete)          cmd_delete "$inst" "${del_args[@]}" ;;
        help|-h|--help)  show_help ;;
        *)               print_error "Unknown command '$cmd' (see --help)." ;;
    esac
}

main "$@"

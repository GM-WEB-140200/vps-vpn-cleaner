#!/usr/bin/env bash
# vpn-cleaner.sh — universal Ubuntu 24.04 VPN-installation cleaner (V1)
# Default mode is DRY-RUN: nothing is deleted. Real removal only via --execute
# after hardware-like prechecks and an exact confirmation phrase. See README.md.
set -Eeuo pipefail
IFS=$'\n\t'

SCRIPT_PATH="${BASH_SOURCE[0]:-$0}"
SCRIPT_DIR="$(cd -- "$(dirname -- "$SCRIPT_PATH")" 2>/dev/null && pwd || echo .)"
PROJECT_DIR="${VPN_CLEANER_PROJECT_DIR:-$SCRIPT_DIR}"
REPORTS_DIR="${VPN_CLEANER_REPORTS_DIR:-$PROJECT_DIR/reports}"
VERSION="1.0.1"
# Optional identity expectations (tests/operators only). Empty = auto-detect from the live host.
EXPECTED_HOSTNAME="${VPN_CLEANER_EXPECTED_HOSTNAME:-}"
EXPECTED_IP="${VPN_CLEANER_EXPECTED_IP:-}"
ROOT_PREFIX="${VPN_CLEANER_ROOT_PREFIX:-}"
DISABLE_DOCKER_DETECT="${VPN_CLEANER_DISABLE_DOCKER_DETECT:-0}"

MODE="dry-run"
LOG_FILE=""
REPORT_FILE=""
TS="$(date +%Y%m%d%H%M%S 2>/dev/null || echo unknown)"

# ---------------------------------------------------------------------------
# Protected paths: exact and prefix lists. is_protected_path() treats anything
# empty, relative, wildcard-bearing or dot-dot-traversing as protected.
# ---------------------------------------------------------------------------
PROTECTED_EXACT=(
  "/" "/etc" "/root" "/var" "/usr" "/bin" "/sbin" "/lib" "/lib64" "/boot"
  "/proc" "/sys" "/dev" "/opt" "/srv" "/home" "/mnt"
  "/etc/ssh" "/etc/ssh/sshd_config" "/etc/ssh/sshd_config.d"
  "/root/.ssh" "/root/.ssh/authorized_keys"
  "/etc/fail2ban" "/var/lib/fail2ban" "/var/lib/fail2ban/fail2ban.sqlite3"
  "/etc/passwd" "/etc/group" "/etc/shadow" "/etc/gshadow"
  "/etc/sudoers" "/etc/sudoers.d" "/etc/netplan" "/etc/systemd/network"
  "/etc/resolv.conf" "/etc/hosts" "/etc/hostname" "/etc/fstab"
  "/etc/apt" "/etc/apt/sources.list" "/var/lib/dpkg" "/var/lib/apt"
)
PROTECTED_PREFIXES=(
  "/etc/ssh/" "/root/.ssh/" "/etc/fail2ban/" "/var/lib/fail2ban/"
  "/etc/netplan/" "/etc/systemd/network/" "/etc/sudoers.d/" "/boot/" "/lib/modules/"
  "/usr/lib/systemd/system/" "/etc/systemd/system/systemd-networkd.service"
)
# Packages that must never be purged by this tool (simulation guard).
PROTECTED_PACKAGES=(
  "openssh-server" "openssh-client" "openssh-sftp-server" "fail2ban" "systemd"
  "systemd-sysv" "ubuntu-minimal" "ubuntu-server" "ubuntu-server-minimal"
  "ubuntu-standard" "libc6" "dpkg" "apt" "bash" "coreutils" "init"
  "linux-image-generic" "linux-generic" "grub-pc" "grub2-common"
  "systemd-resolved" "iproute2" "cron" "rsyslog" "dbus" "polkitd"
)
PROTECTED_UNITS=(
  "ssh.service" "ssh.socket" "sshd.service" "fail2ban.service"
  "systemd-networkd.service" "systemd-resolved.service" "systemd-journald.service"
  "cron.service" "rsyslog.service" "dbus.service" "systemd-logind.service"
)

ENGINE_NAMES=(xray v2ray sing-box hysteria hysteria2 amneziawg wireguard openvpn shadowsocks trojan outline)
PANEL_NAMES=(3x-ui x-ui marzban hiddify remnawave banjo bandju)
ENGINE_KEYWORDS="xray|v2ray|sing-box|hysteria|amnezia|wireguard|openvpn|shadowsocks|trojan|outline"
PANEL_KEYWORDS="3x-ui|x-ui|marzban|hiddify|remnawave|banjo|bandju"
ALL_TOKENS_KEYWORDS="${ENGINE_KEYWORDS}|${PANEL_KEYWORDS}"
DOCKER_KNOWN_PACKAGES=(docker-ce docker-ce-cli docker.io docker-doc containerd.io docker-buildx-plugin docker-compose-plugin docker-model-plugin docker-ce-rootless-extras docker-rootless-extras)
WEB_SERVER_NAMES=(nginx apache2 httpd haproxy caddy lighttpd)

# Detection / plan state (arrays stay independent when empty)
DETECTED_ENGINES=(); DETECTED_PANELS=(); DETECTED_PACKAGES=()
PLAN_PACKAGES=(); PLAN_DIRS=(); PLAN_FILES=(); PLAN_UNITS=(); PLAN_TIMERS=(); PLAN_CRON=()
REVIEW_ITEMS=(); PROTECTED_FOUND=()
DOCKER_CONTAINERS=(); DOCKER_IMAGES=(); DOCKER_VOLUMES=(); DOCKER_NETWORKS=(); DOCKER_PACKAGES=()
DOCKER_LINKED_CONTAINERS=(); DOCKER_UNKNOWN_CONTAINERS=()
DOCKER_LINKED_IMAGES=(); DOCKER_UNKNOWN_IMAGES=()
DOCKER_LINKED_VOLUMES=(); DOCKER_UNKNOWN_VOLUMES=()
DOCKER_LINKED_NETWORKS=(); DOCKER_UNKNOWN_NETWORKS=()
DOCKER_DAEMON_UNAVAILABLE=0
DOCKER_MODE=""
FIREWALL_PLAN=(); VPN_INTERFACES=(); WEB_REVIEW=(); CERT_PLAN=()
TABLE_ROWS=()
UFW_STATE_BEFORE="unknown"
SSH_FINGERPRINTS_BEFORE=""
F2B_PRESENT=0
F2B_DBFILE=""
F2B_BANNED_BEFORE=""
SSH_PORT_VAL=""
PRIMARY_IFACE=""
PRIMARY_IP_VAL=""
SSH_T_BEFORE=""
NETWORK_SNAPSHOT_BEFORE=""
AUTHKEY_FILES=()
F2B_TABLES=()

# ---------------------------------------------------------------------------
log() {
  local msg="[$(date -u '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null || echo time)] $*"
  printf '%s\n' "$msg"
  if [[ -n "${LOG_FILE:-}" ]]; then printf '%s\n' "$msg" >> "$LOG_FILE" || true; fi
}
warn() { log "WARN: $*"; }
die() { log "ERROR: $*"; exit 1; }

join_space() { local IFS=' '; printf '%s' "$*"; }
in_array() {
  local needle="$1"; shift
  local item
  for item in "$@"; do [[ "$item" == "$needle" ]] && return 0; done
  return 1
}
add_unique() {
  local -n _arr="$1"
  local value="$2"
  [[ -z "$value" ]] && return 0
  if in_array "$value" "${_arr[@]}"; then return 0; fi
  _arr+=("$value")
}
# Namerefs require bash >= 4.3; Ubuntu 24.04 ships bash 5.2 (runtime check in main).

normalize_path() {
  local p="$1"
  p="${p//\/\//\/}"
  while [[ "$p" == */ && "$p" != "/" ]]; do p="${p%/}"; done
  printf '%s' "$p"
}
# --- Dynamic host identity (no hard-coded host/IP anywhere in this tool) ---
current_hostname() {
  # Hostname ALWAYS comes from the system `hostname` command — never from env.
  hostname 2>/dev/null || echo unknown
}
network_snapshot() {
  local iface; iface="$(primary_iface)"
  {
    echo "hostname=$(hostname 2>/dev/null || echo unknown)"
    echo "primary_interface=$iface"
    echo "primary_ip=$(current_primary_ip || true)"
    echo "iface_ipv4:"
    [[ -n "$iface" ]] && ip -4 addr show dev "$iface" 2>/dev/null | awk '/inet /{print "  "$0}'
    echo "default_ipv4_route: $(ip route 2>/dev/null | awk '/^default /{print; exit}')"
    echo "ipv6_routes:"
    ip -6 route 2>/dev/null | sed 's/^/  /'
    echo "networkd=$(systemctl is-active systemd-networkd.service 2>/dev/null || echo unknown)"
    echo "resolved=$(systemctl is-active systemd-resolved.service 2>/dev/null || echo unknown)"
    echo "dns_servers:"
    (resolvectl dns 2>/dev/null || grep -h '^nameserver' /etc/resolv.conf /run/systemd/resolve/stub-resolv.conf 2>/dev/null || true) | sed 's/^/  /'
  }
}
confirmation_phrase() { printf 'DELETE VPN SOFTWARE FROM %s' "$(current_hostname)"; }
primary_iface() {
  local r; r="$(ip route 2>/dev/null || true)"
  printf '%s\n' "$r" | awk '/^default /{for (i=1;i<=NF;i++) if ($i=="dev") {print $(i+1); exit}}'
}
current_primary_ip() {
  local iface ipout
  iface="$(primary_iface)"
  if [[ -n "$iface" ]]; then
    ipout="$(ip -4 addr show dev "$iface" 2>/dev/null || true)"
    printf '%s\n' "$ipout" | awk '/inet /{sub(/\/.*/,"",$2); print $2; exit}'
  else
    hostname -I 2>/dev/null | awk '{print $1}'
  fi
}
ssh_port() {
  local v=""
  if [[ -n "$ROOT_PREFIX" && -f "$ROOT_PREFIX/etc/ssh/sshd_config" ]]; then
    v="$(grep -hE '^[[:space:]]*Port[[:space:]]+' "$ROOT_PREFIX"/etc/ssh/sshd_config "$ROOT_PREFIX"/etc/ssh/sshd_config.d/*.conf 2>/dev/null | awk '{print $2; exit}')"
    [[ -n "$v" ]] && { printf '%s' "$v"; return 0; }
  fi
  sshd -T 2>/dev/null | awk '/^port /{print $2; exit}'
}
os_id_version() {
  local f="$ROOT_PREFIX/etc/os-release" id="" ver=""
  [[ -f "$f" ]] || { printf 'unknown unknown'; return 0; }
  id="$(sed -n 's/^ID=//p' "$f" | head -1 | tr -d '"')"
  ver="$(sed -n 's/^VERSION_ID=//p' "$f" | head -1 | tr -d '"')"
  printf '%s %s' "${id:-unknown}" "${ver:-unknown}"
}
os_supported() {
  local id ver; read -r id ver <<< "$(os_id_version)"
  [[ "$id" == "ubuntu" && "$ver" == 24.04* ]]
}
collect_authorized_keys() {
  AUTHKEY_FILES=()
  local cands=() f home_of_sudo=""
  [[ -n "${SUDO_USER:-}" ]] && home_of_sudo="$(getent passwd "$SUDO_USER" 2>/dev/null | cut -d: -f6 || true)"
  cands+=("$ROOT_PREFIX/root/.ssh/authorized_keys")
  [[ -n "${HOME:-}" ]] && cands+=("$ROOT_PREFIX$HOME/.ssh/authorized_keys")
  [[ -n "$home_of_sudo" ]] && cands+=("$ROOT_PREFIX$home_of_sudo/.ssh/authorized_keys")
  for f in "${cands[@]}"; do
    [[ -s "$f" ]] || continue
    in_array "$f" "${AUTHKEY_FILES[@]}" || AUTHKEY_FILES+=("$f")
  done
}
authkey_fingerprints() {
  collect_authorized_keys
  local f line fp=""
  for f in "${AUTHKEY_FILES[@]}"; do
    while IFS= read -r line; do
      [[ -n "$line" ]] && fp+="$f:$(printf '%s' "$line" | awk '{print $2}')"$'\n'
    done < <(ssh-keygen -l -f "$f" 2>/dev/null || true)
  done
  printf '%s' "$fp" | sort
}
f2b_present() {
  [[ "${VPN_CLEANER_DISABLE_FAIL2BAN_DETECT:-0}" == "1" ]] && return 1
  if systemctl list-unit-files fail2ban.service --no-legend >/dev/null 2>&1; then return 0; fi
  command -v fail2ban-client >/dev/null 2>&1
}
f2b_dbfile() {
  local confs=() v=""
  [[ -f "$ROOT_PREFIX/etc/fail2ban/fail2ban.conf" ]] && confs+=("$ROOT_PREFIX/etc/fail2ban/fail2ban.conf")
  local d; for d in "$ROOT_PREFIX"/etc/fail2ban/fail2ban.d/*.conf; do [[ -f "$d" ]] && confs+=("$d"); done
  if ((${#confs[@]} > 0)); then
    v="$(grep -hE '^[[:space:]]*dbfile[[:space:]]*=' "${confs[@]}" 2>/dev/null | tail -1 | sed 's/^[^=]*=[[:space:]]*//' | tr -d '"')"
  fi
  [[ -n "$v" ]] && printf '%s' "$v" || printf '%s/var/lib/fail2ban/fail2ban.sqlite3' "$ROOT_PREFIX"
}
f2b_tables_from_ruleset() {
  printf '%s\n' "$1" | awk '/^[[:space:]]*table[[:space:]]+/ { if (tolower($3) ~ /f2b/) print $2, $3 }'
}
f2b_banned_ips() {
  command -v fail2ban-client >/dev/null 2>&1 || return 0
  systemctl is-active fail2ban.service >/dev/null 2>&1 || return 0
  local IFS=$' \t\n'
  local out jails jail
  out="$(fail2ban-client status 2>/dev/null || true)"
  jails="$(printf '%s\n' "$out" | sed -n 's/.*Jail list:[[:space:]]*//p' | head -1)"
  for jail in $jails; do
    fail2ban-client status "$jail" 2>/dev/null | sed -n 's/.*Banned IP list:[[:space:]]*//p' | tr ' ' '\n' | grep -v '^$' || true
  done
}
is_protected_path() {
  local raw="${1:-}" p
  [[ -z "$raw" ]] && return 0
  [[ "$raw" != /* ]] && return 0
  case "$raw" in *\** | *\?* | *\[*) return 0 ;; esac
  case "/$raw/" in */../* | */./*) return 0 ;; esac
  p="$(normalize_path "$raw")"
  case "$p" in */.ssh|*/.ssh/*) return 0 ;; esac
  if in_array "$p" "${PROTECTED_EXACT[@]}"; then return 0; fi
  local pre
  for pre in "${PROTECTED_PREFIXES[@]}"; do
    if [[ "$p" == "${pre%/}" || "$p" == "$pre"* ]]; then return 0; fi
  done
  if [[ -n "$PROJECT_DIR" && ( "$p" == "$PROJECT_DIR" || "$p" == "$PROJECT_DIR/"* ) ]]; then return 0; fi
  # Ancestors of protected items are protected too (e.g. removing /etc/ssh itself handled, /root/.ssh parent).
  if [[ "$p" == "/root/.ssh" || "$p" == "/etc/ssh" || "$p" == "/etc/fail2ban" || "$p" == "/var/lib/fail2ban" ]]; then return 0; fi
  return 1
}
is_planned_path() {
  local p; p="$(normalize_path "${1:-}")"
  [[ -z "$p" ]] && return 1
  in_array "$p" "${PLAN_DIRS[@]}" && return 0
  in_array "$p" "${PLAN_FILES[@]}" && return 0
  in_array "$p" "${PLAN_CRON[@]}" && return 0
  return 1
}
assert_safe_removal_path() {
  local p="${1:-}"
  if is_protected_path "$p"; then die "Refusing protected/unsafe path: '${p:-<empty>}'"; fi
  if ! is_planned_path "$p"; then die "Refusing unplanned path (no detection evidence): '$p'"; fi
}
add_row() {
  # add_row "component" "detected" "planned" "reason"
  local row
  row="$(printf '%s | %s | %s | %s' "$1" "$2" "$3" "$4")"
  add_unique TABLE_ROWS "$row"
}
check_commands() {
  local missing=() c
  for c in awk grep sed find sort dpkg-query systemctl ip ss hostname cat ls date; do
    command -v "$c" >/dev/null 2>&1 || missing+=("$c")
  done
  if [[ ${#missing[@]} -gt 0 ]]; then warn "Missing (detection degraded): $(join_space "${missing[@]}")"; fi
  # docker/apt/nft are optional at detection time but required for execute stages.
  if [[ "$MODE" == "execute" ]]; then
    for c in apt-get nft tar python3; do
      command -v "$c" >/dev/null 2>&1 || die "Required command missing for --execute: $c"
    done
  fi
}

# ---------------------------------------------------------------------------
# Detection
# ---------------------------------------------------------------------------
detect_binaries() {
  local name p
  for name in "${ENGINE_NAMES[@]}" "${PANEL_NAMES[@]}" wg awg openvpn ss-server ss-local; do
    p="$(command -v "$name" 2>/dev/null || true)"
    [[ -n "$p" ]] && log "binary found: $name -> $p"
    for cand in "$ROOT_PREFIX/usr/local/bin/$name" "$ROOT_PREFIX/usr/bin/$name" "$ROOT_PREFIX/usr/local/sbin/$name" "$ROOT_PREFIX/opt/$name/bin/$name"; do
      if [[ -e "$cand" && ! -L "$cand" || -L "$cand" ]]; then
        log "binary file found: $cand"
        if in_array "$name" "${ENGINE_NAMES[@]}"; then add_unique DETECTED_ENGINES "$name ($cand)"; add_row "engine:$name" "binary $cand" "manual-review" "binary present; removal via its package/dir evidence"; else add_unique DETECTED_PANELS "$name ($cand)"; fi
      fi
    done
    if [[ -n "$p" ]]; then
      if in_array "$name" "${ENGINE_NAMES[@]}"; then add_unique DETECTED_ENGINES "$name ($p)"; else add_unique DETECTED_PANELS "$name ($p)"; fi
    fi
  done
}
detect_systemd() {
  local unit base
  while IFS= read -r unit; do
    [[ -z "$unit" ]] && continue
    base="${unit%% *}"
    if [[ "$base" =~ ^(${ALL_TOKENS_KEYWORDS}) ]]; then
      if in_array "$base" "${PROTECTED_UNITS[@]}"; then warn "protected unit matched token, keeping: $base"; continue; fi
      # Vendor units (/usr/lib/systemd/system) belong to a package: disable-only
      # here; their files are removed by the package purge, never by rm.
      # Custom units (/etc/systemd/system) are planned for disable + file removal.
      local _frag; _frag="$(systemctl show "$base" -p FragmentPath --value 2>/dev/null || true)"
      add_unique PLAN_UNITS "$base"
      if [[ "$_frag" == /usr/lib/systemd/system/* ]]; then
        add_row "systemd-unit:$base" "vendor unit ($base$_frag)" "disable in execute; file removed via package purge only" "unit name matches VPN/panel token; vendor FragmentPath $_frag is never rm-ed directly"
      else
        add_row "systemd-unit:$base" "custom unit file present" "disable+remove unit file" "unit name matches VPN/panel token"
      fi
    fi
  done < <(systemctl list-unit-files --no-legend 2>/dev/null | awk '{print $1}' || true)
  while IFS= read -r unit; do
    [[ -z "$unit" ]] && continue
    if [[ "$unit" =~ (${ALL_TOKENS_KEYWORDS}) ]]; then
      if in_array "$unit" "${PROTECTED_UNITS[@]}"; then continue; fi
      add_unique PLAN_TIMERS "$unit"
      add_row "systemd-timer:$unit" "timer present" "disable+remove timer" "timer name matches VPN/panel token"
    fi
  done < <(systemctl list-unit-files --type=timer --no-legend 2>/dev/null | awk '{print $1}' || true)
  # Custom units in /etc/systemd/system whose ExecStart references a candidate path/binary.
  local uf ex
  for uf in "$ROOT_PREFIX"/etc/systemd/system/*.service; do
    [[ -e "$uf" ]] || continue
    ex="$(grep -hE '^[[:space:]]*ExecStart=' "$uf" 2>/dev/null | head -1 || true)"
    if [[ "$ex" =~ (${ALL_TOKENS_KEYWORDS}) ]] || [[ "$ex" =~ /opt/[^[:space:]]*(${ALL_TOKENS_KEYWORDS}) ]]; then
      base="$(basename "$uf")"
      in_array "$base" "${PROTECTED_UNITS[@]}" && continue
      add_unique PLAN_UNITS "$base"
      add_row "systemd-unit:$base" "custom unit ExecStart references VPN/panel path" "disable+remove unit file" "inspected ExecStart line only: $ex"
      # companion timer with same base
      local tf="${uf%.service}.timer"
      [[ -e "$tf" ]] && add_unique PLAN_TIMERS "$(basename "$tf")"
    fi
  done
}
detect_processes() {
  local comm
  while IFS= read -r comm; do
    [[ -z "$comm" ]] && continue
    if [[ "$comm" =~ ^(${ENGINE_KEYWORDS}|${PANEL_KEYWORDS}) ]]; then
      add_unique DETECTED_ENGINES "process:$comm"
      add_row "process:$comm" "running process (comm only)" "stop via its unit/container" "process name matches VPN/panel token; args not inspected"
    fi
  done < <(ps -eo comm= 2>/dev/null | sort -u || true)
}
detect_packages() {
  local pkg
  while IFS= read -r pkg; do
    [[ -z "$pkg" ]] && continue
    if [[ "$pkg" =~ ^(${ALL_TOKENS_KEYWORDS}) ]] || [[ "$pkg" =~ ^(xray|v2ray|sing-box|hysteria2?|amneziawg|openvpn|shadowsocks.*|trojan|outline|marzban|hiddify|remnawave|3x-ui|x-ui)$ ]]; then
      add_unique DETECTED_PACKAGES "$pkg"
      if ! in_array "$pkg" "${PROTECTED_PACKAGES[@]}"; then add_unique PLAN_PACKAGES "$pkg"; fi
      add_row "apt-package:$pkg" "dpkg installed" "purge (after simulation guard)" "package name matches VPN/panel token"
    fi
  done < <(dpkg-query -W -f='${Package}\n' 2>/dev/null | sort -u || true)
  # Docker packages are planned as a group in detect_docker (known exact names only).
}
detect_filesystem() {
  local roots=() r pat hit
  for r in "$ROOT_PREFIX/opt" "$ROOT_PREFIX/usr/local" "$ROOT_PREFIX/etc" "$ROOT_PREFIX/var/lib" "$ROOT_PREFIX/root" "$ROOT_PREFIX/srv"; do
    [[ -d "$r" ]] && roots+=("$r")
  done
  ((${#roots[@]} == 0)) && return 0
  local pats=(xray v2ray sing-box hysteria hysteria2 amneziawg "amnezia*" wireguard openvpn shadowsocks trojan outline marzban hiddify remnawave "banjo*" "bandju*" x-ui "3x-ui")
  for pat in "${pats[@]}"; do
    while IFS= read -r hit; do
      [[ -z "$hit" ]] && continue
      case "$hit" in
        "$ROOT_PREFIX/var/lib/docker"*|"$ROOT_PREFIX/var/lib/containerd"*|"$PROJECT_DIR"*) continue ;;
        "/proc/"*|"/sys/"*) continue ;;
      esac
      hit="$(normalize_path "$hit")"
      if is_protected_path "$hit"; then warn "protected path matched fs scan, keeping: $hit"; continue; fi
      if [[ -d "$hit" ]]; then
        add_unique PLAN_DIRS "$hit"
        add_row "directory:$hit" "filesystem match for pattern $pat" "remove directory tree (planned path, guarded)" "name matches VPN/panel token; contents not read"
      elif [[ -f "$hit" || -L "$hit" ]]; then
        add_unique PLAN_FILES "$hit"
        add_row "file:$hit" "filesystem match for pattern $pat" "remove file" "name matches VPN/panel token; contents not read"
      fi
    done < <(find "${roots[@]}" -maxdepth 4 -name "$pat" -print 2>/dev/null || true)
  done
  # Well-known install locations (only if present) for engines installed outside packages.
  local known=("/usr/local/etc/xray" "/etc/xray" "/etc/v2ray" "/etc/sing-box" "/etc/hysteria" "/etc/amneziawg" "/etc/wireguard" "/etc/openvpn" "/etc/shadowsocks" "/opt/3x-ui" "/usr/local/x-ui" "/opt/marzban" "/opt/hiddify" "/opt/remnawave")
  local k
  for k in "${known[@]}"; do
    k="$ROOT_PREFIX$k"
    [[ -e "$k" || -L "$k" ]] || continue
    is_protected_path "$k" && continue
    if [[ -d "$k" ]]; then add_unique PLAN_DIRS "$k"; else add_unique PLAN_FILES "$k"; fi
    add_row "known-location:$k" "well-known install location exists" "remove (planned path, guarded)" "standard install location for a VPN/panel component"
  done
}
docker_residual_paths() {
  # Standard Docker storage/config paths, planned only if they actually exist.
  # Runs also when the CLI/daemon is gone — this is what makes a re-run after a
  # partially completed cleanup idempotent instead of blind to leftovers.
  local d
  for d in /var/lib/docker /var/lib/containerd /etc/docker /etc/containerd /opt/containerd; do
    [[ -e "$ROOT_PREFIX$d" ]] || continue
    is_protected_path "$ROOT_PREFIX$d" && continue
    add_unique PLAN_DIRS "$ROOT_PREFIX$d"
    add_row "directory:$d" "Docker storage/config exists" "remove with Docker" "standard Docker path"
  done
}
detect_docker() {
  if [[ "$DISABLE_DOCKER_DETECT" == "1" ]]; then
    log "docker daemon detection disabled by env (test mode); still scanning standard Docker paths"
    docker_residual_paths || true
    return 0
  fi
  if ! command -v docker >/dev/null 2>&1; then
    add_row "docker" "CLI not found" "nothing via CLI; residual paths checked" "docker CLI absent"
    docker_residual_paths || true
    return 0
  fi
  if ! docker info >/dev/null 2>&1; then
    # CRITICAL: CLI present but daemon down. Docker storage MUST NOT be planned
    # for deletion in this state (containers/images may be in unknown state).
    DOCKER_DAEMON_UNAVAILABLE=1
    warn "docker daemon UNAVAILABLE: Docker storage will NOT be planned for removal; restore daemon availability (systemctl start docker) and re-run"
    add_row "docker" "CLI present, daemon UNAVAILABLE" "KEEP storage - NO deletion planned" "daemon unavailable: removing /var/lib/docker or /var/lib/containerd in this state is forbidden; execute will abort"
    return 0
  fi
  add_row "docker-engine" "daemon reachable ($(docker version --format '{{.Server.Version}}' 2>/dev/null || echo version-unknown))" "explicit full/linked removal only after second confirmation" "Docker presence alone does not prove VPN ownership; objects are classified below"
  local id name
  while IFS= read -r id; do [[ -n "$id" ]] && add_unique DOCKER_CONTAINERS "$id"; done < <(docker ps -aq 2>/dev/null || true)
  # --- Per-container classification (linked to VPN vs unknown) ---
  local -a _c_ids=() _c_names=() _c_images=() _c_imageids=() _c_nets=() _c_vols=() _c_mounts=()
  local -A _c_linked=()
  local _ids_str; _ids_str="$(docker ps -aq 2>/dev/null || true)"
  if [[ -n "$_ids_str" ]]; then
    # shellcheck disable=SC2046
    while IFS=$'\t' read -r _cid _nm _img _iid _nets _vols _mounts; do
      [[ -z "$_nm" ]] && continue
      _c_ids+=("$_cid"); _c_names+=("$_nm"); _c_images+=("$_img"); _c_imageids+=("$_iid"); _c_nets+=("$_nets"); _c_vols+=("$_vols"); _c_mounts+=("$_mounts")
      local _low="$_nm $_img" _reason="" _pd
      _low="${_low,,}"
      if [[ "$_low" =~ (${ALL_TOKENS_KEYWORDS}) ]]; then
        _reason="name/image token"
      else
        for _pd in "${PLAN_DIRS[@]}"; do
          if [[ ";$_mounts;" == *";$_pd"* ]]; then _reason="mount under planned path $_pd"; break; fi
        done
      fi
      [[ -n "$_reason" ]] && _c_linked["$_nm"]="$_reason"
    done < <(docker inspect $_ids_str 2>/dev/null | python3 -c '
import sys, json
try:
    d = json.load(sys.stdin)
except Exception:
    sys.exit(0)
for c in d:
    nets = ",".join((c.get("NetworkSettings", {}).get("Networks") or {}).keys())
    vols = []
    mounts = []
    for m in c.get("Mounts", []) or []:
        mounts.append(m.get("Source", ""))
        if m.get("Type") == "volume" and m.get("Name"):
            vols.append(m.get("Name"))
    print("\t".join([c.get("Id", ""), (c.get("Name", "") or "").lstrip("/"), (c.get("Config", {}) or {}).get("Image", ""), c.get("Image", ""), nets, ",".join(vols), ";".join(mounts)]))
' || true)
  fi
  # Network propagation: sharing a network with a linked container links a container too.
  local _iter _i _j _net _other
  for _iter in 1 2 3; do
    for _i in "${!_c_names[@]}"; do
      local _nm0="${_c_names[$_i]}"
      [[ -n "${_c_linked[$_nm0]:-}" ]] && continue
      for _j in "${!_c_names[@]}"; do
        local _nm1="${_c_names[$_j]}"
        [[ -n "${_c_linked[$_nm1]:-}" ]] || continue
        local _nets0=",${_c_nets[$_i]}," _nets1=",${_c_nets[$_j]},"
        for _net in $(printf '%s' "${_c_nets[$_j]}" | tr ',' ' '); do
          [[ -z "$_net" ]] && continue
          if [[ "$_nets0" == *",$_net,"* ]]; then _c_linked["$_nm0"]="shares network $_net with ${_nm1}"; break; fi
        done
        [[ -n "${_c_linked[$_nm0]:-}" ]] && break
      done
    done
  done
  for _i in "${!_c_names[@]}"; do
    local _nm="${_c_names[$_i]}" _img="${_c_images[$_i]}"
    if [[ -n "${_c_linked[$_nm]:-}" ]]; then
      add_unique DOCKER_LINKED_CONTAINERS "$_nm"
      add_row "docker-container:$_nm" "exists, image=$_img, class=linked (${_c_linked[$_nm]})" "remove in execute after Docker confirmation" "proven VPN/panel link: ${_c_linked[$_nm]}; env/cmd not inspected"
    else
      add_unique DOCKER_UNKNOWN_CONTAINERS "$_nm"
      add_row "docker-container:$_nm" "exists, image=$_img, class=unknown" "KEEP unless full-Docker confirmation" "no VPN/panel evidence (name/image/mounts/networks); not removed silently"
    fi
  done
  # --- Images: linked if used by a linked container or repo token matches ---
  local _iline _iid2 _repo
  while IFS='|' read -r _iid2 _repo; do
    [[ -z "$_iid2" ]] && continue
    add_unique DOCKER_IMAGES "$_iid2"
    local _usedby="" _j2
    for _j2 in "${!_c_names[@]}"; do
      if [[ "${_c_imageids[$_j2]}" == *"$_iid2"* || "$_iid2" == *"$_c_imageids[$_j2]"* ]]; then _usedby="${_c_names[$_j2]}"; break; fi
    done
    if [[ -n "$_usedby" && -n "${_c_linked[$_usedby]:-}" ]]; then
      add_unique DOCKER_LINKED_IMAGES "$_iid2"
    elif [[ "${_repo,,}" =~ (${ALL_TOKENS_KEYWORDS}) ]]; then
      add_unique DOCKER_LINKED_IMAGES "$_iid2"
    else
      add_unique DOCKER_UNKNOWN_IMAGES "$_iid2"
      add_row "docker-image:$_repo" "unused-or-unknown image id=$_iid2" "KEEP unless full-Docker confirmation" "no VPN/panel evidence for this image"
    fi
  done < <(docker images --format '{{.ID}}|{{.Repository}}:{{.Tag}}' 2>/dev/null || true)
  ((${#DOCKER_LINKED_IMAGES[@]} > 0)) && add_row "docker-images-linked" "${#DOCKER_LINKED_IMAGES[@]} image(s) linked to VPN" "rmi in execute after Docker confirmation" "used by linked containers or repo token match"
  # --- Volumes: linked if mounted by a linked container ---
  local _vol
  while IFS= read -r _vol; do
    [[ -z "$_vol" ]] && continue
    add_unique DOCKER_VOLUMES "$_vol"
    local _vlinked=""
    for _j2 in "${!_c_names[@]}"; do
      [[ -n "${_c_linked[${_c_names[$_j2]}]:-}" ]] || continue
      if [[ ",${_c_vols[$_j2]}," == *"$_vol"* ]]; then _vlinked="${_c_names[$_j2]}"; break; fi
    done
    if [[ -n "$_vlinked" ]]; then
      add_unique DOCKER_LINKED_VOLUMES "$_vol"
    else
      add_unique DOCKER_UNKNOWN_VOLUMES "$_vol"
      add_row "docker-volume:$_vol" "volume not mounted by any linked container" "KEEP unless full-Docker confirmation" "no proven VPN link for this volume"
    fi
  done < <(docker volume ls -q 2>/dev/null || true)
  ((${#DOCKER_LINKED_VOLUMES[@]} > 0)) && add_row "docker-volumes-linked" "${#DOCKER_LINKED_VOLUMES[@]} volume(s) linked to VPN" "volume rm in execute after Docker confirmation" "mounted by linked containers"
  # --- Networks: linked by name token or attached linked container ---
  while IFS= read -r name; do
    [[ -z "$name" || "$name" == "bridge" || "$name" == "host" || "$name" == "none" ]] && continue
    add_unique DOCKER_NETWORKS "$name"
    local _attached="" _nlow="${name,,}"
    _attached="$(docker network inspect "$name" 2>/dev/null | python3 -c '
import sys, json
try:
    d = json.load(sys.stdin)
except Exception:
    sys.exit(0)
for n in d:
    cs = n.get("Containers") or {}
    print(",".join((v.get("Name", "") or "").lstrip("/") for v in cs.values()))
' || true)"
    local _nlinked=""
    if [[ "$_nlow" =~ (${ALL_TOKENS_KEYWORDS}) ]]; then _nlinked="network name token"; else
      local _an
      for _an in $(printf '%s' "$_attached" | tr ',' ' '); do
        [[ -z "${_c_linked[$_an]:-}" ]] || { _nlinked="attached linked container $_an"; break; }
      done
    fi
    if [[ -n "$_nlinked" ]]; then
      add_unique DOCKER_LINKED_NETWORKS "$name"
    else
      add_unique DOCKER_UNKNOWN_NETWORKS "$name"
      add_row "docker-network:$name" "custom network, no VPN link proven" "KEEP unless full-Docker confirmation" "no token in name and no linked container attached"
    fi
  done < <(docker network ls --format '{{.Name}}' 2>/dev/null || true)
  ((${#DOCKER_LINKED_NETWORKS[@]} > 0)) && add_row "docker-networks-linked" "custom: $(join_space "${DOCKER_LINKED_NETWORKS[@]}")" "remove in execute after Docker confirmation; builtin networks go with engine" "linked networks"
  ((${#DOCKER_LINKED_CONTAINERS[@]} + ${#DOCKER_UNKNOWN_CONTAINERS[@]} > 0)) && add_row "docker-classification" "linked containers: ${#DOCKER_LINKED_CONTAINERS[@]} | unknown containers: ${#DOCKER_UNKNOWN_CONTAINERS[@]} | unknown images: ${#DOCKER_UNKNOWN_IMAGES[@]} | unknown volumes: ${#DOCKER_UNKNOWN_VOLUMES[@]} | unknown networks: ${#DOCKER_UNKNOWN_NETWORKS[@]}" "see per-object rows" "second explicit Docker confirmation required in execute"
  local p
  for p in "${DOCKER_KNOWN_PACKAGES[@]}"; do
    local _st; _st="$(dpkg-query -W -f='${Status}' "$p" 2>/dev/null || true)"
    if [[ "$_st" == *"install ok installed"* ]]; then
      add_unique DOCKER_PACKAGES "$p"; add_unique PLAN_PACKAGES "$p"
    fi
  done
  ((${#DOCKER_PACKAGES[@]} > 0)) && add_row "docker-packages" "$(join_space "${DOCKER_PACKAGES[@]}")" "purge after simulation guard" "known Docker package names actually installed (exact list)"
  local d
  for d in /var/lib/docker /var/lib/containerd /etc/docker /etc/containerd /opt/containerd /root/.docker; do
    [[ -e "$ROOT_PREFIX$d" ]] || continue
    is_protected_path "$ROOT_PREFIX$d" && continue
    add_unique PLAN_DIRS "$ROOT_PREFIX$d"
    add_row "directory:$d" "Docker storage/config exists" "remove with Docker" "standard Docker path"
  done
  # Docker apt repo: only the exact docker.list file mentioning download.docker.com
  local repo="$ROOT_PREFIX/etc/apt/sources.list.d/docker.list"
  if [[ -f "$repo" ]] && grep -q 'download\.docker\.com' "$repo" 2>/dev/null; then
    add_unique PLAN_FILES "$repo"
    add_row "apt-repo:docker.list" "download.docker.com source present" "remove file + keyring in execute" "verified source URL in file"
    [[ -f "$ROOT_PREFIX/etc/apt/keyrings/docker.asc" ]] && add_unique PLAN_FILES "$ROOT_PREFIX/etc/apt/keyrings/docker.asc"
  fi
}
detect_web_and_certs() {
  local svc p
  for svc in "${WEB_SERVER_NAMES[@]}"; do
    p="$(command -v "$svc" 2>/dev/null || true)"
    if [[ -n "$p" ]]; then
      # Linked only with evidence: unit ExecStart/config references a planned dir, or config dir mentions a planned panel path.
      local linked="no"
      local ucfg unit_file="$ROOT_PREFIX/etc/systemd/system/$svc.service"
      if [[ -f "$unit_file" ]] && grep -qE "(${ALL_TOKENS_KEYWORDS})|/opt/[^[:space:]]*(${ALL_TOKENS_KEYWORDS})" "$unit_file" 2>/dev/null; then linked="yes"; fi
      if [[ "$linked" == "yes" ]]; then
        add_unique PLAN_PACKAGES "$svc"; add_unique PLAN_UNITS "$svc.service"
        add_row "web-server:$svc" "host binary $p" "remove (linked)" "unit references VPN/panel path"
      else
        add_unique WEB_REVIEW "$svc"
        add_row "web-server:$svc" "host binary $p" "KEEP - manual review" "no proven link to VPN installation; standalone web servers are never auto-removed"
      fi
    fi
  done
  # Containerised web servers are removed with Docker (all containers); note link evidence from mounts.
  if command -v docker >/dev/null 2>&1 && [[ "$DISABLE_DOCKER_DETECT" != "1" ]]; then
    local cimg cname
    while IFS='|' read -r cname cimg; do
      [[ -z "$cname" ]] && continue
      if [[ "$cimg" =~ (haproxy|nginx|apache|caddy) ]]; then
        add_row "web-container:$cname" "image=$cimg" "remove with Docker containers" "containerised web server; mounts reviewed in baseline (panel paths)"
      fi
    done < <(docker ps -a --format '{{.Names}}|{{.Image}}' 2>/dev/null || true)
  fi
  # Certificates: only certs under planned dirs, or /etc/letsencrypt domains also found under planned dirs.
  local domain hit
  while IFS= read -r hit; do
    [[ -z "$hit" ]] && continue
    domain="$(basename "$(dirname "$hit")")"
    add_unique CERT_PLAN "$hit (domain $domain, inside planned removal path)"
  done < <(if ((${#PLAN_DIRS[@]} > 0)); then find "${PLAN_DIRS[@]}" -path '*/letsencrypt/live/*/privkey.pem' -print 2>/dev/null; fi || true)
  if [[ -d "$ROOT_PREFIX/etc/letsencrypt/live" ]]; then
    local dname
    for dname in "$ROOT_PREFIX"/etc/letsencrypt/live/*; do
      [[ -d "$dname" ]] || continue
      local dom; dom="$(basename "$dname")"
      local linked="no" pd
      for pd in "${PLAN_DIRS[@]}"; do [[ "$pd" == *"$dom"* ]] && linked="yes"; done
      if [[ "$linked" == "yes" ]]; then
        add_unique PLAN_DIRS "$(normalize_path "$dname")"
        add_row "certificate:$dom" "/etc/letsencrypt/live/$dom present and domain matches planned panel path" "remove certificate dir" "domain also present under a planned VPN/panel directory"
      else
        add_row "certificate:$dom" "/etc/letsencrypt/live/$dom present" "KEEP - manual review" "domain not proven linked to removed installation"
      fi
    done
  fi
  if [[ -d "$ROOT_PREFIX/etc/letsencrypt" ]] && ((${#CERT_PLAN[@]} > 0)); then
    add_row "letsencrypt-in-planned-dirs" "${#CERT_PLAN[@]} cert(s) inside planned dirs" "removed as part of those directories" "certificates belonging to the removed installation only"
  fi
}
detect_cron() {
  local f
  for f in "$ROOT_PREFIX"/etc/cron.d/* "$ROOT_PREFIX"/etc/crontab; do
    [[ -f "$f" ]] || continue
    if grep -qE "(${ALL_TOKENS_KEYWORDS})" "$f" 2>/dev/null; then
      add_unique PLAN_CRON "$(normalize_path "$f")"
      add_row "cron:$(basename "$f")" "file references VPN/panel token (line content not printed)" "remove cron file" "token match inside cron file"
    fi
  done
}
detect_interfaces() {
  local iface
  while IFS= read -r iface; do
    [[ -z "$iface" ]] && continue
    if [[ "$iface" =~ ^(wg|awg|tun|tap|sing|xray|hysteria|amnezia|outline|trojan|vpn) ]]; then
      add_unique VPN_INTERFACES "$iface"
      add_row "interface:$iface" "present in ip link" "delete interface in execute (exact name)" "name matches VPN interface pattern; docker bridges (docker0/br-*) are handled by Docker removal, never by name-blind ip deletions"
    fi
  done < <(ip -br link 2>/dev/null | awk '{print $1}' | sed 's/@.*//' || true)
}
detect_firewall() {
  local ruleset=""
  ruleset="$(nft list ruleset 2>/dev/null || true)"
  if [[ -z "$ruleset" ]]; then add_row "firewall:nft" "no ruleset readable" "nothing" "nft unavailable/empty at detection"; return 0; fi
  # Fail2Ban tables are discovered dynamically (any family/table whose name
  # contains "f2b"), never assumed to be one fixed family+name.
  F2B_TABLES=()
  local _ft
  while IFS= read -r _ft; do
    [[ -z "$_ft" ]] && continue
    add_unique F2B_TABLES "$_ft"
    add_unique PROTECTED_FOUND "Fail2Ban nft table $_ft — preserved, never flushed/deleted"
    add_row "firewall:table $_ft" "present (Fail2Ban, discovered dynamically)" "KEEP - protected" "Fail2Ban bans live here; flush/delete of Fail2Ban tables is forbidden"
  done < <(f2b_tables_from_ruleset "$ruleset" || true)
  # Docker-managed tables: identified by a DOCKER chain inside the table block.
  # Removed by Docker itself in execute; no manual flush here.
  local -a docker_tables=()
  local _dt
  while IFS= read -r _dt; do [[ -n "$_dt" ]] && docker_tables+=("$_dt"); done < <(printf '%s\n' "$ruleset" | awk '
    function flush() { if (cur != "" && isdocker) print cur }
    /^[[:space:]]*table[[:space:]]+/ { flush(); cur = $2 "/" $3; isdocker = 0 }
    /chain DOCKER/ { isdocker = 1 }
    END { flush() }
  ' || true)
  if ((${#docker_tables[@]} > 0)); then
    add_row "firewall:docker-tables/chains" "Docker tables present: $(join_space "${docker_tables[@]}")" "removed by Docker engine/network removal in execute; NO manual flush" "Docker-managed rules (see iptables-save); manual nft flush is forbidden"
    add_unique FIREWALL_PLAN "docker tables/chains via Docker removal only (no flush commands)"
  fi
  # Tables whose name carries an engine/panel token (and is not f2b/docker): specific-table deletion candidate.
  local tbl fam
  while IFS= read -r tbl; do
    [[ -z "$tbl" ]] && continue
    fam="$(printf '%s' "$tbl" | awk '{print $2}')"
    local tname; tname="$(printf '%s' "$tbl" | awk '{print $3}')"
    [[ "$(printf '%s' "$tname" | tr '[:upper:]' '[:lower:]')" == *f2b* ]] && continue
    if in_array "$fam/$tname" "${docker_tables[@]}"; then
      add_row "firewall:table $fam $tname" "Docker-managed nft table (contains DOCKER chains)" "removed by Docker engine removal in execute" "ownership proven by DOCKER chains in this table block; not touched manually"
    elif [[ "$tname" =~ (${ALL_TOKENS_KEYWORDS}) ]]; then
      add_unique FIREWALL_PLAN "delete specific nft table $fam $tname"
      add_row "firewall:table $fam $tname" "nft table name matches VPN/panel token" "delete this specific table in execute (exact family+name)" "token in table name; not docker/f2b"
    else
      add_row "firewall:table $fam $tname" "unknown/other nft table" "KEEP - manual review" "ownership not proven; left untouched per task sec.6"
    fi
  done < <(printf '%s\n' "$ruleset" | grep -E '^[[:space:]]*table ' || true)
}
detect_protected() {
  # SSH: preserved generically — whatever units/configs/auth methods exist now.
  local u any_ssh=0
  for u in ssh.socket ssh.service sshd.service; do
    if systemctl is-active "$u" >/dev/null 2>&1; then add_unique PROTECTED_FOUND "service $u active"; any_ssh=1; fi
  done
  [[ "$any_ssh" == "1" ]] || add_row "protected:ssh" "no ssh unit reported active" "manual review" "SSH state could not be confirmed at detection time"
  if [[ -d "$ROOT_PREFIX/etc/ssh/sshd_config.d" ]]; then
    local _n; _n="$(find "$ROOT_PREFIX/etc/ssh/sshd_config.d" -maxdepth 1 -type f 2>/dev/null | wc -l)"
    add_unique PROTECTED_FOUND "sshd_config.d present ($_n file(s), preserved as-is regardless of names)"
  fi
  SSH_PORT_VAL="$(ssh_port || true)"
  [[ -n "$SSH_PORT_VAL" ]] && add_unique PROTECTED_FOUND "SSH port at detection: $SSH_PORT_VAL (preserved, never changed by this tool)"
  SSH_FINGERPRINTS_BEFORE="$(authkey_fingerprints || true)"
  if ((${#AUTHKEY_FILES[@]} > 0)); then
    add_unique PROTECTED_FOUND "authorized_keys file(s): $(join_space "${AUTHKEY_FILES[@]}")"
  else
    add_row "protected:authorized_keys" "none found for current/sudo/root user" "manual review" "no key files discovered; existing SSH auth config is still preserved by snapshot comparison"
  fi
  # Fail2Ban: preserved only if installed; absence is recorded honestly.
  if f2b_present; then
    F2B_PRESENT=1
    F2B_DBFILE="$(f2b_dbfile)"
    systemctl is-active fail2ban.service >/dev/null 2>&1 && add_unique PROTECTED_FOUND "service fail2ban.service active"
    [[ -f "$F2B_DBFILE" ]] && add_unique PROTECTED_FOUND "Fail2Ban DB present at discovered path $F2B_DBFILE (persistent)"
    [[ -d "$ROOT_PREFIX/etc/fail2ban" ]] && add_unique PROTECTED_FOUND "Fail2Ban config dir /etc/fail2ban present (preserved as-is)"
    F2B_BANNED_BEFORE="$(f2b_banned_ips || true)"
    local _nb; _nb="$(printf '%s\n' "$F2B_BANNED_BEFORE" | grep -c . || true)"
    add_unique PROTECTED_FOUND "Fail2Ban bans at detection: ${_nb:-0} (snapshot compared after execute)"
  else
    F2B_PRESENT=0
    add_row "protected:fail2ban" "not installed" "nothing to preserve" "Fail2Ban absent on this host; absence recorded, not claimed as preserved"
  fi
  for u in systemd-networkd.service systemd-resolved.service; do
    if systemctl is-active "$u" >/dev/null 2>&1; then add_unique PROTECTED_FOUND "service $u active"; fi
  done
  PRIMARY_IFACE="$(primary_iface)"
  PRIMARY_IP_VAL="$(current_primary_ip || true)"
  [[ -n "$PRIMARY_IFACE" ]] && add_unique PROTECTED_FOUND "primary interface at detection: $PRIMARY_IFACE"
  [[ -n "$PRIMARY_IP_VAL" ]] && add_unique PROTECTED_FOUND "primary IPv4 at detection: $PRIMARY_IP_VAL"
  local _routes; _routes="$(ip route 2>/dev/null || true)"
  if [[ "$_routes" == *"default "* ]]; then add_unique PROTECTED_FOUND "default route present: $(printf '%s\n' "$_routes" | grep '^default ' | head -1)"; fi
  UFW_STATE_BEFORE="$(ufw status 2>/dev/null | head -1 || echo unknown)"
  add_unique PROTECTED_FOUND "UFW state at detection: ${UFW_STATE_BEFORE} (tool never enables/resets UFW)"
  NETWORK_SNAPSHOT_BEFORE="$(network_snapshot || true)"
  add_unique PROTECTED_FOUND "network snapshot captured (hostname/iface/addrs/routes/DNS) for post-execute comparison"
  local _os; _os="$(os_id_version)"
  if os_supported; then
    add_row "os" "$_os (supported)" "preserve" "Ubuntu 24.04 LTS is the tested target of V1.0"
  else
    add_row "os" "$_os (NOT supported by V1.0)" "execute refused" "only Ubuntu 24.04 LTS is supported in V1.0; detection is read-only"
  fi
  add_row "protected:ssh+fail2ban+network" "${#PROTECTED_FOUND[@]} checks recorded" "KEEP everything in PROTECTED_COMPONENTS.md" "see report section PROTECTED"
}
run_detection() {
  DETECTED_ENGINES=(); DETECTED_PANELS=(); PLAN_PACKAGES=(); PLAN_DIRS=(); PLAN_FILES=(); PLAN_UNITS=(); PLAN_TIMERS=(); PLAN_CRON=()
  DOCKER_CONTAINERS=(); DOCKER_IMAGES=(); DOCKER_VOLUMES=(); DOCKER_NETWORKS=(); DOCKER_PACKAGES=(); FIREWALL_PLAN=(); VPN_INTERFACES=(); WEB_REVIEW=(); CERT_PLAN=()
  DOCKER_LINKED_CONTAINERS=(); DOCKER_UNKNOWN_CONTAINERS=(); DOCKER_LINKED_IMAGES=(); DOCKER_UNKNOWN_IMAGES=()
  DOCKER_LINKED_VOLUMES=(); DOCKER_UNKNOWN_VOLUMES=(); DOCKER_LINKED_NETWORKS=(); DOCKER_UNKNOWN_NETWORKS=()
  DOCKER_DAEMON_UNAVAILABLE=0
  F2B_TABLES=(); AUTHKEY_FILES=(); F2B_PRESENT=0; F2B_DBFILE=""; F2B_BANNED_BEFORE=""; SSH_FINGERPRINTS_BEFORE=""
  detect_binaries || warn "detect_binaries finished non-zero (continuing)"
  detect_systemd || warn "detect_systemd finished non-zero (continuing)"
  detect_processes || warn "detect_processes finished non-zero (continuing)"
  detect_packages || warn "detect_packages finished non-zero (continuing)"
  detect_filesystem || warn "detect_filesystem finished non-zero (continuing)"
  detect_docker || warn "detect_docker finished non-zero (continuing)"
  detect_web_and_certs || warn "detect_web_and_certs finished non-zero (continuing)"
  detect_cron || warn "detect_cron finished non-zero (continuing)"
  detect_interfaces || warn "detect_interfaces finished non-zero (continuing)"
  detect_firewall || warn "detect_firewall finished non-zero (continuing)"
  detect_protected || warn "detect_protected finished non-zero (continuing)"
}
# ---------------------------------------------------------------------------
# Report
# ---------------------------------------------------------------------------
write_report() {
  local out="$1" kind="$2"
  mkdir -p "$(dirname "$out")"
  {
    echo "VPN CLEANER $kind REPORT"
    echo "generated: $(date -u '+%Y-%m-%dT%H:%M:%SZ')"
    echo "tool version: $VERSION"
    echo "host (detected): $(current_hostname)  os: $(os_id_version)  ssh_port: ${SSH_PORT_VAL:-$(ssh_port || echo unknown)}"
    echo "primary interface/ip: ${PRIMARY_IFACE:-$(primary_iface)} / ${PRIMARY_IP_VAL:-$(current_primary_ip || echo unknown)}"
    echo "fail2ban: $(if [[ "$F2B_PRESENT" == "1" ]]; then echo "installed (db: ${F2B_DBFILE:-$(f2b_dbfile)}, tables: $(join_space "${F2B_TABLES[@]:-(none discovered)}"))"; else echo "not installed"; fi)"
    echo "mode: $MODE"
    echo ""
    echo "== COMPONENT TABLE (component | detected | planned | reason) =="
    printf '%-55s | %-28s | %-44s | %s\n' "Component" "Detected" "Planned to delete" "Reason"
    printf '%s\n' "--------------------------------------------------------------------------------"
    if ((${#TABLE_ROWS[@]} == 0)); then echo "(no VPN/panel/docker components detected)"; else printf '%s\n' "${TABLE_ROWS[@]}"; fi
    echo ""
    echo "== DOCKER (what would be removed) =="
    echo "containers: ${#DOCKER_CONTAINERS[@]}  images(unique ids): ${#DOCKER_IMAGES[@]}  volumes: ${#DOCKER_VOLUMES[@]}  custom networks: $(join_space "${DOCKER_NETWORKS[@]:-(none)}")"
    echo "docker packages: $(join_space "${DOCKER_PACKAGES[@]:-(none installed from known list)}")"
    echo ""
    echo "== APT PACKAGES PLANNED FOR PURGE (present ones only, simulation-guarded in execute) =="
    if ((${#PLAN_PACKAGES[@]} == 0)); then echo "(none)"; else printf '  %s\n' "${PLAN_PACKAGES[@]}"; fi
    echo ""
    echo "== DIRECTORIES PLANNED FOR REMOVAL (exact paths, guarded) =="
    if ((${#PLAN_DIRS[@]} == 0)); then echo "(none)"; else printf '  %s\n' "${PLAN_DIRS[@]}"; fi
    echo ""
    echo "== FILES PLANNED FOR REMOVAL (exact paths, guarded) =="
    if ((${#PLAN_FILES[@]} == 0)); then echo "(none)"; else printf '  %s\n' "${PLAN_FILES[@]}"; fi
    echo ""
    echo "== SYSTEMD UNITS / TIMERS PLANNED =="
    echo "units: $(join_space "${PLAN_UNITS[@]:-(none)}")"
    echo "timers: $(join_space "${PLAN_TIMERS[@]:-(none)}")"
    echo "cron files: $(join_space "${PLAN_CRON[@]:-(none)}")"
    echo ""
    echo "== VPN INTERFACES PLANNED =="
    echo "$(join_space "${VPN_INTERFACES[@]:-(none)}")"
    echo ""
    echo "== FIREWALL IMPACT =="
    echo "No flush commands are used by this tool."
    if ((${#FIREWALL_PLAN[@]} == 0)); then echo "(no firewall objects planned; Docker/unknown rules are reported in the table above)"; else printf '  %s\n' "${FIREWALL_PLAN[@]}"; fi
    echo "Fail2Ban nft tables ($(join_space "${F2B_TABLES[@]:-(none discovered)}")): PRESERVED. Unknown nft tables: KEEP (manual review)."
    echo ""
    echo "== WHAT WILL BE PRESERVED (protected checks found) =="
    if ((${#PROTECTED_FOUND[@]} == 0)); then echo "(none recorded)"; else printf '  - %s\n' "${PROTECTED_FOUND[@]}"; fi
    echo ""
    echo "== NETWORK SNAPSHOT (captured at detection; execute compares it afterwards) =="
    if [[ -n "${NETWORK_SNAPSHOT_BEFORE:-}" ]]; then printf '%s\n' "$NETWORK_SNAPSHOT_BEFORE"; else echo "(not captured)"; fi
    echo ""
    echo "== MANUAL REVIEW REQUIRED =="
    if ((${#REVIEW_ITEMS[@]} == 0)); then echo "(see KEEP - manual review rows in the table)"; else printf '  - %s\n' "${REVIEW_ITEMS[@]}"; fi
    echo ""
    echo "== END =="
  } > "$out"
  cat "$out"
}
# ---------------------------------------------------------------------------
# Execute helpers (never called in dry-run/report/self-test)
# ---------------------------------------------------------------------------
apt_purge_guarded() {
  local -a pkgs=("$@")
  ((${#pkgs[@]} == 0)) && { log "apt purge: no packages"; return 0; }
  log "apt purge simulation for: $(join_space "${pkgs[@]}")"
  local sim="" sim_rc=0
  sim="$(apt-get -s purge -y "${pkgs[@]}" 2>&1)" || sim_rc=$?
  printf '%s\n' "$sim" > "$REPORTS_DIR/apt-simulation-$TS.log"
  if [[ "$sim_rc" != "0" ]]; then
    die "apt-get simulation failed (exit=$sim_rc) — real purge REFUSED. Simulation output saved to $REPORTS_DIR/apt-simulation-$TS.log"
  fi
  # The simulation must have formed a complete, sane plan before any real purge.
  printf '%s\n' "$sim" | grep -q 'packages will be REMOVED:' || die "apt simulation produced no removal plan — refusing real purge (see $REPORTS_DIR/apt-simulation-$TS.log)"
  local remv bad=""
  while IFS= read -r remv; do
    [[ "$remv" =~ ^(Remv|Purg)[[:space:]]+([^[:space:]]+) ]] || continue
    local rpkg="${BASH_REMATCH[2]}"
    if in_array "$rpkg" "${PROTECTED_PACKAGES[@]}"; then bad="$bad $rpkg"; fi
    case "$rpkg" in linux-image-*|linux-modules-*|linux-headers-*) bad="$bad $rpkg";; esac
  done < <(printf '%s\n' "$sim" | grep -E '^(Remv|Purg) ' || true)
  [[ -n "$bad" ]] && die "apt simulation would remove protected packages:$bad — aborting before purge"
  # Every requested package must appear in the simulated removal plan.
  local _want
  for _want in "${pkgs[@]}"; do
    if ! printf '%s\n' "$sim" | grep -Eq "^(Remv|Purg)[[:space:]]+${_want}([[:space:]]|\$)"; then
      die "apt simulation does not plan to remove requested package '$_want' — refusing real purge (see $REPORTS_DIR/apt-simulation-$TS.log)"
    fi
  done
  log "apt simulation OK (exit=0, plan covers all ${#pkgs[@]} requested package(s), no protected packages)"
  DEBIAN_FRONTEND=noninteractive apt-get purge -y "${pkgs[@]}" || die "apt-get purge failed for: $(join_space "${pkgs[@]}")"
}
BACKUP_ROOT="/var/backups/vps-vpn-cleaner"
backup_protected() {
  # Backups live in a persistent root-only location — never only in /tmp or
  # next to a possibly ephemeral script copy. Verified before proceeding.
  local bdir="$BACKUP_ROOT/pre-execute-$TS"
  mkdir -p "$bdir" || die "cannot create backup dir $bdir"
  chmod 700 "$BACKUP_ROOT" "$bdir" 2>/dev/null || true
  log "backing up protected configs to $bdir"
  collect_authorized_keys
  local -a files=()
  local f
  for f in "$ROOT_PREFIX/etc/ssh/sshd_config" "$ROOT_PREFIX/etc/ssh/sshd_config.d" "$ROOT_PREFIX/etc/fail2ban"; do
    [[ -e "$f" ]] && files+=("$f")
  done
  for f in "${AUTHKEY_FILES[@]}"; do files+=("$f"); done
  if ((${#files[@]} > 0)); then
    tar -czpf "$bdir/protected-configs-$TS.tar.gz" -P "${files[@]}" 2>/dev/null || warn "protected-config tar returned non-zero (some files may be missing; recorded)"
  else
    warn "no protected config files found to back up"
  fi
  F2B_DBFILE="$(f2b_dbfile)"
  if [[ -f "$F2B_DBFILE" ]] && command -v python3 >/dev/null 2>&1; then
    python3 - "$F2B_DBFILE" "$bdir/fail2ban.sqlite3" <<'PY' || warn "sqlite backup via python failed"
import sqlite3, sys
src = sqlite3.connect("file:%s?mode=ro" % sys.argv[1], uri=True)
dst = sqlite3.connect(sys.argv[2])
with dst:
    src.backup(dst)
print("fail2ban sqlite backed up")
PY
  fi
  { printf '%s\n' "${SSH_T_BEFORE:-}"; echo "---"; nft list ruleset 2>&1; echo "---"; ufw status verbose 2>&1; } > "$bdir/network-baseline.txt" 2>&1 || true
  # Verify the backup BEFORE any deletion is allowed to proceed.
  local _tar="$bdir/protected-configs-$TS.tar.gz"
  [[ -s "$_tar" ]] || die "backup verification failed: tar archive missing/empty at $_tar — refusing to delete anything"
  tar -tzf "$_tar" > "$bdir/backup-manifest.txt" 2>/dev/null || die "backup verification failed: tar archive unreadable — refusing to delete anything"
  if [[ "$F2B_PRESENT" == "1" ]]; then
    [[ -s "$bdir/fail2ban.sqlite3" ]] || die "backup verification failed: Fail2Ban SQLite backup missing/empty — refusing to delete anything"
  fi
  chmod 600 "$bdir"/*.tar.gz "$bdir"/fail2ban.sqlite3 2>/dev/null || true
  log "backup verified: $bdir (tar listing: $(wc -l < "$bdir/backup-manifest.txt") entries)"
}
prechecks_execute() {
  # Test-only overrides must never weaken a real run: reject every
  # VPN_CLEANER_* env var except the integrity checksum expectation.
  local _bad_env="" _k
  while IFS= read -r _k; do
    [[ "$_k" == "VPN_CLEANER_EXPECTED_SHA256" ]] && continue
    [[ -n "${!_k:-}" ]] && _bad_env+=" $_k"
  done < <(compgen -e VPN_CLEANER_ 2>/dev/null | sort -u || true)
  [[ -z "$_bad_env" ]] || die "test override env vars must be unset for --execute:$_bad_env"
  [[ -z "$ROOT_PREFIX" ]] || die "VPN_CLEANER_ROOT_PREFIX is set — refusing --execute with a test root override"
  [[ "${EUID:-$(id -u)}" == "0" ]] || die "execute requires root"
  if [[ -r "$SCRIPT_PATH" ]]; then
    bash -n "$SCRIPT_PATH" || die "downloaded script fails syntax check (truncated/corrupt download?)"
    if [[ -n "${VPN_CLEANER_EXPECTED_SHA256:-}" ]]; then
      local _sum; _sum="$(sha256sum "$SCRIPT_PATH" 2>/dev/null | awk '{print $1}')"
      [[ "$_sum" == "$VPN_CLEANER_EXPECTED_SHA256" ]] || die "script SHA256 mismatch (expected $VPN_CLEANER_EXPECTED_SHA256, got $_sum)"
    fi
  fi
  os_supported || die "unsupported OS: detected '$(os_id_version)'; V1.0 supports Ubuntu 24.04 LTS only — refusing to execute"
  local _hn; _hn="$(current_hostname)"
  [[ -n "$_hn" && "$_hn" != "unknown" ]] || die "could not determine hostname"
  [[ -z "${EXPECTED_HOSTNAME:-}" || "$_hn" == "$EXPECTED_HOSTNAME" ]] || die "hostname mismatch: got $_hn, expected $EXPECTED_HOSTNAME"
  local _pre_routes _pre_ip4
  PRIMARY_IFACE="$(primary_iface)"
  PRIMARY_IP_VAL="$(current_primary_ip || true)"
  [[ -n "$PRIMARY_IFACE" ]] || die "could not determine primary interface from default route"
  [[ -n "$PRIMARY_IP_VAL" ]] || die "could not determine primary IPv4 address"
  [[ -z "${EXPECTED_IP:-}" || "$PRIMARY_IP_VAL" == "$EXPECTED_IP" ]] || die "primary IP mismatch: got $PRIMARY_IP_VAL, expected $EXPECTED_IP"
  _pre_routes="$(ip route 2>/dev/null || true)"
  [[ "$_pre_routes" == *"default "* ]] || die "no default route"
  _pre_ip4="$(ip -4 addr 2>/dev/null || true)"
  [[ "$_pre_ip4" == *"$PRIMARY_IP_VAL"* ]] || die "primary IP $PRIMARY_IP_VAL not present on host interfaces"
  sshd -t || die "sshd -t failed"
  SSH_T_BEFORE="$(sshd -T 2>/dev/null || true)"
  [[ -n "$SSH_T_BEFORE" ]] || die "sshd -T produced no output"
  SSH_PORT_VAL="$(ssh_port || true)"
  # SSH preservation is snapshot-based: whatever auth configuration exists now
  # must still be exactly intact afterwards. Key login, if enabled, needs keys.
  collect_authorized_keys
  SSH_FINGERPRINTS_BEFORE="$(authkey_fingerprints || true)"
  if printf '%s\n' "$SSH_T_BEFORE" | grep -qx 'pubkeyauthentication yes'; then
    ((${#AUTHKEY_FILES[@]} > 0)) || die "pubkeyauthentication is enabled but no authorized_keys file was found for root/current/sudo user"
  fi
  # Fail2Ban: preserve dynamically if installed; record absence honestly.
  if f2b_present; then
    F2B_PRESENT=1
    systemctl is-active fail2ban.service >/dev/null 2>&1 || die "fail2ban is installed but not active (refusing to proceed)"
    F2B_DBFILE="$(f2b_dbfile)"
    [[ -f "$F2B_DBFILE" ]] || die "fail2ban DB missing at discovered path: $F2B_DBFILE"
    F2B_BANNED_BEFORE="$(f2b_banned_ips || true)"
    local _ruleset _ft
    _ruleset="$(nft list ruleset 2>/dev/null || true)"
    while IFS= read -r _ft; do
      [[ -z "$_ft" ]] && continue
      add_unique F2B_TABLES "$_ft"
      nft list table $_ft >/dev/null 2>&1 || die "Fail2Ban nft table missing: $_ft"
    done < <(f2b_tables_from_ruleset "$_ruleset" || true)
  else
    F2B_PRESENT=0
    log "fail2ban not installed on this host — nothing to preserve (recorded, not claimed as preserved)"
  fi
  log "prechecks passed: host=$_hn os=$(os_id_version) iface=$PRIMARY_IFACE ip=$PRIMARY_IP_VAL ssh_port=${SSH_PORT_VAL:-unknown} fail2ban_present=$F2B_PRESENT"
}
confirm_execute() {
  local phrase; phrase="$(confirmation_phrase)"
  local reply=""
  echo "About to DELETE VPN software from $(current_hostname) ($(os_id_version), primary IP ${PRIMARY_IP_VAL:-unknown})."
  echo "Type exactly: $phrase"
  [[ -r /dev/tty && -w /dev/tty ]] || die "interactive terminal required for --execute (run under ssh -tt; refusing without a TTY)"
  read -r reply < /dev/tty || true
  [[ "$reply" == "$phrase" ]] || die "confirmation phrase mismatch — aborting, nothing was deleted"
  log "confirmation received"
}
confirm_docker() {
  DOCKER_MODE="full"
  command -v docker >/dev/null 2>&1 || return 0
  docker info >/dev/null 2>&1 || die "Docker daemon unavailable — aborting before any deletion; restore Docker (systemctl start docker) and re-run"
  local _has_objs=0
  ((${#DOCKER_CONTAINERS[@]} > 0 || ${#DOCKER_IMAGES[@]} > 0 || ${#DOCKER_VOLUMES[@]} > 0 || ${#DOCKER_NETWORKS[@]} > 0)) && _has_objs=1
  [[ "$_has_objs" == "1" ]] || { log "no Docker objects detected; no separate Docker confirmation needed"; return 0; }
  local hn; hn="$(current_hostname)"
  echo ""
  echo "Docker objects detected on this host:"
  echo "  linked to VPN (will be removed in either mode): containers=[$(join_space "${DOCKER_LINKED_CONTAINERS[@]:-}")] images=${#DOCKER_LINKED_IMAGES[@]} volumes=${#DOCKER_LINKED_VOLUMES[@]} networks=[$(join_space "${DOCKER_LINKED_NETWORKS[@]:-}")]"
  echo "  UNKNOWN (no proven VPN link): containers=[$(join_space "${DOCKER_UNKNOWN_CONTAINERS[@]:-}")] images=${#DOCKER_UNKNOWN_IMAGES[@]} volumes=${#DOCKER_UNKNOWN_VOLUMES[@]} networks=[$(join_space "${DOCKER_UNKNOWN_NETWORKS[@]:-}")]"
  [[ -r /dev/tty && -w /dev/tty ]] || die "interactive terminal required for Docker confirmation (ssh -tt)"
  local reply="" linked_phrase full_phrase
  linked_phrase="DELETE LINKED DOCKER FROM $hn"
  full_phrase="DELETE ALL DOCKER FROM $hn"
  if ((${#DOCKER_UNKNOWN_CONTAINERS[@]} == 0 && ${#DOCKER_UNKNOWN_IMAGES[@]} == 0 && ${#DOCKER_UNKNOWN_VOLUMES[@]} == 0 && ${#DOCKER_UNKNOWN_NETWORKS[@]} == 0)); then
    echo "All detected Docker objects are linked to the VPN installation."
    echo "Type exactly: $full_phrase"
    read -r reply < /dev/tty || true
    [[ "$reply" == "$full_phrase" ]] || die "Docker confirmation mismatch — aborting before any deletion"
    DOCKER_MODE="full"
  else
    echo "WARNING: objects without proven VPN link were detected (listed above as UNKNOWN)."
    echo "They will be KEPT, and the Docker engine itself will NOT be removed, unless you explicitly confirm full removal:"
    echo "  linked-only: $linked_phrase"
    echo "  full Docker: $full_phrase"
    read -r reply < /dev/tty || true
    if [[ "$reply" == "$linked_phrase" ]]; then
      DOCKER_MODE="linked-only"
    elif [[ "$reply" == "$full_phrase" ]]; then
      DOCKER_MODE="full"
    else
      die "Docker confirmation mismatch — aborting before any deletion (unknown objects were NOT confirmed)"
    fi
  fi
  log "Docker mode: $DOCKER_MODE"
}
run_execute() {
  prechecks_execute
  run_detection
  write_report "$REPORTS_DIR/execute-plan-$TS.txt" "EXECUTE-PLAN"
  backup_protected
  confirm_execute
  confirm_docker
  # Stage 2: stop linked non-docker units/timers we planned (never protected units).
  # Fail-safe: a unit we can see but cannot stop aborts the run before any deletion.
  local u
  for u in "${PLAN_UNITS[@]}" "${PLAN_TIMERS[@]}"; do
    in_array "$u" "${PROTECTED_UNITS[@]}" && { warn "skip protected unit $u"; continue; }
    if systemctl cat "$u" >/dev/null 2>&1; then
      systemctl disable --now "$u" >/dev/null 2>&1 || die "failed to disable planned unit $u — aborting before deletions (state unverified)"
      log "stopped+disabled $u"
    else
      log "planned unit $u not loaded (already gone) — skipping"
    fi
  done
  # Stage 3-5: Docker (mode from confirm_docker: full | linked-only).
  # Fail-safe: any stop/remove failure aborts BEFORE package purge or dir deletion.
  if command -v docker >/dev/null 2>&1; then
    docker info >/dev/null 2>&1 || die "Docker daemon unavailable — aborting; restore Docker daemon and re-run (nothing in Docker storage was touched)"
    local -a _rm_containers=() _rm_images=() _rm_volumes=() _rm_networks=()
    if [[ "$DOCKER_MODE" == "linked-only" ]]; then
      _rm_containers=("${DOCKER_LINKED_CONTAINERS[@]}")
      _rm_images=("${DOCKER_LINKED_IMAGES[@]}")
      _rm_volumes=("${DOCKER_LINKED_VOLUMES[@]}")
      _rm_networks=("${DOCKER_LINKED_NETWORKS[@]}")
    else
      _rm_containers=("${DOCKER_LINKED_CONTAINERS[@]}" "${DOCKER_UNKNOWN_CONTAINERS[@]}")
      _rm_images=("${DOCKER_IMAGES[@]}")
      _rm_volumes=("${DOCKER_VOLUMES[@]}")
      _rm_networks=("${DOCKER_NETWORKS[@]}")
    fi
    if ((${#_rm_containers[@]} > 0)); then
      docker stop "${_rm_containers[@]}" >/dev/null 2>&1 || die "docker stop failed for selected containers — aborting before package/dir removal"
      docker rm -f "${_rm_containers[@]}" >/dev/null 2>&1 || die "docker rm failed — aborting before package/dir removal"
    fi
    if ((${#_rm_images[@]} > 0)); then docker rmi -f "${_rm_images[@]}" >/dev/null 2>&1 || die "docker rmi failed — aborting before package/dir removal"; fi
    if ((${#_rm_volumes[@]} > 0)); then docker volume rm -f "${_rm_volumes[@]}" >/dev/null 2>&1 || die "docker volume rm failed — aborting before package/dir removal"; fi
    local n
    for n in "${_rm_networks[@]}"; do docker network rm "$n" >/dev/null 2>&1 || die "docker network rm '$n' failed — aborting before package/dir removal"; done
    if [[ "$DOCKER_MODE" == "full" ]]; then
      for u in docker.socket docker.service containerd.service; do
        if systemctl cat "$u" >/dev/null 2>&1; then
          systemctl disable --now "$u" >/dev/null 2>&1 || die "failed to disable $u — aborting before package removal"
        fi
      done
    else
      log "linked-only mode: Docker engine, units and storage are KEPT (unknown objects remain)"
    fi
  fi
  if [[ "$DOCKER_MODE" == "full" && ${#DOCKER_PACKAGES[@]} -gt 0 ]]; then apt_purge_guarded "${DOCKER_PACKAGES[@]}" || die "docker package purge failed — aborting"; fi
  # Docker apt repo (exact file verified to contain download.docker.com at detection; full mode only)
  local repo="/etc/apt/sources.list.d/docker.list"
  if [[ "$DOCKER_MODE" == "full" ]] && is_planned_path "$(normalize_path "$repo")" && [[ -f "$repo" ]]; then
    assert_safe_removal_path "$repo"
    rm -f -- "$repo" || die "failed to remove docker apt source $repo"
    log "removed docker apt source $repo"
  fi
  # Stage 6-7: planned dirs/files (panel/VPN configs, linked web/certs are inside planned dirs or planned paths)
  local p
  for p in "${PLAN_DIRS[@]}"; do
    if [[ "$DOCKER_MODE" == "linked-only" ]]; then
      case "$p" in /var/lib/docker|/var/lib/containerd|/etc/docker|/etc/containerd|/opt/containerd|/root/.docker)
        log "linked-only mode: keeping Docker path $p"; continue ;;
      esac
    fi
    assert_safe_removal_path "$p"
    if [[ -d "$p" ]]; then rm -rf -- "$p" || die "rm failed for dir $p"; log "removed dir $p"; fi
  done
  for p in "${PLAN_FILES[@]}" "${PLAN_CRON[@]}"; do
    if [[ "$DOCKER_MODE" == "linked-only" && "$p" == "/etc/apt/keyrings/docker.asc" ]]; then
      log "linked-only mode: keeping Docker apt keyring $p"; continue
    fi
    assert_safe_removal_path "$p"
    if [[ -e "$p" || -L "$p" ]]; then rm -f -- "$p" || die "rm failed for file $p"; log "removed file $p"; fi
  done
  # Remaining non-docker planned packages (engines/panels/linked web) — simulation-guarded.
  local -a other_pkgs=() pkg
  for pkg in "${PLAN_PACKAGES[@]}"; do in_array "$pkg" "${DOCKER_PACKAGES[@]}" || other_pkgs+=("$pkg"); done
  if ((${#other_pkgs[@]} > 0)); then apt_purge_guarded "${other_pkgs[@]}" || die "package purge failed for planned non-docker packages"; fi
  # VPN interfaces (exact names only)
  local iface
  for iface in "${VPN_INTERFACES[@]}"; do ip link delete "$iface" >/dev/null 2>&1 || warn "interface $iface delete failed/absent"; done
  # Firewall stage is verify-only in V1.0: no flush and no manual table deletions.
  # Docker-owned rules are removed by Docker itself; Fail2Ban tables are preserved.
  log "firewall stage: no flush/manual deletions; Docker rules go with Docker; verifying preserved tables next"
  systemctl daemon-reload >/dev/null 2>&1 || true
  apt-get update >/dev/null 2>&1 || warn "apt-get update after repo removal failed (non-fatal)"
  # Stage 11: post-checks — snapshot comparison against pre-execute state.
  sshd -t || die "POST-CHECK FAILED: sshd -t"
  local _sshd_after; _sshd_after="$(sshd -T 2>/dev/null || true)"
  if [[ -n "${SSH_T_BEFORE:-}" ]]; then
    [[ "$_sshd_after" == "$SSH_T_BEFORE" ]] || die "POST-CHECK FAILED: effective sshd configuration changed (compare backups/pre-execute-*/network-baseline.txt)"
  fi
  local _fp_after; _fp_after="$(authkey_fingerprints || true)"
  [[ -n "${SSH_FINGERPRINTS_BEFORE:-}" && "$_fp_after" == "$SSH_FINGERPRINTS_BEFORE" ]] || die "POST-CHECK FAILED: authorized_keys fingerprints changed"
  log "post-check authorized_keys fingerprints unchanged"
  if f2b_present; then
    systemctl is-active fail2ban.service >/dev/null 2>&1 || die "POST-CHECK FAILED: fail2ban not active"
    [[ -f "$F2B_DBFILE" ]] || die "POST-CHECK FAILED: fail2ban DB missing at $F2B_DBFILE"
    local _ft _banned_after _ip
    for _ft in "${F2B_TABLES[@]}"; do
      nft list table $_ft >/dev/null 2>&1 || die "POST-CHECK FAILED: Fail2Ban nft table missing: $_ft"
    done
    _banned_after="$(f2b_banned_ips || true)"
    while IFS= read -r _ip; do
      [[ -z "$_ip" ]] && continue
      printf '%s\n' "$_banned_after" | grep -qx "$_ip" || die "POST-CHECK FAILED: pre-existing Fail2Ban ban lost for $_ip"
    done < <(printf '%s\n' "$F2B_BANNED_BEFORE")
    log "post-check Fail2Ban preserved (service, DB, tables, pre-existing bans)"
  else
    log "post-check: Fail2Ban was not installed before execution and remains absent"
  fi
  local _post_routes; _post_routes="$(ip route 2>/dev/null || true)"
  [[ "$_post_routes" == *"default "* ]] || die "POST-CHECK FAILED: default route lost"
  if [[ -n "${NETWORK_SNAPSHOT_BEFORE:-}" ]]; then
    local _net_after; _net_after="$(network_snapshot || true)"
    [[ "$_net_after" == "$NETWORK_SNAPSHOT_BEFORE" ]] || die "POST-CHECK FAILED: network state changed (hostname/iface/addrs/routes/DNS snapshot differs; see execute-plan report)"
    log "post-check network snapshot unchanged"
  fi
  local ufw_after; ufw_after="$(ufw status 2>/dev/null | head -1 || true)"
  [[ "$ufw_after" == "$UFW_STATE_BEFORE" ]] || warn "UFW state changed: before='$UFW_STATE_BEFORE' after='$ufw_after' (this tool never toggles UFW; investigate)"
  log "post-checks passed (sshd -T unchanged, authorized_keys unchanged, Fail2Ban state preserved if present, default route present)"
  write_report "$REPORTS_DIR/execute-result-$TS.txt" "EXECUTE-RESULT"
  log "DONE. No reboot was performed."
}
# ---------------------------------------------------------------------------
# Self-test (no system changes)
# ---------------------------------------------------------------------------
run_self_test() {
  local pass=0 fail=0
  # All checks in if-conditions so `set -e` does not abort on expected non-zero returns.
  t_pass() { echo "PASS: $1"; pass=$((pass+1)); }
  t_fail() { echo "FAIL: $1"; fail=$((fail+1)); }
  t_protected() { if is_protected_path "$1"; then t_pass "$2"; else t_fail "$2"; fi; }
  t_candidate() { if is_protected_path "$1"; then t_fail "$2"; else t_pass "$2"; fi; }
  t_protected "/" "root / is protected"
  t_protected "/etc" "/etc protected"
  t_protected "/etc/ssh/sshd_config.d/10-example.conf" "any sshd drop-in file is protected"
  t_protected "/root/.ssh/authorized_keys" "authorized_keys protected"
  t_protected "/etc/fail2ban/jail.local" "fail2ban jail.local protected"
  t_protected "/var/lib/fail2ban/fail2ban.sqlite3" "fail2ban sqlite protected"
  t_protected "" "empty path treated as protected"
  t_protected "relative/path" "relative path treated as protected"
  t_protected "/opt/../etc/ssh" "dot-dot path treated as protected"
  t_protected '/opt/example-panel/*' "wildcard path treated as protected"
  t_candidate "/opt/example-panel" "/opt/example-panel is NOT protected (candidate)"
  t_candidate "/usr/local/sbin/example-storage-maintenance" "example maintenance script is NOT protected"
  t_candidate "/etc/systemd/system/example-maintenance.service" "example unit file is NOT protected"
  PLAN_DIRS=("/opt/example-panel"); PLAN_FILES=()
  if assert_safe_removal_path "/opt/example-panel" 2>/dev/null; then t_pass "planned candidate path passes assert"; else t_fail "planned candidate path passes assert"; fi
  if ( assert_safe_removal_path "/opt/some-random-app" ) 2>/dev/null; then t_fail "unplanned path rejected by assert"; else t_pass "unplanned path rejected by assert"; fi
  if ( assert_safe_removal_path "/etc/ssh" ) 2>/dev/null; then t_fail "protected path rejected by assert"; else t_pass "protected path rejected by assert even if called directly"; fi
  local -a empty_arr=()
  add_unique empty_arr "x"
  if [[ "${empty_arr[*]:-}" == "x" ]]; then t_pass "add_unique works from empty array"; else t_fail "add_unique works from empty array"; fi
  add_unique empty_arr "x"
  if [[ "${#empty_arr[@]}" == "1" ]]; then t_pass "add_unique dedupes"; else t_fail "add_unique dedupes"; fi
  if in_array "openssh-server" "${PROTECTED_PACKAGES[@]}"; then t_pass "openssh-server in protected packages"; else t_fail "openssh-server in protected packages"; fi
  t_protected "/etc/ssh/sshd_config.d/99-any-name.conf" "any sshd drop-in name is protected generically"
  local _tmp; _tmp="$(mktemp -d)"
  if [[ -n "$_tmp" && "$_tmp" == /tmp/* ]]; then
    mkdir -p "$_tmp/bin" "$_tmp/etc/ssh/sshd_config.d" "$_tmp/etc/fail2ban"
    printf '#!/bin/sh\necho fixture-host-xyz\n' > "$_tmp/bin/hostname"; chmod +x "$_tmp/bin/hostname"
    printf 'Port 2222\n' > "$_tmp/etc/ssh/sshd_config"
    printf 'dbfile = /custom/fail2ban.sqlite3\n' > "$_tmp/etc/fail2ban/fail2ban.conf"
    local _phrase _p _db
    _phrase="$(PATH="$_tmp/bin:$PATH" confirmation_phrase)"
    if [[ "$_phrase" == "DELETE VPN SOFTWARE FROM fixture-host-xyz" ]]; then t_pass "confirmation phrase comes from hostname command (stubbed)"; else t_fail "confirmation phrase comes from hostname command (stubbed) (got: $_phrase)"; fi
    _p="$(VPN_CLEANER_ROOT_PREFIX="$_tmp" ssh_port)"
    if [[ "$_p" == "2222" ]]; then t_pass "ssh_port reads non-standard port from config fixture"; else t_fail "ssh_port reads non-standard port from config fixture (got: $_p)"; fi
    _db="$(VPN_CLEANER_ROOT_PREFIX="$_tmp" f2b_dbfile)"
    if [[ "$_db" == "/custom/fail2ban.sqlite3" ]]; then t_pass "f2b_dbfile parses configured DB path dynamically"; else t_fail "f2b_dbfile parses configured DB path dynamically (got: $_db)"; fi
    rm -rf -- "$_tmp"
  else
    t_fail "self-test temp dir created"
  fi
  echo "SELF-TEST: pass=$pass fail=$fail"
  [[ "$fail" == "0" ]]
}
usage() {
  cat <<EOF
Usage: $0 [--dry-run|--report|--execute|--self-test|--version|--help]
  (default)      DRY-RUN: detect + report only, delete nothing (also --dry-run / --report)
  --execute      real removal; Ubuntu 24.04 + prechecks + interactive TTY phrase
                 "DELETE VPN SOFTWARE FROM <current-hostname>" required
  --self-test    internal path/argument/portability safety tests, no system changes
  --version      print tool version
  --help         this text
Env overrides (tests/dry-run only; rejected in --execute except the SHA256 check):
  VPN_CLEANER_ROOT_PREFIX, VPN_CLEANER_DISABLE_DOCKER_DETECT,
  VPN_CLEANER_DISABLE_FAIL2BAN_DETECT, VPN_CLEANER_EXPECTED_HOSTNAME,
  VPN_CLEANER_EXPECTED_IP, VPN_CLEANER_EXPECTED_SHA256, VPN_CLEANER_REPORTS_DIR
EOF
}
main() {
  if [[ "${BASH_VERSION%%.*}" -lt 4 ]]; then echo "bash >=4 required" >&2; exit 2; fi
  MODE="dry-run"
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --dry-run|--report) MODE="dry-run" ;;
      --execute) MODE="execute" ;;
      --self-test) MODE="self-test" ;;
      --version) echo "vpn-cleaner.sh $VERSION (Ubuntu 24.04 LTS)"; exit 0 ;;
      --help|-h) usage; exit 0 ;;
      *) echo "Unknown argument: $1" >&2; usage >&2; exit 2 ;;
    esac
    shift
  done
  mkdir -p "$REPORTS_DIR" 2>/dev/null || true
  case "$MODE" in
    self-test)
      run_self_test
      ;;
    dry-run)
      REPORT_FILE="$REPORTS_DIR/dry-run-$TS.txt"
      LOG_FILE="$REPORTS_DIR/dry-run-$TS.log"
      touch "$LOG_FILE" 2>/dev/null || LOG_FILE=""
      check_commands
      run_detection
      write_report "$REPORT_FILE" "DRY-RUN"
      cp -f "$REPORT_FILE" "$REPORTS_DIR/latest-dry-run.txt" 2>/dev/null || true
      log "DRY-RUN complete. Report: $REPORT_FILE (nothing was deleted)"
      ;;
    execute)
      LOG_FILE="$REPORTS_DIR/execute-$TS.log"
      touch "$LOG_FILE" 2>/dev/null || LOG_FILE=""
      check_commands
      run_execute
      ;;
  esac
}
if [[ "${BASH_SOURCE[0]:-}" == "${0:-}" ]]; then
  main "$@"
fi

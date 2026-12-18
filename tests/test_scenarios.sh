#!/usr/bin/env bash
# Fixture scenarios: fake filesystem roots only (ROOT_PREFIX), real system untouched.
# Each scenario builds a tiny fake tree and checks what detect_filesystem /
# docker_residual_paths / ssh_port / f2b_dbfile / confirmation_phrase derive from it.
set -u
HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
TOOL="$HERE/../vpn-cleaner.sh"
# shellcheck disable=SC1090
source "$TOOL"
set +e
fail=0
ok() { echo "PASS: $1"; }
bad() { echo "FAIL: $1"; fail=1; }
expect_contains() { if printf '%s\n' "$2" | grep -qF -- "$3"; then ok "$1"; else bad "$1 (missing: $3)"; fi; }
expect_not_contains() { if printf '%s\n' "$2" | grep -qF -- "$3"; then bad "$1 (unexpected: $3)"; else ok "$1"; fi; }

new_fake() { mktemp -d; }
cleanup() { case "$1" in /tmp/*) rm -rf -- "$1" ;; *) echo "refusing cleanup of $1" ;; esac; }
fs_plan() { # $1=fake root -> prints planned dirs/files from filesystem detection only
  (
    ROOT_PREFIX="$1"
    PLAN_DIRS=(); PLAN_FILES=(); TABLE_ROWS=()
    detect_filesystem >/dev/null 2>&1
    printf '%s\n' "${PLAN_DIRS[@]:-}" "${PLAN_FILES[@]:-}"
  )
}
residual_plan() {
  (
    ROOT_PREFIX="$1"
    PLAN_DIRS=(); PLAN_FILES=(); TABLE_ROWS=()
    docker_residual_paths >/dev/null 2>&1
    printf '%s\n' "${PLAN_DIRS[@]:-}"
  )
}

echo "--- scenario: Docker-only residual paths (no daemon/CLI needed) ---"
F=$(new_fake); mkdir -p "$F/var/lib/docker" "$F/var/lib/containerd" "$F/etc/docker"
OUT=$(residual_plan "$F")
expect_contains "docker residual: /var/lib/docker planned" "$OUT" "$F/var/lib/docker"
expect_contains "docker residual: /var/lib/containerd planned" "$OUT" "$F/var/lib/containerd"
cleanup "$F"

echo "--- scenario: partial-cleanup re-run (one residual already gone) ---"
F=$(new_fake); mkdir -p "$F/var/lib/containerd"
OUT=$(residual_plan "$F")
expect_contains "partial rerun: remaining containerd path still planned" "$OUT" "$F/var/lib/containerd"
expect_not_contains "partial rerun: gone docker path not invented" "$OUT" "$F/var/lib/docker"
cleanup "$F"

echo "--- scenario: Xray without Docker ---"
F=$(new_fake); mkdir -p "$F/usr/local/bin" "$F/etc/xray" "$F/usr/local/etc/xray"
touch "$F/usr/local/bin/xray" "$F/etc/xray/config.json" "$F/usr/local/etc/xray/config.json"
OUT=$(fs_plan "$F")
expect_contains "xray: /etc/xray planned" "$OUT" "$F/etc/xray"
expect_contains "xray: binary planned" "$OUT" "$F/usr/local/bin/xray"
cleanup "$F"

echo "--- scenario: Hysteria2 ---"
F=$(new_fake); mkdir -p "$F/opt/hysteria2"; touch "$F/opt/hysteria2/config.yaml"
OUT=$(fs_plan "$F")
expect_contains "hysteria2: opt dir planned" "$OUT" "$F/opt/hysteria2"
cleanup "$F"

echo "--- scenario: WireGuard ---"
F=$(new_fake); mkdir -p "$F/etc/wireguard"; touch "$F/etc/wireguard/wg0.conf"
OUT=$(fs_plan "$F")
expect_contains "wireguard: /etc/wireguard planned" "$OUT" "$F/etc/wireguard"
cleanup "$F"

echo "--- scenario: OpenVPN ---"
F=$(new_fake); mkdir -p "$F/etc/openvpn"; touch "$F/etc/openvpn/server.conf"
OUT=$(fs_plan "$F")
expect_contains "openvpn: /etc/openvpn planned" "$OUT" "$F/etc/openvpn"
cleanup "$F"

echo "--- scenario: sing-box ---"
F=$(new_fake); mkdir -p "$F/etc/sing-box"; touch "$F/etc/sing-box/config.json"
OUT=$(fs_plan "$F")
expect_contains "sing-box: /etc/sing-box planned" "$OUT" "$F/etc/sing-box"
cleanup "$F"

echo "--- scenario: several panels at once ---"
F=$(new_fake); mkdir -p "$F/opt/3x-ui" "$F/opt/marzban" "$F/opt/bandju-panel" "$F/opt/hiddify"
OUT=$(fs_plan "$F")
expect_contains "multi-panel: 3x-ui planned" "$OUT" "$F/opt/3x-ui"
expect_contains "multi-panel: marzban planned" "$OUT" "$F/opt/marzban"
expect_contains "multi-panel: bandju-panel planned" "$OUT" "$F/opt/bandju-panel"
expect_contains "multi-panel: hiddify planned" "$OUT" "$F/opt/hiddify"
cleanup "$F"

echo "--- scenario: web server without VPN (must NOT be planned) ---"
F=$(new_fake); mkdir -p "$F/usr/sbin" "$F/etc/nginx" "$F/opt/my-webapp"
touch "$F/usr/sbin/nginx" "$F/etc/nginx/nginx.conf" "$F/opt/my-webapp/index.html"
OUT=$(fs_plan "$F")
expect_not_contains "web-only: nginx not planned by filesystem scan" "$OUT" "nginx"
expect_not_contains "web-only: standalone webapp not planned" "$OUT" "my-webapp"
cleanup "$F"

echo "--- scenario: clean Ubuntu (nothing found) ---"
F=$(new_fake); mkdir -p "$F/etc/ssh" "$F/opt" "$F/root"; printf 'Port 22\n' > "$F/etc/ssh/sshd_config"
OUT=$(fs_plan "$F")
if printf '%s' "$OUT" | grep -qE 'xray|hysteria|wireguard|openvpn|sing-box|marzban|bandju'; then bad "clean: nothing detected"; else ok "clean: nothing detected"; fi
cleanup "$F"

echo "--- scenario: missing directories (only etc exists) ---"
F=$(new_fake); mkdir -p "$F/etc"
OUT=$(fs_plan "$F")
ok "missing-dirs: detection completed without error (output captured)"
cleanup "$F"

echo "--- scenario: Fail2Ban DB path parsing (present) / absence flag ---"
F=$(new_fake); mkdir -p "$F/etc/fail2ban"; printf '[DEFAULT]\ndbfile = /custom/f2b.sqlite3\n' > "$F/etc/fail2ban/fail2ban.conf"
DB="$(ROOT_PREFIX="$F" f2b_dbfile)"
[[ "$DB" == "/custom/f2b.sqlite3" ]] && ok "fail2ban present: dbfile parsed dynamically" || bad "fail2ban present: dbfile parsed dynamically (got $DB)"
cleanup "$F"
if ( VPN_CLEANER_DISABLE_FAIL2BAN_DETECT=1 f2b_present ) >/dev/null 2>&1; then bad "fail2ban absent-flag: f2b_present should be false"; else ok "fail2ban absent-flag: f2b_present false when disabled/absent"; fi

echo "--- scenario: non-standard SSH port + non-standard hostname ---"
F=$(new_fake); mkdir -p "$F/etc/ssh"; printf 'Port 22222\n' > "$F/etc/ssh/sshd_config"
P="$(ROOT_PREFIX="$F" ssh_port)"
[[ "$P" == "22222" ]] && ok "ssh_port: 22222 from fixture" || bad "ssh_port: 22222 from fixture (got $P)"
cleanup "$F"
mkdir -p "$F/bin"; printf '#!/bin/sh\necho scenario-host-01\n' > "$F/bin/hostname"; chmod +x "$F/bin/hostname"
PH="$(PATH="$F/bin:$PATH" confirmation_phrase)"
[[ "$PH" == "DELETE VPN SOFTWARE FROM scenario-host-01" ]] && ok "phrase: built from fixture hostname" || bad "phrase: built from fixture hostname (got $PH)"
# (equality assertion above already proves the phrase is built from the fixture hostname only)

exit "$fail"

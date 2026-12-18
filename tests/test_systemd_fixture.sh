#!/usr/bin/env bash
# systemd fixture: a custom fake VPN unit+timer under a fake root is planned;
# protected units (ssh/fail2ban/network) are never planned.
set -u
HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
TOOL="$HERE/../vpn-cleaner.sh"
# shellcheck disable=SC1090
source "$TOOL"
set +e
fail=0
TMP="$(mktemp -d)"
mkdir -p "$TMP/etc/systemd/system" "$TMP/opt/example-xray"
cat > "$TMP/etc/systemd/system/example-xray.service" <<'EOF'
[Unit]
Description=Example VPN service (fixture)
[Service]
ExecStart=/opt/example-xray/run.sh
EOF
printf '[Timer]\nOnCalendar=weekly\n[Install]\nWantedBy=timers.target\n' > "$TMP/etc/systemd/system/example-xray.timer"
touch "$TMP/opt/example-xray/run.sh"
OUT="$(
  TMP="$TMP" bash -c '
    source "'"$TOOL"'"
    ROOT_PREFIX="$TMP"
    PLAN_UNITS=(); PLAN_TIMERS=(); TABLE_ROWS=()
    detect_systemd >/dev/null 2>&1
    IFS=$'"'"' \t\n'"'"'
    echo "UNITS:${PLAN_UNITS[*]:-}"
    echo "TIMERS:${PLAN_TIMERS[*]:-}"
  ' 2>/dev/null
)"
for want in "example-xray.service" "example-xray.timer"; do
  if printf '%s' "$OUT" | grep -q -- "$want"; then echo "PASS: planned $want"; else echo "FAIL: planned $want"; printf '%s\n' "$OUT"; fail=1; fi
done
for bad in "ssh.service" "ssh.socket" "fail2ban.service" "systemd-networkd"; do
  if printf '%s' "$OUT" | grep -qw -- "$bad"; then echo "FAIL: protected unit planned: $bad"; fail=1; else echo "PASS: protected not planned: $bad"; fi
done
rm -rf -- "$TMP"
exit "$fail"

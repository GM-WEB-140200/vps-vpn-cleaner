#!/usr/bin/env bash
# Detection assertions on the LIVE-HOST fixture (expects the Banjo/Docker stack
# of the original development VPS). This is a local fixture only — on any other
# host the test skips instead of failing. Portable scenarios live in
# test_scenarios.sh.
set -u
if [[ ! -d /opt/bandju-panel ]]; then
  echo "SKIP test_detection: live-host fixture (/opt/bandju-panel) absent on this host"
  exit 0
fi
HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
TOOL="$HERE/../vpn-cleaner.sh"
OUT="$(mktemp)"
"$TOOL" --dry-run >"$OUT" 2>&1; rc=$?
fail=0
[[ $rc -eq 0 ]] || { echo "FAIL dry-run rc=$rc"; fail=1; }
check() { if grep -q -- "$1" "$OUT"; then echo "PASS detected/mentioned: $1"; else echo "FAIL missing in dry-run output: $1"; fail=1; fi; }
check "bandju-panel"
check "docker-container:xray-reality"
check "docker-container:hysteria2"
check "docker-container:amnezia-awg3"
check "docker-ce"
check "/opt/bandju-panel"
check "bandju-storage-maintenance"
check "inet f2b-table"
check "sshd_config.d present"
check "SSH port at detection"
check "KEEP - protected"
echo "--- dry-run output saved to $OUT (first component rows) ---"
grep -E 'docker-container:|apt-package:docker|directory:/opt/bandju|systemd-(unit|timer):bandju' "$OUT" | head -30 || true
exit "$fail"

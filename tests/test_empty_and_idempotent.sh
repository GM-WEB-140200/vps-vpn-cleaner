#!/usr/bin/env bash
# 1) Empty/fake-root run: no Docker, no VPN dirs -> must complete, report none, delete nothing.
# 2) Idempotency: two dry-runs on the real host produce the same component table (timestamps stripped).
set -u
HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
TOOL="$HERE/../vpn-cleaner.sh"
fail=0
FAKE="$(mktemp -d)"
mkdir -p "$FAKE/etc/ssh" "$FAKE/root/.ssh" "$FAKE/opt" "$FAKE/usr/local/bin"
printf 'Port 22\n' > "$FAKE/etc/ssh/sshd_config"
echo "=== fake-root run ==="
VPN_CLEANER_ROOT_PREFIX="$FAKE" VPN_CLEANER_DISABLE_DOCKER_DETECT=1 VPN_CLEANER_REPORTS_DIR="$FAKE/reports" \
  "$TOOL" --dry-run >"$FAKE/out.txt" 2>&1; rc=$?
if [[ $rc -eq 0 ]] && grep -q "DRY-RUN complete" "$FAKE/out.txt" && ! grep -q "$FAKE/opt/bandju-panel" "$FAKE/out.txt"; then
  echo "PASS fake-root: completes, no candidates invented from empty fake FS (real system units/processes still scoped separately)"
else
  echo "FAIL fake-root rc=$rc"; tail -20 "$FAKE/out.txt"; fail=1
fi
[[ -e "$FAKE/etc/ssh/sshd_config" ]] && echo "PASS fake-root: nothing deleted" || { echo "FAIL fake-root deleted a file"; fail=1; }
rm -rf "$FAKE"

echo "=== idempotency: two dry-runs ==="
A="$(mktemp)"; B="$(mktemp)"
"$TOOL" --dry-run >"$A" 2>&1 || fail=1
"$TOOL" --dry-run >"$B" 2>&1 || fail=1
norm() { sed -E 's/[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]+Z/TIME/g; s/dry-run-[0-9]{14}/dry-run-TS/g; s/execute-[0-9]{14}/execute-TS/g; s/pre-execute-[0-9]{14}/pre-execute-TS/g' "$1"; }
# Fail2Ban banned-IP counts may grow between runs due to live scanners; compare the plan sections only.
plan_section() { sed -n '/== COMPONENT TABLE/,/== END/p' "$1" | grep -vE 'Banned IP list|bans at detection|Currently banned|checks recorded' || true; }
if diff -u <(plan_section "$A") <(plan_section "$B") >/tmp/vc-diff.txt 2>&1; then
  echo "PASS idempotent component table across two dry-runs"
else
  echo "FAIL dry-run tables differ (see /tmp/vc-diff.txt summary):"; head -40 /tmp/vc-diff.txt; fail=1
fi
exit "$fail"

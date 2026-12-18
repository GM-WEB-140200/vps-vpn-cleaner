#!/usr/bin/env bash
# --execute must refuse every test-override env var (except the SHA256 integrity check).
set -u
HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
TOOL="$HERE/../vpn-cleaner.sh"
fail=0
expect_refused() {
  local desc="$1"; shift
  local out rc
  out="$(env "$@" "$TOOL" --execute </dev/null 2>&1)"; rc=$?
  if [[ $rc -ne 0 ]] && printf '%s' "$out" | grep -qE 'test override env vars must be unset|SHA256 mismatch'; then
    echo "PASS: refused ($desc)"
  else
    echo "FAIL: refused ($desc) rc=$rc"; printf '%s\n' "$out" | head -5; fail=1
  fi
}
expect_refused "VPN_CLEANER_HOSTNAME override" VPN_CLEANER_HOSTNAME=spoofed-host
expect_refused "VPN_CLEANER_EXPECTED_HOSTNAME override" VPN_CLEANER_EXPECTED_HOSTNAME=spoofed-host
expect_refused "VPN_CLEANER_EXPECTED_IP override" VPN_CLEANER_EXPECTED_IP=192.0.2.1
expect_refused "VPN_CLEANER_ROOT_PREFIX override" VPN_CLEANER_ROOT_PREFIX=/tmp/nonexistent-fake-root
expect_refused "VPN_CLEANER_DISABLE_DOCKER_DETECT=1" VPN_CLEANER_DISABLE_DOCKER_DETECT=1
expect_refused "VPN_CLEANER_DISABLE_FAIL2BAN_DETECT=1" VPN_CLEANER_DISABLE_FAIL2BAN_DETECT=1
expect_refused "wrong SHA256 expectation (allowed var, integrity check fires)" VPN_CLEANER_EXPECTED_SHA256=0000000000000000000000000000000000000000000000000000000000000000
exit "$fail"

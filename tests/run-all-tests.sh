#!/usr/bin/env bash
# Runs all read-only tests. Never invokes --execute.
set -u
HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
TOOL="$HERE/../vpn-cleaner.sh"
fail=0
run() { echo ""; echo "===== $1 ====="; bash "$HERE/$1"; rc=$?; [[ $rc -eq 0 ]] || { echo "FAILED: $1 (rc=$rc)"; fail=1; }; }
bash -n "$TOOL" && echo "PASS bash -n vpn-cleaner.sh" || { echo "FAIL bash -n"; fail=1; }
if command -v shellcheck >/dev/null 2>&1; then
  shellcheck -S warning "$TOOL" && echo "PASS shellcheck" || { echo "FAIL shellcheck (see output above)"; fail=1; }
else
  echo "SKIP shellcheck (not installed; not installing per task constraints)"
fi
run test_protected_paths.sh
run test_args.sh
run test_scenarios.sh
run test_apt_guard.sh
run test_docker_safety.sh
run test_env_overrides.sh
run test_systemd_fixture.sh
run test_detection.sh
run test_empty_and_idempotent.sh
echo ""
if [[ $fail -eq 0 ]]; then echo "ALL TESTS PASSED"; else echo "SOME TESTS FAILED"; fi
exit "$fail"

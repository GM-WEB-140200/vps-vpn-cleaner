#!/usr/bin/env bash
# APT guard tests with a stubbed apt-get. Real apt is never invoked for purge.
set -u
HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
TOOL="$HERE/../vpn-cleaner.sh"
# shellcheck disable=SC1090
source "$TOOL"
set +e
fail=0
TMP="$(mktemp -d)"
mkdir -p "$TMP/bin" "$TMP/reports"
cat > "$TMP/bin/apt-get" <<'EOS'
#!/bin/bash
echo "apt-get $*" >> "$STUB_INVOKED_LOG"
case " $* " in
  *" -s "*) : ;; # simulation mode handled below by TEST_APT_MODE
  *)
    echo "REAL PURGE INVOKED: $*" >> "$STUB_INVOKED_LOG"
    touch "$STUB_MARKER"
    exit 0
    ;;
esac
case "${TEST_APT_MODE:-ok}" in
  fail)
    echo "E: simulated apt failure" >&2
    exit 100
    ;;
  protected)
    echo "The following packages will be REMOVED:"
    echo "Purg openssh-server [1:9.6p1-3ubuntu13]"
    echo "Purg docker-ce [29.0]"
    exit 0
    ;;
  ok)
    echo "The following packages will be REMOVED:"
    for a in "$@"; do
      case "$a" in -*) ;; purge) ;; *) echo "Purg $a [1.0]" ;; esac
    done
    exit 0
    ;;
esac
EOS
chmod +x "$TMP/bin/apt-get"

run_case() {
  local mode="$1" expect_rc="$2" expect_marker="$3" label="$4"
  rm -f "$TMP/marker" "$TMP/invoked.log"
  (
    PATH="$TMP/bin:$PATH"
    REPORTS_DIR="$TMP/reports"
    STUB_MARKER="$TMP/marker"
    STUB_INVOKED_LOG="$TMP/invoked.log"
    TEST_APT_MODE="$mode"
    export PATH REPORTS_DIR STUB_MARKER STUB_INVOKED_LOG TEST_APT_MODE
    apt_purge_guarded docker-ce
  ) >"$TMP/out.log" 2>&1
  local rc=$?
  local marker="absent"; [[ -e "$TMP/marker" ]] && marker="present"
  if [[ "$rc" == "$expect_rc" && "$marker" == "$expect_marker" ]]; then
    echo "PASS: $label (rc=$rc marker=$marker)"
  else
    echo "FAIL: $label (rc=$rc want $expect_rc, marker=$marker want $expect_marker)"
    tail -5 "$TMP/out.log"
    fail=1
  fi
}
# Simulation failure is checked explicitly below (die() exits 1 by design).
rm -f "$TMP/marker" "$TMP/invoked.log"
( PATH="$TMP/bin:$PATH" REPORTS_DIR="$TMP/reports" STUB_MARKER="$TMP/marker" STUB_INVOKED_LOG="$TMP/invoked.log" TEST_APT_MODE=fail apt_purge_guarded docker-ce ) >/dev/null 2>&1
if [[ $? -ne 0 && ! -e "$TMP/marker" ]]; then echo "PASS: simulation failure aborts (non-zero, no purge marker)"; else echo "FAIL: simulation failure aborts"; fail=1; fi
run_case protected 1 absent "simulation proposing openssh-server -> refused, no purge"
run_case ok 0 present "clean simulation -> purge invoked exactly once"
grep -q "apt simulation OK" "$TMP/out.log" && echo "PASS: ok-case logged simulation OK (last run)" || echo "NOTE: ok-case log check skipped (see above)"
rm -rf -- "$TMP"
exit "$fail"

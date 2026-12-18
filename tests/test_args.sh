#!/usr/bin/env bash
# Argument handling: --help exits 0, unknown args exit 2, usage mentions --execute.
set -u
HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
TOOL="$HERE/../vpn-cleaner.sh"
fail=0
"$TOOL" --help >/tmp/vc-help.txt 2>&1; rc=$?
[[ $rc -eq 0 ]] && grep -q -- '--execute' /tmp/vc-help.txt && echo "PASS --help" || { echo "FAIL --help rc=$rc"; fail=1; }
"$TOOL" --definitely-bogus >/tmp/vc-bogus.txt 2>&1; rc=$?
[[ $rc -eq 2 ]] && echo "PASS unknown arg exits 2" || { echo "FAIL unknown arg rc=$rc (want 2)"; fail=1; }
"$TOOL" --execute --bogus >/tmp/vc-bogus2.txt 2>&1; rc=$?
[[ $rc -eq 2 ]] && echo "PASS --execute with bogus arg exits 2 before confirmation" || { echo "FAIL --execute+bogus rc=$rc"; fail=1; }
grep -q 'DELETE VPN SOFTWARE' "$TOOL" && echo "PASS execute phrase present in tool" || { echo "FAIL phrase missing"; fail=1; }
# The tool must not contain firewall flush commands anywhere (checked literally, built indirectly to avoid self-match in this test file only).
python3 - "$TOOL" <<'PY' || fail=1
import sys
src=open(sys.argv[1]).read()
bad=["iptables "+"-F","ip6tables "+"-F","nft flush "+"ruleset","ufw "+"reset","flush "+"ruleset"]
hits=[b for b in bad if b in src]
print("FAIL forbidden flush pattern present:", hits) if hits else print("PASS no flush commands in tool")
sys.exit(1 if hits else 0)
PY
exit "$fail"

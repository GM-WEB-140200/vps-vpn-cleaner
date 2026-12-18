#!/usr/bin/env bash
# Independent protected-path assertions (sources the tool; sourcing must not run main).
set -u
HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
TOOL="$HERE/../vpn-cleaner.sh"
# shellcheck disable=SC1090
source "$TOOL"
fail=0
must_protect() { if is_protected_path "$1"; then echo "PASS protected: $1"; else echo "FAIL not protected: $1"; fail=1; fi; }
must_allow() { if is_protected_path "$1"; then echo "FAIL wrongly protected: $1"; fail=1; else echo "PASS candidate allowed: $1"; fi; }
must_protect "/"
must_protect "/etc"
must_protect "/etc/ssh/sshd_config.d/00-hardening.conf"
must_protect "/root/.ssh/authorized_keys"
must_protect "/etc/fail2ban/jail.local"
must_protect "/var/lib/fail2ban/fail2ban.sqlite3"
must_protect "/etc/passwd"
must_protect "/etc/sudoers.d/README"
must_protect ""
must_protect "etc/ssh"
must_protect "/opt/../etc/ssh"
must_protect "/opt/example-panel/*"
must_protect "/var/lib/docker/../fail2ban/fail2ban.sqlite3"
must_allow "/opt/example-panel"
must_allow "/etc/systemd/system/example-maintenance.service"
must_allow "/usr/local/sbin/example-storage-maintenance"
must_allow "/etc/apt/sources.list.d/docker.list"
must_allow "/var/lib/docker"
# assert_safe_removal_path requires plan membership and rejects protected paths
PLAN_DIRS=("/opt/example-panel"); PLAN_FILES=()
assert_safe_removal_path "/opt/example-panel" >/dev/null 2>&1 || { echo "FAIL assert planned candidate"; fail=1; }
echo "PASS assert planned candidate" 
( assert_safe_removal_path "/etc/ssh" ) >/dev/null 2>&1 && { echo "FAIL assert accepted protected"; fail=1; } || echo "PASS assert rejects protected"
( assert_safe_removal_path "/opt/unplanned-app" ) >/dev/null 2>&1 && { echo "FAIL assert accepted unplanned"; fail=1; } || echo "PASS assert rejects unplanned"
( assert_safe_removal_path "" ) >/dev/null 2>&1 && { echo "FAIL assert accepted empty"; fail=1; } || echo "PASS assert rejects empty"
exit "$fail"

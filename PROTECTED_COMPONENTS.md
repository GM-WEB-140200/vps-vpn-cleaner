# PROTECTED COMPONENTS — hard preservation list (mirrored in vpn-cleaner.sh)

The cleaner must never delete, modify, disable or regenerate any of these,
on any host. Detection of the current state is always dynamic (names of
drop-in files, Fail2Ban DB location and nftables tables, SSH port, primary
interface/IP are all discovered at runtime — nothing below depends on a
specific server's values).

## SSH
- `openssh-server` package; every SSH unit/socket that exists (`ssh.service`,
  `ssh.socket`, `sshd.service`, …)
- `/etc/ssh/` as a whole: `sshd_config`, **all** files in `sshd_config.d/`
  (any names), host keys (`ssh_host_*_key{,.pub}` — never regenerated)
- Every user's `.ssh/` directory and `authorized_keys` (root, current user,
  sudo user are collected dynamically); discovery is by path pattern
  (`*/.ssh/*` is protected generically)
- The currently effective SSH configuration and authentication methods:
  captured as a full `sshd -T` snapshot before execution and asserted
  byte-identical afterwards. No particular hardening values are required —
  whatever the host runs today is preserved. The SSH port is detected
  (`sshd -T`), never assumed and never changed.
- If public-key auth is enabled, at least one discovered `authorized_keys`
  must exist and remain fingerprint-identical.

## Fail2Ban (preserve if installed; record honestly if not)
- `fail2ban` package + `fail2ban.service`; `/etc/fail2ban/` (all configs:
  `fail2ban.conf`, `fail2ban.d/`, `jail.conf`, `jail.d/`, `jail.local`, filters, actions)
- The SQLite DB at its **configured** `dbfile` path (parsed dynamically from
  the Fail2Ban config; default `/var/lib/fail2ban/fail2ban.sqlite3`) — never
  `:memory:`, never reset; a consistent backup is taken via the SQLite
  backup API before execution
- All existing jail parameters and filters as found (e.g. an
  `sshd[mode=aggressive,publickey=any]` filter stays exactly as-is)
- Every pre-existing ban: snapshot before, asserted still banned after
- Its firewall footprint, discovered dynamically: every nftables table whose
  name contains `f2b` (the stock backend uses `inet f2b-table`, but the tool
  does not rely on that name) must still exist afterwards
- If Fail2Ban is not installed, detection reports `not installed` and
  preservation checks are skipped — absence is never reported as preserved.

## System & network
- Users/groups, `/etc/passwd|group|shadow|gshadow`, `/etc/sudoers` and all of
  `/etc/sudoers.d/`
- Kernels/modules/boot (`/boot/`, `/lib/modules/`), systemd, APT/dpkg state
  (only a positively verified third-party repo file for a removed component
  may be deleted), cron, rsyslog/journald
- `systemd-networkd`, `systemd-resolved`, Netplan (`/etc/netplan/`),
  `systemd/network` config, DNS (`/etc/resolv.conf`)
- The dynamically determined primary interface, its addresses, and the
  default route — execution refuses to start without them and re-checks them
  afterwards
- UFW: whatever its state is at detection is captured and must be unchanged
  afterwards; the tool never enables, disables or resets it.

## Protected APT packages (purge-simulation guard)
openssh-*, fail2ban, systemd*, ubuntu-minimal/server/standard, libc6, dpkg,
apt, bash, coreutils, init, linux-image-*/modules/headers, grub-*,
systemd-resolved, iproute2, cron, rsyslog, dbus, polkitd. If an
`apt-get -s purge` simulation would remove any of these, the purge is refused.

## The tool itself & its backups
- The directory containing the running script and its `reports/` (next to
  the script) — the cleaner never deletes itself or its reports.
- Pre-execute backups live only in the persistent root-only directory
  `/var/backups/vps-vpn-cleaner/pre-execute-<timestamp>/` (700), are verified
  (tar listing + SQLite copy) before execution proceeds, and are never a
  deletion target. A run that starts from `/tmp` therefore never leaves its
  only protected-config copy in `/tmp`.

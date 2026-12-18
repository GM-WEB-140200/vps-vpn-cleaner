# Changelog

## V1.0.1 — safety fixes (local candidate, pending publication approval)
- **APT guard fail-closed:** a non-zero `apt-get -s purge` exit code now aborts
  before any real purge (previously swallowed by `|| true`); the simulation
  must also produce a removal plan covering every requested package, with
  both `Remv` and `Purg` lines parsed against the protected-package list.
- **Docker daemon unavailable = hard stop:** with CLI present but daemon down,
  Docker storage is never planned for deletion and execution aborts asking
  to restore the daemon. Residual storage paths are only planned when the
  engine is already gone (partial-cleanup re-runs).
- **Explicit Docker confirmation:** every container/image/volume/network is
  classified linked (proven VPN/panel evidence) vs unknown. Linked-only
  removal keeps unknown objects and the engine; full removal including
  unknown objects needs its own exact TTY phrase. Any mismatch aborts
  before deletions.
- **Confirmation/hostname integrity:** the confirmation hostname always comes
  from the `hostname` command; `--execute` refuses any `VPN_CLEANER_*`
  override except `VPN_CLEANER_EXPECTED_SHA256`, and requires a real TTY.
- **Backups:** pre-execute protected-config backups now go to the persistent
  root-only `/var/backups/vps-vpn-cleaner/pre-execute-<ts>/` (never only
  `/tmp` next to a downloaded script) and are verified (tar listing + SQLite
  copy) before deletion may proceed.
- **Network snapshot compare:** hostname, primary interface/addresses,
  default IPv4 route, IPv6 routes, networkd/resolved states and DNS servers
  are captured before and asserted unchanged afterwards.
- **Systemd precision:** vendor units (`/usr/lib/systemd/system`) are
  disable-only (files go via package purge); only custom units under
  `/etc/systemd/system` are planned for file removal.
- Removed the last host-specific known-location (`/root/f2b-filter-test.log`)
  from the generic detector; the plain distro `containerd` package is no
  longer a purge candidate (only Docker's `containerd.io`).
- README URLs now use the real `GM-WEB-140200/vps-vpn-cleaner` coordinates
  pinned to the release tag; added stubbed-command tests for APT failure,
  daemon-down Docker, linked/unknown classification, env-override refusal
  and systemd fixtures.

## V1.0.0 — portable GitHub release (2026-12-18)
- **Portability:** removed every hard-coded tie to the development VPS
  (canonical hostname/IP expectations replaced by dynamic detection of
  hostname, primary interface/IP, default route and SSH port; confirmation
  phrase is now built from the current host's hostname; no specific
  container names, counts, fingerprints or install paths are assumed).
- **SSH preservation is now snapshot-based and generic:** any existing
  sshd configuration (any drop-in names, any auth methods, any port) is
  captured with `sshd -T` before execution and asserted identical afterwards;
  authorized_keys are discovered for root/current/sudo users and fingerprint-
  compared. No particular hardening profile is required or imposed.
- **Fail2Ban preservation is dynamic:** presence is detected; the DB path is
  parsed from Fail2Ban's own config, its nftables tables are discovered by
  name pattern (not assumed to be `inet f2b-table`), and pre-existing bans
  are snapshot-compared. Absence is reported honestly.
- **OS gating:** Ubuntu 24.04 LTS (`ID=ubuntu`, `VERSION_ID=24.04*` from
  `/etc/os-release`) is the only supported target in V1.0; `--execute`
  refuses other systems before touching anything. Structure allows adding
  Debian/other Ubuntu LTS later.
- **Fail-safe execution:** Docker stop/remove failures, unit-disable failures
  and purge failures now abort (`die`) instead of warn-and-continue, before
  package/directory deletion proceeds. `--execute` requires a real TTY
  (refuses piped/non-interactive runs), re-parses itself with `bash -n`
  (truncated-download guard) and can verify `VPN_CLEANER_EXPECTED_SHA256`.
- **Idempotent partial re-runs:** residual Docker storage paths are detected
  and planned even when the Docker CLI/daemon is already gone.
- Fixed during development testing: APT simulation guard now parses both
  `Remv` and `Purg` lines (purge simulations print `Purg`); plain distro
  `containerd` is never a purge candidate (only Docker's `containerd.io`);
  `/etc/sudoers.d/` contents are protected.
- Added fixture-based scenario tests (`tests/test_scenarios.sh`): Docker-only
  (residual paths), Xray-without-Docker, Hysteria2, WireGuard, OpenVPN,
  sing-box, multiple panels, web-server-without-VPN, Fail2Ban present/absent
  parsing, non-standard SSH port, non-standard hostname/phrase, empty system.
- Publishing: `.gitignore` for reports/backups/secrets, `PUBLISHING.md`,
  `vpn-cleaner.sh.sha256` release checksum, `--version` flag, README
  one-command install via GitHub Raw (download to file + checksum verify,
  never `curl | bash`).
- The live-host detection test (`tests/test_detection.sh`) is now gated: it
  skips automatically when its fixture panel is absent, so the suite stays
  green on generic hosts.
- Known limitations: host web-server linkage is evidence-based and otherwise
  manual-review; VPN-named nft tables are reported but not auto-deleted in
  V1.0 (verify-only firewall stage); no live `--execute` test has been run
  yet (by design — dry-run + static review only). ShellCheck was unavailable
  on the development host.

# vps-vpn-cleaner

Universal, self-contained Bash cleaner that removes VPN installations and
management panels from **Ubuntu 24.04 LTS** servers and returns the host close
to a clean Ubuntu — without reinstalling the OS, and without touching SSH,
Fail2Ban (if installed), networking or system services.

Status: **V1.0.1** — safety fixes over V1.0.0, dry-run tested on Ubuntu 24.04
(local candidate pending publication approval; see CHANGELOG.md). The real
`--execute` path is intentionally conservative (see Safety). Only Ubuntu
24.04 LTS is claimed as supported.

## Quick start (one command)

Download the script **to a file** at the pinned release tag, verify its
checksum, and only then run it — never `curl | bash`:

```bash
curl -fsSLo /tmp/vpn-cleaner.sh https://raw.githubusercontent.com/GM-WEB-140200/vps-vpn-cleaner/v1.0.1/vpn-cleaner.sh
curl -fsSLo /tmp/vpn-cleaner.sh.sha256 https://raw.githubusercontent.com/GM-WEB-140200/vps-vpn-cleaner/v1.0.1/vpn-cleaner.sh.sha256
cd /tmp && sha256sum -c vpn-cleaner.sh.sha256
sudo bash /tmp/vpn-cleaner.sh --execute
```

Or run without arguments first — **the default mode is a dry-run that deletes
nothing** and writes a full plan to `reports/` next to the script:

```bash
bash vpn-cleaner.sh            # dry-run (default)
bash vpn-cleaner.sh --report   # same
bash vpn-cleaner.sh --self-test
```

For a persistent record, download into a directory you keep (reports are
written next to the script; pre-execute backups always go to the persistent
root-only `/var/backups/vps-vpn-cleaner/`, never only to `/tmp`):

```bash
mkdir -p ~/vps-vpn-cleaner && cd ~/vps-vpn-cleaner
curl -fsSLo vpn-cleaner.sh https://raw.githubusercontent.com/GM-WEB-140200/vps-vpn-cleaner/v1.0.1/vpn-cleaner.sh
curl -fsSLo vpn-cleaner.sh.sha256 https://raw.githubusercontent.com/GM-WEB-140200/vps-vpn-cleaner/v1.0.1/vpn-cleaner.sh.sha256
sha256sum -c vpn-cleaner.sh.sha256
sudo bash vpn-cleaner.sh --execute
```

## How `--execute` works

1. **Prechecks (fail-closed):** root; test-override env must be unset;
   script re-parses itself (`bash -n`, guards truncated downloads) and
   verifies `VPN_CLEANER_EXPECTED_SHA256` if provided; OS must be
   Ubuntu 24.04 (`/etc/os-release`); hostname/IP/interface are detected
   dynamically (nothing is hard-coded to any particular server); `sshd -t`
   plus a full `sshd -T` snapshot; authorized_keys discovered for
   root/current/sudo users; Fail2Ban — if installed — must be active with
   its discovered DB file and nftables tables present (if absent, that is
   recorded honestly and nothing is claimed to be preserved).
2. **Detection + plan report** (same engine as dry-run).
3. **Backup (verified, fail-closed)** of protected configs (SSH config/
   drop-ins, authorized_keys, Fail2Ban config + consistent SQLite backup,
   `sshd -T` and network snapshots) into
   `/var/backups/vps-vpn-cleaner/pre-execute-<timestamp>/` (root-only, 700).
   The tarball and SQLite copy are verified before anything else proceeds;
   without a verified backup the run aborts.
4. **Interactive confirmation on a TTY** — the tool refuses to run without
   one (`ssh -tt` required). The hostname in the phrase comes from the
   `hostname` command, never from environment variables. You must type
   exactly, for the current host: `DELETE VPN SOFTWARE FROM <current-hostname>`
   Then, if Docker objects exist, a **second, separate Docker confirmation**:
   every container/image/volume/network is classified as *linked* (proven
   VPN/panel evidence) or *unknown*. Type
   `DELETE LINKED DOCKER FROM <current-hostname>` to remove only linked
   objects and keep the engine, or `DELETE ALL DOCKER FROM <current-hostname>`
   for full Docker removal including unknown objects. Anything else aborts
   before any deletion. If the Docker daemon is unavailable, execution
   aborts immediately — Docker storage is never touched in that state;
   restore the daemon (`systemctl start docker`) and re-run.
5. **Staged removal:** linked units → Docker containers/images/volumes/
   networks → Docker packages (simulation-guarded APT purge) and repo →
   planned panel/engine dirs & files → remaining planned packages →
   VPN interfaces. **Fail-safe:** if stopping/removing Docker objects fails,
   execution aborts *before* package/dir deletion. No `apt autoremove`, no
   firewall flush commands anywhere in the script.
6. **Post-checks by snapshot comparison:** effective `sshd -T` identical,
   authorized_keys fingerprints identical, network snapshot identical
   (hostname, primary interface and its addresses, default IPv4 route, IPv6
   routes if any, networkd/resolved states, DNS servers), Fail2Ban (if
   present) active with DB, its discovered nft tables and every pre-existing
   ban intact, UFW state unchanged. Mismatches abort with a clear error.
   **No reboot is ever performed.**

Re-running after a partial cleanup is safe: detection is dynamic and missing
components are no-ops (including residual Docker storage paths).

## What it detects

Engines: Xray, V2Ray, sing-box, Hysteria/Hysteria2, WireGuard, AmneziaWG,
OpenVPN, Shadowsocks, Trojan, Outline. Panels: 3x-ui/X-UI, Marzban, Hiddify,
Remnawave, Banjo Panel (incl. its `bandju-*` naming). Signals: binaries,
dpkg packages, systemd units/timers (name tokens and `ExecStart` paths),
process names (`comm` only — arguments never inspected), filesystem install
locations, Docker containers/images/volumes/networks, linked web servers,
linked certificates, cron files, VPN interfaces, firewall ownership.

Unknown or unproven components are reported as **KEEP – manual review** and
never auto-deleted. Host nginx/Apache/HAProxy/Caddy are removed only with
proven linkage to a detected installation; containerised web servers go with
Docker. See SUPPORTED_COMPONENTS.md for the full matrix.

## Safety guarantees

- Protected (code-enforced, see PROTECTED_COMPONENTS.md): the entire SSH
  stack and config (any file names), all `.ssh` directories and keys, SSH
  port/auth settings (snapshot-compared, never edited), Fail2Ban if present
  (package, service, config, discovered DB file, discovered nftables tables,
  existing bans), users/groups/sudoers, kernels/boot, systemd-networkd/
  resolved, Netplan, primary interface/IP, default route, DNS. UFW state is
  captured and never toggled.
- Every deletion target must be an exact, detected, non-protected path;
  wildcards, `..`, relative and empty paths are refused. No `rm -rf` globs.
- APT purges run a simulation first and refuse if any protected or kernel
  package would be removed. No blanket autoremove.
- Firewall: no flush commands exist in the script. Docker rules are removed
  by Docker itself; unknown nft tables are kept for manual review.
- Reports/logs never contain passwords, tokens, private keys, env values or
  process arguments.

## Versioning & checksum

Releases are tagged (`v1.0.0`, …). `vpn-cleaner.sh.sha256` in the repo root
holds the SHA256 of the corresponding `vpn-cleaner.sh`; verify downloads with
`sha256sum -c vpn-cleaner.sh.sha256` (see Quick start). Optionally pass
`VPN_CLEANER_EXPECTED_SHA256=<hash>` — the script then verifies itself before
any precheck mutation stage.

## Tests

```bash
tests/run-all-tests.sh   # read-only: syntax, self-test, args, protected paths,
                         # fixture scenarios, fake-root empty system, idempotency
```
ShellCheck is run if installed; nothing is installed for testing. Fixture
scenarios (fake filesystem roots, stubbed detection) cover: Docker-only,
Xray without Docker, Hysteria2, WireGuard, OpenVPN, sing-box, multiple panels,
web-server-without-VPN, clean Ubuntu, Fail2Ban present/absent, non-standard
SSH port, non-standard hostname, missing directories, and re-runs. See
`tests/test_scenarios.sh`. One live-host detection test
(`tests/test_detection.sh`) is gated and skips automatically when its fixture
panel is absent.

## Layout

```
vpn-cleaner.sh            the whole tool (single file, no local dependencies)
vpn-cleaner.sh.sha256     checksum of vpn-cleaner.sh for this release
README.md  PUBLISHING.md  CHANGELOG.md
PROTECTED_COMPONENTS.md   preservation list (mirrored in code)
SUPPORTED_COMPONENTS.md   detection coverage matrix
tests/                    read-only tests + fixtures
reports/                  generated at runtime (git-ignored);
                          pre-execute backups: /var/backups/vps-vpn-cleaner/
```

Env overrides exist for tests/dry-runs only. During `--execute` **every**
`VPN_CLEANER_*` variable is refused except `VPN_CLEANER_EXPECTED_SHA256`
(the script's own integrity check): `VPN_CLEANER_ROOT_PREFIX`,
`VPN_CLEANER_DISABLE_DOCKER_DETECT`, `VPN_CLEANER_DISABLE_FAIL2BAN_DETECT`,
`VPN_CLEANER_EXPECTED_HOSTNAME`, `VPN_CLEANER_EXPECTED_IP`,
`VPN_CLEANER_REPORTS_DIR`, `VPN_CLEANER_PROJECT_DIR` and any others.

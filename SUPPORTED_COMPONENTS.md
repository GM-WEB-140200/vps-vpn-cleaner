# SUPPORTED COMPONENTS — detection coverage (V1)

Detection is evidence-based and conservative: a component is planned for
removal only from positive signals below. Anything else is reported as
**KEEP – manual review**. Absence of a signal simply means "not detected",
never an error (idempotent on clean systems).

## VPN engines
| Component | Binary/unit/package tokens | Typical paths (only if present) | Notes |
|---|---|---|---|
| Xray | `xray` | `/usr/local/etc/xray`, `/etc/xray`, container images `*xray*` | REALITY/VMess/VLESS etc. all via the core binary |
| V2Ray | `v2ray` | `/etc/v2ray`, `/usr/local/etc/v2ray` | |
| sing-box | `sing-box` | `/etc/sing-box` | |
| Hysteria / Hysteria2 | `hysteria`, `hysteria2` | `/etc/hysteria`, panel `config.yaml` binds | UDP/QUIC |
| WireGuard | `wireguard`, `wg`, `wg-quick` | `/etc/wireguard`, `wg*` interfaces | host interfaces by exact name only |
| AmneziaWG | `amneziawg`, `amnezia`, `awg` | `/etc/amneziawg`, `awg` containers | |
| OpenVPN | `openvpn` | `/etc/openvpn`, `tun*`/`tap*` if named for it | |
| Shadowsocks | `shadowsocks`, `ss-server`, `ss-local` | `/etc/shadowsocks*` | |
| Trojan | `trojan` | `/etc/trojan` | |
| Outline | `outline` | `/opt/outline` | |
| Other | token scan of units/packages/processes/containers | — | unknown hits go to manual review in execute planning |

## Panels
3x-ui / X-UI (`3x-ui`, `x-ui`), Marzban (`marzban`), Hiddify (`hiddify`),
Remnawave (`remnawave`), **Banjo Panel** (`banjo`, and its observed prefix
`bandju` — containers and install dirs whose names start with `bandju-`, maintenance
maintenance units named after the same vendor prefix). Panels are also recognised indirectly:
custom systemd units whose `ExecStart` references a detected panel path, and
containers managed through the Docker socket (no compose files may exist).

## Docker (explicit, classified removal)
Detection: CLI + reachable daemon; containers, images, volumes and custom
networks are enumerated live and **classified per object**: *linked* (proven
VPN/panel evidence from name/image tokens, mounts under planned panel paths,
or a shared network with a linked container) vs *unknown* (no proven link).
A present-but-unreachable daemon is a hard stop: Docker storage is never
planned for deletion in that state (restore the daemon and re-run); residual
storage paths are only planned when the engine is already gone.
Execute requires a second TTY confirmation on top of the main phrase:
`DELETE LINKED DOCKER FROM <hostname>` removes only linked objects and keeps
the engine; `DELETE ALL DOCKER FROM <hostname>` additionally removes unknown
objects, then disables `docker.*`/`containerd` units, purges only
actually-installed packages from the exact known list (`docker-ce`,
`docker-ce-cli`, `containerd.io`, `docker-buildx-plugin`,
`docker-compose-plugin`, `docker-model-plugin`, `docker-ce-rootless-extras`,
`docker.io`, …), removes the apt source only if it verifiably contains
`download.docker.com` (plus its keyring), and removes data paths
`/var/lib/docker`, `/var/lib/containerd`, `/opt/containerd`, `/etc/docker`,
`/etc/containerd`, `/root/.docker`. Any stop/remove failure aborts before
package/dir deletion. No blanket `apt autoremove` is executed.
Container env/cmd/startup contents are never read or printed.

## Related components (only with proven linkage)
- Host nginx/Apache/HAProxy/Caddy/Lighttpd: removed **only** if their unit
  references a detected panel/VPN path; otherwise KEEP + manual review.
  Containerised web servers: classified like any container (linked only with
  evidence such as panel-path mounts or a panel-prefixed name).
- Certbot / Let's Encrypt: certs inside planned removal dirs, or
  `/etc/letsencrypt/live/<domain>` whose domain also exists under a planned
  panel dir; everything else KEEP + review. Private-key contents are never
  read (paths/metadata only; deletion is by exact planned path in execute).
- systemd units/timers and cron files referencing detected tokens/paths:
  planned (exact files). Stock timers/cron are untouched.
- Installer/updater/maintenance scripts under candidate dirs or referenced
  by planned units (any `…-maintenance` helper installed under `/usr/local/sbin` by a panel installer).
- VPN interfaces (`wg*`, `awg*`, `tun*`, …) by exact name; Docker bridges are
  removed by Docker itself, never by blind `ip link delete` patterns.
- Firewall: Docker-managed tables/chains are reported as removed **by Docker
  removal**; a table whose name positively contains an engine/panel token is
  a specific-table deletion candidate; unknown tables are kept. The tool
  contains no flush commands. `inet f2b-table` is protected.

## Explicitly out of scope for auto-removal
Standalone web servers, unrelated apps, system users/groups, kernels,
anything in PROTECTED_COMPONENTS.md, anything not detected above.

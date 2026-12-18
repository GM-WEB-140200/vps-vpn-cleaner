#!/usr/bin/env bash
# Docker safety fixtures with a stubbed docker CLI. Real Docker is never touched.
set -u
HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
TOOL="$HERE/../vpn-cleaner.sh"
# shellcheck disable=SC1090
source "$TOOL"
set +e
fail=0
TMP="$(mktemp -d)"
mkdir -p "$TMP/bin" "$TMP/fake/var/lib/docker" "$TMP/fake/var/lib/containerd"

echo "--- daemon unavailable: storage must NOT be planned ---"
cat > "$TMP/bin/docker" <<'EOS'
#!/bin/bash
# Daemon-down stub: every subcommand fails.
exit 1
EOS
chmod +x "$TMP/bin/docker"
# Runner via a heredoc-written file: avoids nested bash -c quoting entirely.
cat > "$TMP/runner.sh" <<'RUNNER'
#!/bin/bash
source "$1"
set +e
ROOT_PREFIX="$2"
PLAN_DIRS=(); PLAN_FILES=(); TABLE_ROWS=(); DOCKER_CONTAINERS=(); DOCKER_DAEMON_UNAVAILABLE=0
detect_docker >/dev/null 2>&1
echo "UNAVAILABLE=$DOCKER_DAEMON_UNAVAILABLE"
printf "%s\n" "${PLAN_DIRS[@]:-}"
printf "%s\n" "${TABLE_ROWS[@]}"
RUNNER
OUT="$(PATH="$TMP/bin:$PATH" bash "$TMP/runner.sh" "$TOOL" "$TMP/fake" 2>/dev/null)"
if printf '%s' "$OUT" | grep -q 'UNAVAILABLE=1' && ! printf '%s' "$OUT" | grep -q "$TMP/fake/var/lib/docker"; then
  echo "PASS: daemon unavailable -> storage NOT planned"
else
  echo "FAIL: daemon unavailable -> storage NOT planned"; printf '%s\n' "$OUT"; fail=1
fi

echo "--- classification: linked vs unknown objects (stubbed docker) ---"
cat > "$TMP/fixture.json" <<'JSON'
[
  {"Id":"id1","Name":"/xray-reality","Config":{"Image":"ghcr.io/xtls/xray-core:latest"},"Image":"sha256:imgxray","NetworkSettings":{"Networks":{"privnet":{}}},"Mounts":[{"Type":"volume","Name":"vol-xray","Source":"/var/lib/docker/volumes/vol-xray/_data","Destination":"/etc/xray"}]},
  {"Id":"id2","Name":"/my-webapp","Config":{"Image":"nginx:latest"},"Image":"sha256:imgnginx","NetworkSettings":{"Networks":{"webnet":{}}},"Mounts":[{"Type":"bind","Source":"/srv/mywebapp","Destination":"/usr/share/nginx/html"}]},
  {"Id":"id3","Name":"/sidecar","Config":{"Image":"alpine:latest"},"Image":"sha256:imgalpine","NetworkSettings":{"Networks":{"privnet":{}}},"Mounts":[]}
]
JSON
cat > "$TMP/bin/docker" <<'EOS'
#!/bin/bash
case "$1" in
  info) exit 0 ;;
  version) echo "29.0.0" ;;
  ps)
    case "$*" in
      *"-aq"*) printf "id1\nid2\nid3\n" ;;
      *"Names|Image"*) printf "xray-reality|ghcr.io/xtls/xray-core:latest\nmy-webapp|nginx:latest\nsidecar|alpine:latest\n" ;;
      *Names*) printf "xray-reality\nmy-webapp\nsidecar\n" ;;
    esac ;;
  inspect) cat "$DOCKER_FIXTURE_JSON" ;;
  images)
    case "$*" in
      *Repository*) printf "sha256:imgxray|ghcr.io/xtls/xray-core:latest\nsha256:imgnginx|nginx:latest\nsha256:imgcertbot|certbot/certbot:v1\n" ;;
      *) printf "sha256:imgxray\nsha256:imgnginx\nsha256:imgcertbot\n" ;;
    esac ;;
  volume) printf "vol-xray\nvol-orphan\n" ;;
  network)
    case "$2" in
      ls) printf "privnet\nwebnet\nbridge\n" ;;
      inspect)
        case "$3" in
          privnet) echo '[{"Containers":{"id1":{"Name":"/xray-reality"}}}]' ;;
          webnet) echo '[{"Containers":{"id2":{"Name":"/my-webapp"}}}]' ;;
          *) echo '[{"Containers":{}}]' ;;
        esac ;;
    esac ;;
esac
exit 0
EOS
chmod +x "$TMP/bin/docker"
# Runner via a heredoc-written file: avoids nested bash -c quoting entirely.
cat > "$TMP/runner.sh" <<'RUNNER'
#!/bin/bash
source "$1"
set +e
ROOT_PREFIX="$2"
PLAN_DIRS=(); PLAN_FILES=(); TABLE_ROWS=()
DOCKER_CONTAINERS=(); DOCKER_IMAGES=(); DOCKER_VOLUMES=(); DOCKER_NETWORKS=(); DOCKER_PACKAGES=()
IFS=$' \t\n'
DOCKER_LINKED_CONTAINERS=(); DOCKER_UNKNOWN_CONTAINERS=(); DOCKER_LINKED_IMAGES=(); DOCKER_UNKNOWN_IMAGES=()
DOCKER_LINKED_VOLUMES=(); DOCKER_UNKNOWN_VOLUMES=(); DOCKER_LINKED_NETWORKS=(); DOCKER_UNKNOWN_NETWORKS=()
detect_docker >/dev/null 2>&1 || true
echo "LINKED_C:${DOCKER_LINKED_CONTAINERS[*]:-}"
echo "UNKNOWN_C:${DOCKER_UNKNOWN_CONTAINERS[*]:-}"
echo "LINKED_V:${DOCKER_LINKED_VOLUMES[*]:-}"
echo "UNKNOWN_V:${DOCKER_UNKNOWN_VOLUMES[*]:-}"
echo "LINKED_N:${DOCKER_LINKED_NETWORKS[*]:-}"
echo "UNKNOWN_N:${DOCKER_UNKNOWN_NETWORKS[*]:-}"
RUNNER
OUT="$(DOCKER_FIXTURE_JSON="$TMP/fixture.json" PATH="$TMP/bin:$PATH" bash "$TMP/runner.sh" "$TOOL" "$TMP/fake" 2>/dev/null)"
check() { if printf '%s' "$OUT" | grep -q -- "$2"; then echo "PASS: $1"; else echo "FAIL: $1 (missing $2)"; printf '%s\n' "$OUT"; fail=1; fi; }
check "xray container linked" "LINKED_C:xray-reality"
check "sidecar linked via shared network" "LINKED_C:xray-reality sidecar"
check "my-webapp unknown" "UNKNOWN_C:my-webapp"
check "vol-xray linked" "LINKED_V:vol-xray"
check "vol-orphan unknown" "UNKNOWN_V:vol-orphan"
check "privnet linked" "LINKED_N:privnet"
check "webnet unknown" "UNKNOWN_N:webnet"
rm -rf -- "$TMP"
exit "$fail"

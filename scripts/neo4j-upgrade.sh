#!/usr/bin/env bash
# Safely upgrade EchoState's Neo4j container from Neo4j 5.x to a pinned Neo4j 2026.x release.
#
# Follows the official Neo4j Upgrade and Migration Guide:
#   - LTS releases are upgrade checkpoints: 5.x (< 5.26) -> 5.26 LTS -> 2026.x.
#   - Standalone upgrades require downtime.
#   - Neo4j does not support downgrades; rollback restores the pre-upgrade backup.
#
# Credentials are read from NEO4J_USER / NEO4J_PASSWORD (environment or .env) and are
# never printed or written to logs.
#
# Usage:
#   ./scripts/neo4j-upgrade.sh --dry-run
#   ./scripts/neo4j-upgrade.sh
#   ./scripts/neo4j-upgrade.sh --to-block
#   ./scripts/neo4j-upgrade.sh --rollback backups/neo4j/<timestamp>-<version>
#   ./scripts/neo4j-upgrade.sh --rollback-dump backups/neo4j/<timestamp>-<version>

set -euo pipefail
{ set +x; } 2>/dev/null || true
umask 077

DEFAULT_TARGET_IMAGE="neo4j:2026.11.0"
DEFAULT_LTS_IMAGE="neo4j:5.26.35"
DEFAULT_COMPOSE_SERVICE="neo4j"

TARGET_IMAGE="$DEFAULT_TARGET_IMAGE"
LTS_IMAGE="$DEFAULT_LTS_IMAGE"
CONTAINER_NAME=""
VOLUME_NAME=""
COMPOSE_FILE=""
COMPOSE_PROJECT="${COMPOSE_PROJECT_NAME:-}"
COMPOSE_SERVICE="$DEFAULT_COMPOSE_SERVICE"
ENV_FILE=""
BACKUP_DIR=""
TO_BLOCK=false
SKIP_VOLUME_BACKUP=false
NO_COMPOSE_EDIT=false
DRY_RUN=false
ROLLBACK_PATH=""
ROLLBACK_MODE=""
FROM_IMAGE=""

usage() {
  cat <<'EOF'
Usage: scripts/neo4j-upgrade.sh [OPTIONS]

Upgrade EchoState's standalone Neo4j container to a pinned Neo4j 2026.x release
(default: neo4j:2026.11.0), passing through 5.26 LTS first when the current
version is older than 5.26.

Before changing any data the script:
  1. Detects the current container image/version (no-op if already upgraded).
  2. Pulls the target images and checks disk space and removed config settings.
  3. Stops Neo4j and takes an offline `neo4j-admin database dump` plus a full
     `/data` volume tarball into a timestamped directory, refusing to continue
     unless both backups exist and are non-empty.
  4. Runs the required migration (5.26 LTS hop if needed; optional block format),
     starts the new image, and verifies health, Bolt auth, and graph counts.
  5. Prints exact rollback instructions.

Options:
  --target-image IMAGE     Target Neo4j image (default: neo4j:2026.11.0)
  --lts-image IMAGE        Intermediate 5.26 LTS image (default: neo4j:5.26.35)
  --container NAME         Container name (default: <project>-neo4j-1 or echostate-neo4j)
  --volume NAME            Data volume mounted at /data (default: auto-detected)
  --compose-file PATH      Compose file defining the neo4j service (default: docker-compose.yml)
  --project NAME           Compose project name (default: COMPOSE_PROJECT_NAME or directory name)
  --service NAME           Compose service name (default: neo4j)
  --env-file PATH          Env file with NEO4J_USER / NEO4J_PASSWORD (default: .env if present)
  --backup-dir DIR         Backup root directory (default: ./backups/neo4j)
  --to-block               Also migrate the neo4j database to `block` store format (2026.11+)
  --skip-volume-backup     Skip the full /data tarball (not recommended)
  --no-compose-edit        Do not edit or use Compose; recreate the container directly
  --from-image IMAGE       Old image tag to use with --rollback-dump on a bare .dump file
  --rollback PATH          Roll back using a backup directory (prefers full volume tarball)
  --rollback-dump PATH     Roll back by loading the pre-upgrade .dump into the old image
  --dry-run                Show what would happen without stopping or modifying anything
  -h, --help               Show this help message

Environment:
  NEO4J_USER               Neo4j username (default: neo4j)
  NEO4J_PASSWORD           Neo4j password (read from env or .env; never echoed)
  COMPOSE_PROJECT_NAME     Compose project name override

Fallback:
  If a backup is unavailable or you prefer to start fresh, the graph can be
  rebuilt from PostgreSQL snapshots via the admin import option `rebuild_graph`
  (Admin -> Data -> Import -> "Rebuild Neo4j graph after import").
EOF
}

log()  { printf '[neo4j-upgrade] %s\n' "$*"; }
warn() { printf '[neo4j-upgrade] WARNING: %s\n' "$*" >&2; }
die()  { printf '[neo4j-upgrade] ERROR: %s\n' "$*" >&2; exit 1; }

run() {
  if $DRY_RUN; then
    printf '[dry-run] '
    printf '%q ' "$@"
    printf '\n'
  else
    "$@"
  fi
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --target-image)       TARGET_IMAGE="${2:?missing value for --target-image}"; shift 2 ;;
    --lts-image)          LTS_IMAGE="${2:?missing value for --lts-image}"; shift 2 ;;
    --container)          CONTAINER_NAME="${2:?missing value for --container}"; shift 2 ;;
    --volume)             VOLUME_NAME="${2:?missing value for --volume}"; shift 2 ;;
    --compose-file)       COMPOSE_FILE="${2:?missing value for --compose-file}"; shift 2 ;;
    --project)            COMPOSE_PROJECT="${2:?missing value for --project}"; shift 2 ;;
    --service)            COMPOSE_SERVICE="${2:?missing value for --service}"; shift 2 ;;
    --env-file)           ENV_FILE="${2:?missing value for --env-file}"; shift 2 ;;
    --backup-dir)         BACKUP_DIR="${2:?missing value for --backup-dir}"; shift 2 ;;
    --to-block)           TO_BLOCK=true; shift ;;
    --skip-volume-backup) SKIP_VOLUME_BACKUP=true; shift ;;
    --no-compose-edit)    NO_COMPOSE_EDIT=true; shift ;;
    --from-image)         FROM_IMAGE="${2:?missing value for --from-image}"; shift 2 ;;
    --rollback)           ROLLBACK_PATH="${2:?missing value for --rollback}"; ROLLBACK_MODE="volume"; shift 2 ;;
    --rollback-dump)      ROLLBACK_PATH="${2:?missing value for --rollback-dump}"; ROLLBACK_MODE="dump"; shift 2 ;;
    --dry-run)            DRY_RUN=true; shift ;;
    -h|--help)            usage; exit 0 ;;
    *)                    die "Unknown argument: $1 (use --help)" ;;
  esac
done

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root"

if [[ -z "$COMPOSE_PROJECT" ]]; then
  COMPOSE_PROJECT="$(basename "$repo_root")"
fi
if [[ -z "$COMPOSE_FILE" && -f "$repo_root/docker-compose.yml" ]]; then
  COMPOSE_FILE="$repo_root/docker-compose.yml"
fi
if [[ -z "$BACKUP_DIR" ]]; then
  BACKUP_DIR="$repo_root/backups/neo4j"
fi

read_env_value() {
  local key="$1" file="$2" line val
  [[ -f "$file" ]] || return 0
  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line%$'\r'}"
    if [[ "$line" =~ ^[[:space:]]*(export[[:space:]]+)?${key}=(.*)$ ]]; then
      val="${BASH_REMATCH[2]}"
      if [[ "$val" == \"*\" && "$val" == *\" ]]; then
        val="${val:1:${#val}-2}"
      elif [[ "$val" == \'*\' && "$val" == *\' ]]; then
        val="${val:1:${#val}-2}"
      fi
      printf '%s' "$val"
      return 0
    fi
  done < "$file"
}

if [[ -z "${ENV_FILE}" && -f "$repo_root/.env" ]]; then
  ENV_FILE="$repo_root/.env"
fi

NEO4J_USER="${NEO4J_USER:-}"
NEO4J_PASSWORD="${NEO4J_PASSWORD:-}"
if [[ -n "$ENV_FILE" ]]; then
  if [[ -z "$NEO4J_USER" ]]; then NEO4J_USER="$(read_env_value NEO4J_USER "$ENV_FILE")"; fi
  if [[ -z "$NEO4J_PASSWORD" ]]; then NEO4J_PASSWORD="$(read_env_value NEO4J_PASSWORD "$ENV_FILE")"; fi
fi
NEO4J_USER="${NEO4J_USER:-neo4j}"

container_exists() {
  docker container inspect "$CONTAINER_NAME" >/dev/null 2>&1
}

container_running() {
  [[ "$(docker container inspect -f '{{.State.Running}}' "$CONTAINER_NAME" 2>/dev/null || true)" == "true" ]]
}

resolve_container_name() {
  if [[ -n "$CONTAINER_NAME" ]]; then
    return 0
  fi
  if ! $NO_COMPOSE_EDIT && [[ -n "$COMPOSE_FILE" ]]; then
    local cid
    cid="$(docker compose -p "$COMPOSE_PROJECT" -f "$COMPOSE_FILE" ps -aq "$COMPOSE_SERVICE" 2>/dev/null | head -n 1 || true)"
    if [[ -n "$cid" ]]; then
      CONTAINER_NAME="$(docker container inspect -f '{{.Name}}' "$cid")"
      CONTAINER_NAME="${CONTAINER_NAME#/}"
      return 0
    fi
  fi
  if docker container inspect echostate-neo4j >/dev/null 2>&1; then
    CONTAINER_NAME="echostate-neo4j"
  else
    CONTAINER_NAME="${COMPOSE_PROJECT}-neo4j-1"
  fi
}

resolve_volume_name() {
  if [[ -n "$VOLUME_NAME" ]]; then
    return 0
  fi
  if container_exists; then
    VOLUME_NAME="$(docker container inspect -f '{{range .Mounts}}{{if eq .Destination "/data"}}{{.Name}}{{end}}{{end}}' "$CONTAINER_NAME")"
  fi
  if [[ -z "$VOLUME_NAME" ]]; then
    if docker volume inspect "${COMPOSE_PROJECT}_neo4j_data" >/dev/null 2>&1; then
      VOLUME_NAME="${COMPOSE_PROJECT}_neo4j_data"
    else
      VOLUME_NAME="neo4j_data"
    fi
  fi
}

image_version() {
  local image="$1"
  docker run --rm --entrypoint neo4j "$image" --version 2>/dev/null | tr -d '[:space:]'
}

version_tuple() {
  local v="${1#v}"
  v="${v%%-*}"
  local major minor patch
  IFS='.' read -r major minor patch <<< "$v"
  printf '%d %d %d' "${major:-0}" "${minor:-0}" "${patch:-0}"
}

version_cmp() {
  local a1 a2 a3 b1 b2 b3
  read -r a1 a2 a3 <<< "$(version_tuple "$1")"
  read -r b1 b2 b3 <<< "$(version_tuple "$2")"
  if (( a1 != b1 )); then
    (( a1 < b1 )) && printf '%s' "-1" || printf '1'
  elif (( a2 != b2 )); then
    (( a2 < b2 )) && printf '%s' "-1" || printf '1'
  elif (( a3 != b3 )); then
    (( a3 < b3 )) && printf '%s' "-1" || printf '1'
  else
    printf '0'
  fi
}

needs_lts_hop() {
  local cur="$1"
  local major minor _patch
  read -r major minor _patch <<< "$(version_tuple "$cur")"
  if (( major >= 2025 )); then
    return 1
  fi
  if (( major == 5 && minor >= 26 )); then
    return 1
  fi
  return 0
}

cypher() {
  local query="$1"
  NEO4J_USERNAME="$NEO4J_USER" NEO4J_PASSWORD="$NEO4J_PASSWORD" \
    docker exec -e NEO4J_USERNAME -e NEO4J_PASSWORD "$CONTAINER_NAME" \
    cypher-shell -a "bolt://127.0.0.1:7687" --format plain "$query" </dev/null 2>/dev/null
}

scalar_query() {
  local query="$1"
  cypher "$query" | tail -n 1 | tr -d '\r' | sed 's/^"//; s/"$//'
}

wait_for_ready() {
  local timeout="${1:-180}" waited=0
  while (( waited < timeout )); do
    if container_running; then
      if cypher 'RETURN 1 AS ok;' >/dev/null 2>&1; then
        return 0
      fi
    fi
    sleep 2
    waited=$((waited + 2))
  done
  warn "Neo4j did not become ready within ${timeout}s. Recent logs:"
  docker logs --tail 40 "$CONTAINER_NAME" >&2 || true
  return 1
}

wait_for_healthy() {
  local timeout="${1:-120}" waited=0 status
  while (( waited < timeout )); do
    status="$(docker container inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' "$CONTAINER_NAME" 2>/dev/null || true)"
    case "$status" in
      healthy|none) return 0 ;;
    esac
    sleep 2
    waited=$((waited + 2))
  done
  warn "Container healthcheck did not pass within ${timeout}s (status: ${status:-unknown})."
  return 1
}

compose_cmd() {
  local env_args=()
  if [[ -n "$ENV_FILE" && -f "$ENV_FILE" ]]; then
    env_args=(--env-file "$ENV_FILE")
  fi
  docker compose "${env_args[@]}" -p "$COMPOSE_PROJECT" -f "$COMPOSE_FILE" "$@"
}

start_image() {
  local image="$1"
  if ! $NO_COMPOSE_EDIT && [[ -n "$COMPOSE_FILE" ]]; then
    local override
    override="$(mktemp)"
    printf 'services:\n  %s:\n    image: %s\n' "$COMPOSE_SERVICE" "$image" > "$override"
    compose_cmd -f "$override" up -d --no-deps "$COMPOSE_SERVICE"
    rm -f "$override"
    local cid
    cid="$(compose_cmd ps -aq "$COMPOSE_SERVICE" | head -n 1)"
    CONTAINER_NAME="$(docker container inspect -f '{{.Name}}' "$cid")"
    CONTAINER_NAME="${CONTAINER_NAME#/}"
  else
    recreate_standalone "$image"
  fi
}

recreate_standalone() {
  local image="$1"
  local args=() line src dst rw hip hport cport rp net

  while IFS= read -r line; do
    [[ -z "$line" ]] && continue
    case "$line" in
      PATH=*|JAVA_HOME=*|NEO4J_SHA256=*|NEO4J_TARBALL=*|NEO4J_EDITION=*|NEO4J_HOME=*|LANG=*) continue ;;
    esac
    args+=(-e "$line")
  done < <(docker container inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "$CONTAINER_NAME")

  while IFS='|' read -r src dst rw; do
    [[ -z "$src" || -z "$dst" ]] && continue
    if [[ "$rw" == "false" ]]; then
      args+=(-v "${src}:${dst}:ro")
    else
      args+=(-v "${src}:${dst}")
    fi
  done < <(docker container inspect -f '{{range .Mounts}}{{if eq .Type "volume"}}{{.Name}}{{else}}{{.Source}}{{end}}|{{.Destination}}|{{.RW}}{{println}}{{end}}' "$CONTAINER_NAME")

  while IFS='|' read -r cport hip hport; do
    [[ -z "$cport" ]] && continue
    if [[ -n "$hip" && "$hip" != "0.0.0.0" && "$hip" != "::" ]]; then
      args+=(-p "${hip}:${hport}:${cport}")
    elif [[ -n "$hport" ]]; then
      args+=(-p "${hport}:${cport}")
    else
      args+=(-p "$cport")
    fi
  done < <(docker container inspect -f '{{range $p, $bindings := .HostConfig.PortBindings}}{{range $bindings}}{{printf "%s|%s|%s\n" $p .HostIp .HostPort}}{{end}}{{end}}' "$CONTAINER_NAME")

  rp="$(docker container inspect -f '{{.HostConfig.RestartPolicy.Name}}' "$CONTAINER_NAME")"
  if [[ -n "$rp" && "$rp" != "no" ]]; then
    args+=(--restart "$rp")
  fi

  net="$(docker container inspect -f '{{.HostConfig.NetworkMode}}' "$CONTAINER_NAME")"
  if [[ -n "$net" && "$net" != "default" && "$net" != "bridge" && "$net" != "host" && "$net" != "none" ]]; then
    args+=(--network "$net")
  fi

  local cid_short alias
  cid_short="$(docker container inspect -f '{{.Id}}' "$CONTAINER_NAME")"
  cid_short="${cid_short:0:12}"
  while IFS='|' read -r alias_net alias; do
    [[ -z "$alias_net" || -z "$alias" || "$alias" == "$cid_short" ]] && continue
    if [[ "$alias_net" == "$net" ]]; then
      args+=(--network-alias "$alias")
    fi
  done < <(docker container inspect -f '{{range $n, $cfg := .NetworkSettings.Networks}}{{range $cfg.Aliases}}{{printf "%s|%s\n" $n .}}{{end}}{{end}}' "$CONTAINER_NAME")

  docker rm -f "$CONTAINER_NAME" >/dev/null
  docker run -d --name "$CONTAINER_NAME" "${args[@]}" "$image" >/dev/null
}

stop_neo4j() {
  if container_running; then
    log "Stopping container $CONTAINER_NAME (graceful, up to 120s)…"
    run docker stop --time 120 "$CONTAINER_NAME" >/dev/null
  fi
}

update_compose_image() {
  local image="$1"
  if $NO_COMPOSE_EDIT || [[ -z "$COMPOSE_FILE" || ! -f "$COMPOSE_FILE" ]]; then
    return 0
  fi
  local tmp
  tmp="$(mktemp)"
  awk -v svc="  ${COMPOSE_SERVICE}:" -v img="$image" '
    /^  [A-Za-z0-9_.-]+:/ { in_svc = ($0 == svc) }
    in_svc && /^    image:/ && !done {
      if ($0 ~ /\$\{NEO4J_IMAGE:-[^}]+\}/) {
        sub(/\$\{NEO4J_IMAGE:-[^}]+\}/, "${NEO4J_IMAGE:-" img "}")
      } else {
        sub(/image:[[:space:]]*[^[:space:]#]+/, "image: " img)
      }
      done = 1
    }
    { print }
  ' "$COMPOSE_FILE" > "$tmp"
  cat "$tmp" > "$COMPOSE_FILE"
  rm -f "$tmp"
}

check_removed_settings() {
  container_exists || return 0
  local env_dump key bad=0
  env_dump="$(docker container inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "$CONTAINER_NAME")"
  while IFS='=' read -r key _; do
    case "$key" in
      NEO4J_server_discovery__*|NEO4J_dbms_cluster_discovery__*|NEO4J_dbms_kubernetes_discovery__*|\
      NEO4J_server_groups|NEO4J_server_max__databases|NEO4J_db_tx__state__memory__allocation|\
      NEO4J_server_memory__off__heap__block__cache__size)
        warn "Removed/renamed Neo4j 2025+ setting detected: $key"
        bad=1
        ;;
      NEO4J_db__query__default__language)
        warn "Removed in Neo4j 2026.11 (strict config validation rejects it): $key"
        warn "CYPHER_25 is the default query language; remove the env var from the compose service and retry."
        bad=1
        ;;
    esac
  done <<< "$env_dump"
  if (( bad )); then
    die "Update removed Neo4j settings before upgrading (see https://neo4j.com/docs/operations-manual/current/breaking-changes/)."
  fi
}

check_disk_space() {
  local vol_size_kb backup_avail_kb
  vol_size_kb="$(docker run --rm --user 0 --entrypoint du -v "$VOLUME_NAME:/data:ro" "$1" -sk /data 2>/dev/null | awk '{print $1}' || echo 0)"
  vol_size_kb="${vol_size_kb:-0}"
  mkdir -p "$BACKUP_DIR"
  backup_avail_kb="$(df -Pk "$BACKUP_DIR" | awk 'NR==2 {print $4}')"
  if (( vol_size_kb > 0 && backup_avail_kb < vol_size_kb * 2 )); then
    die "Insufficient free space in $BACKUP_DIR (need at least 2x /data size: $((vol_size_kb / 1024)) MiB used, $((backup_avail_kb / 1024)) MiB free)."
  fi
  log "Disk check OK (/data: $((vol_size_kb / 1024)) MiB, backup dir free: $((backup_avail_kb / 1024)) MiB)."
}

volume_has_neo4j_db() {
  docker run --rm --user 0 --entrypoint test -v "$VOLUME_NAME:/data:ro" "$1" -d /data/databases/neo4j >/dev/null 2>&1
}

print_rollback_help() {
  local dir="$1" old_image="${2:-$FROM_IMAGE}"
  cat <<EOF

Rollback (Neo4j does not support in-place downgrades):
  Full volume restore (restores graph, system DB, users, and config exactly):
    ./scripts/neo4j-upgrade.sh --rollback "$dir"

  Dump-only restore into the previous image ($old_image):
    ./scripts/neo4j-upgrade.sh --rollback-dump "$dir" --from-image "$old_image"

  If you prefer to start fresh, the graph can also be rebuilt from PostgreSQL
  snapshots via Admin -> Data -> Import -> "Rebuild Neo4j graph after import"
  (rebuild_graph).
EOF
}

resolve_rollback_artifacts() {
  local input="$1"
  if [[ -d "$input" ]]; then
    ROLLBACK_DIR="$(cd "$input" && pwd)"
    if [[ -f "$ROLLBACK_DIR/metadata.env" ]]; then
      FROM_IMAGE="${FROM_IMAGE:-$(read_env_value OLD_IMAGE "$ROLLBACK_DIR/metadata.env")}"
      DUMP_FILE="$(read_env_value DUMP_FILE "$ROLLBACK_DIR/metadata.env")"
      TARBALL_FILE="$(read_env_value VOLUME_TARBALL "$ROLLBACK_DIR/metadata.env")"
    fi
    if [[ -z "${DUMP_FILE:-}" ]]; then
      DUMP_FILE="$(find "$ROLLBACK_DIR" -maxdepth 1 -name '*.dump' | head -n 1)"
    fi
    if [[ -z "${TARBALL_FILE:-}" ]]; then
      TARBALL_FILE="$(find "$ROLLBACK_DIR" -maxdepth 1 -name '*.tar.gz' | head -n 1)"
    fi
  elif [[ -f "$input" ]]; then
    ROLLBACK_DIR="$(cd "$(dirname "$input")" && pwd)"
    case "$input" in
      *.dump)   DUMP_FILE="$(cd "$(dirname "$input")" && pwd)/$(basename "$input")" ;;
      *.tar.gz) TARBALL_FILE="$(cd "$(dirname "$input")" && pwd)/$(basename "$input")" ;;
      *)        die "Unsupported rollback file: $input" ;;
    esac
  else
    die "Rollback path not found: $input"
  fi

  if [[ -z "$FROM_IMAGE" ]]; then
    local base ver
    base="$(basename "${DUMP_FILE:-$TARBALL_FILE}")"
    if [[ "$base" =~ neo4j-([0-9]+\.[0-9]+\.[0-9]+) ]]; then
      ver="${BASH_REMATCH[1]}"
      FROM_IMAGE="neo4j:${ver}"
    else
      die "Could not determine old image; pass --from-image neo4j:<old-version>"
    fi
  fi
}

do_rollback() {
  resolve_rollback_artifacts "$ROLLBACK_PATH"
  resolve_container_name
  resolve_volume_name

  log "Rollback mode ($ROLLBACK_MODE): target container=$CONTAINER_NAME volume=$VOLUME_NAME old_image=$FROM_IMAGE"
  if $DRY_RUN; then
    log "[dry-run] Would stop $CONTAINER_NAME, restore backup from $ROLLBACK_DIR using $FROM_IMAGE, and restart."
    exit 0
  fi

  docker pull "$FROM_IMAGE" >/dev/null
  stop_neo4j

  if [[ "$ROLLBACK_MODE" == "volume" && -n "${TARBALL_FILE:-}" && -s "${TARBALL_FILE:-}" ]]; then
    log "Restoring full /data volume from $TARBALL_FILE …"
    docker run --rm --user 0 --entrypoint bash \
      -v "$VOLUME_NAME:/data" \
      -v "$ROLLBACK_DIR:/backups:ro" \
      "$FROM_IMAGE" \
      -c 'find /data -mindepth 1 -maxdepth 1 -exec rm -rf {} + && tar -xzf "/backups/$(basename "$1")" -C /data' \
      _ "$TARBALL_FILE"
  else
    [[ -n "${DUMP_FILE:-}" && -s "${DUMP_FILE:-}" ]] || die "No non-empty .dump found in $ROLLBACK_DIR"
    log "Resetting upgraded neo4j/system stores and transaction logs (preserving dbms/auth.ini)…"
    docker run --rm --user 0 --entrypoint bash -v "$VOLUME_NAME:/data" "$FROM_IMAGE" \
      -c 'rm -rf /data/databases/neo4j /data/transactions/neo4j /data/databases/system /data/transactions/system'
    log "Loading dump $DUMP_FILE into $FROM_IMAGE …"
    if ! docker run --rm \
      -v "$VOLUME_NAME:/data" \
      -v "$DUMP_FILE:/backups/neo4j.dump:ro" \
      "$FROM_IMAGE" \
      neo4j-admin database load neo4j --from-path=/backups --overwrite-destination=true \
      > "$ROLLBACK_DIR/rollback-load.log" 2>&1; then
      tail -n 30 "$ROLLBACK_DIR/rollback-load.log" >&2 || true
      die "neo4j-admin database load failed. Use full volume rollback: $0 --rollback \"$ROLLBACK_DIR\""
    fi
  fi

  if ! $NO_COMPOSE_EDIT && [[ -n "$COMPOSE_FILE" && -f "$COMPOSE_FILE" ]]; then
    log "Updating $COMPOSE_FILE service '$COMPOSE_SERVICE' back to image: $FROM_IMAGE"
    update_compose_image "$FROM_IMAGE"
  fi
  start_image "$FROM_IMAGE"
  wait_for_ready 180
  wait_for_healthy 120
  log "Rollback complete. Server version: $(scalar_query "CALL dbms.components() YIELD name, versions WHERE name STARTS WITH 'Neo4j' RETURN versions[0];")"
  log "Nodes: $(scalar_query 'MATCH (n) RETURN count(n);') | Relationships: $(scalar_query 'MATCH ()-[r]->() RETURN count(r);')"
}

if [[ -n "$ROLLBACK_MODE" ]]; then
  do_rollback
  exit 0
fi

command -v docker >/dev/null 2>&1 || die "docker CLI not found"
docker info >/dev/null 2>&1 || die "Docker daemon is not reachable"

resolve_container_name
resolve_volume_name

if ! $NO_COMPOSE_EDIT && [[ -n "$COMPOSE_FILE" && -f "$COMPOSE_FILE" ]]; then
  if ! grep -qE "^  ${COMPOSE_SERVICE}:" "$COMPOSE_FILE"; then
    die "Service '$COMPOSE_SERVICE' not found in $COMPOSE_FILE"
  fi
fi

CURRENT_IMAGE=""
CURRENT_VERSION=""
if container_exists; then
  CURRENT_IMAGE="$(docker container inspect -f '{{.Config.Image}}' "$CONTAINER_NAME")"
  if container_running; then
    CURRENT_VERSION="$(docker exec "$CONTAINER_NAME" neo4j --version 2>/dev/null | tr -d '[:space:]' || true)"
  fi
  if [[ -z "$CURRENT_VERSION" ]]; then
    CURRENT_VERSION="$(image_version "$CURRENT_IMAGE")"
  fi
else
  if ! $NO_COMPOSE_EDIT && [[ -n "$COMPOSE_FILE" && -f "$COMPOSE_FILE" ]]; then
    CURRENT_IMAGE="$(awk -v svc="  $COMPOSE_SERVICE:" '
      $0 == svc {in_svc=1; next}
      in_svc && /^  [A-Za-z0-9_.-]+:/ {in_svc=0}
      in_svc && /^    image:/ {gsub(/["\x27]/, "", $2); print $2; exit}
    ' "$COMPOSE_FILE")"
  fi
  CURRENT_IMAGE="${CURRENT_IMAGE:-neo4j:5}"
  CURRENT_VERSION="$(image_version "$CURRENT_IMAGE")"
fi

TARGET_VERSION="$(image_version "$TARGET_IMAGE")"
[[ -n "$TARGET_VERSION" ]] || die "Could not determine version for $TARGET_IMAGE"
LTS_VERSION="$(image_version "$LTS_IMAGE")"
[[ -n "$LTS_VERSION" ]] || die "Could not determine version for $LTS_IMAGE"

CURRENT_MAJOR="$(version_tuple "$CURRENT_VERSION" | awk '{print $1}')"
if (( CURRENT_MAJOR < 5 )); then
  die "Detected Neo4j $CURRENT_VERSION. Automatic upgrade supports Neo4j 5.x -> 5.26 LTS -> 2026.x. For 4.4, follow Neo4j's 4.4 -> 5.26 dump/load migration guide first."
fi

if (( $(version_cmp "$CURRENT_VERSION" "$TARGET_VERSION") > 0 )); then
  log "Container $CONTAINER_NAME is already running Neo4j $CURRENT_VERSION (newer than target $TARGET_VERSION). Nothing to do."
  exit 0
fi

PRE_STORE=""
if container_running; then
  PRE_STORE="$(scalar_query "SHOW DATABASES YIELD name, store WHERE name = 'neo4j' RETURN store;" || true)"
fi

if [[ "$CURRENT_VERSION" == "$TARGET_VERSION" ]] && container_running; then
  if $TO_BLOCK && [[ "$PRE_STORE" != *block* ]]; then
    log "Neo4j $TARGET_VERSION is running with store '$PRE_STORE'; migrating store to block format."
  else
    log "Neo4j is already on $TARGET_IMAGE ($CURRENT_VERSION). Nothing to do."
    exit 0
  fi
fi

log "Current: image=${CURRENT_IMAGE:-unknown} version=$CURRENT_VERSION container=$CONTAINER_NAME volume=$VOLUME_NAME"
log "Target:  image=$TARGET_IMAGE version=$TARGET_VERSION to_block=$TO_BLOCK"

HOP_LTS=false
if needs_lts_hop "$CURRENT_VERSION"; then
  HOP_LTS=true
  log "Upgrade path: $CURRENT_VERSION -> $LTS_VERSION (5.26 LTS checkpoint) -> $TARGET_VERSION"
else
  log "Upgrade path: $CURRENT_VERSION -> $TARGET_VERSION (direct from 5.26 LTS / 2025-2026 checkpoint)"
fi

check_removed_settings

if $DRY_RUN; then
  log "[dry-run] Would pull $TARGET_IMAGE${HOP_LTS:+ and $LTS_IMAGE}, check disk space, record counts, stop $CONTAINER_NAME,"
  log "[dry-run] dump 'neo4j' + archive /data into $BACKUP_DIR/<timestamp>-$CURRENT_VERSION, run migrations, start $TARGET_IMAGE, and verify."
  if [[ -n "$COMPOSE_FILE" && ! $NO_COMPOSE_EDIT ]]; then
    log "[dry-run] Would update service '$COMPOSE_SERVICE' image in $COMPOSE_FILE to $TARGET_IMAGE."
  fi
  exit 0
fi

docker pull "$TARGET_IMAGE" >/dev/null
if $HOP_LTS; then
  docker pull "$LTS_IMAGE" >/dev/null
fi
check_disk_space "$CURRENT_IMAGE"

PRE_NODES=""
PRE_RELS=""
PRE_CONSTRAINTS=""
PRE_INDEXES=""
capture_counts() {
  PRE_NODES="$(scalar_query 'MATCH (n) RETURN count(n);' || true)"
  PRE_RELS="$(scalar_query 'MATCH ()-[r]->() RETURN count(r);' || true)"
  PRE_CONSTRAINTS="$(scalar_query 'SHOW CONSTRAINTS YIELD name RETURN count(name);' || true)"
  PRE_INDEXES="$(scalar_query 'SHOW INDEXES YIELD name RETURN count(name);' || true)"
  PRE_STORE="$(scalar_query "SHOW DATABASES YIELD name, store WHERE name = 'neo4j' RETURN store;" || true)"
  log "Pre-upgrade state: nodes=${PRE_NODES:-n/a} rels=${PRE_RELS:-n/a} constraints=${PRE_CONSTRAINTS:-n/a} indexes=${PRE_INDEXES:-n/a} store=${PRE_STORE:-n/a}"
}

if container_running; then
  if ! cypher 'RETURN 1 AS ok;' >/dev/null 2>&1; then
    die "Cannot authenticate to running Neo4j with NEO4J_USER/NEO4J_PASSWORD from env or ${ENV_FILE:-defaults}. Aborting before any changes."
  fi
  capture_counts
else
  warn "Container $CONTAINER_NAME is not running; graph counts will be baselined during the 5.26 LTS step if applicable."
fi

TS="$(date -u +%Y%m%dT%H%M%SZ)"
mkdir -p "$BACKUP_DIR"
chmod 700 "$BACKUP_DIR"
RUN_BACKUP_DIR="$BACKUP_DIR/${TS}-${CURRENT_VERSION}"
mkdir -p "$RUN_BACKUP_DIR"
# Allow the container's neo4j user (uid 7474) to write the dump; the 0700 parent
# keeps backups private on the host and the sticky bit protects files inside.
chmod 1777 "$RUN_BACKUP_DIR"
RUN_BACKUP_DIR="$(cd "$RUN_BACKUP_DIR" && pwd)"
DUMP_FILE="$RUN_BACKUP_DIR/neo4j-${CURRENT_VERSION}.dump"
TARBALL_FILE="$RUN_BACKUP_DIR/neo4j-data-${CURRENT_VERSION}.tar.gz"

stop_neo4j

if volume_has_neo4j_db "$CURRENT_IMAGE"; then
  log "Taking offline neo4j-admin dump of database 'neo4j'…"
  if ! docker run --rm \
      -v "$VOLUME_NAME:/data" \
      -v "$RUN_BACKUP_DIR:/backups" \
      "$CURRENT_IMAGE" \
      neo4j-admin database dump neo4j --to-path=/backups --overwrite-destination=true \
      > "$RUN_BACKUP_DIR/dump.log" 2>&1; then
    tail -n 30 "$RUN_BACKUP_DIR/dump.log" >&2 || true
    die "Backup dump failed; refusing to continue. Data was not modified. Container $CONTAINER_NAME is stopped."
  fi
  if [[ ! -s "$RUN_BACKUP_DIR/neo4j.dump" ]]; then
    die "Backup dump file missing or empty; refusing to continue. Container $CONTAINER_NAME is stopped."
  fi
  mv "$RUN_BACKUP_DIR/neo4j.dump" "$DUMP_FILE"
  log "Dump backup verified: $DUMP_FILE ($(du -h "$DUMP_FILE" | awk '{print $1}'))"
else
  warn "No existing 'neo4j' database found on volume $VOLUME_NAME; skipping database dump."
fi

if ! $SKIP_VOLUME_BACKUP; then
  log "Taking full /data volume tarball backup…"
  if ! docker run --rm --user 0 --entrypoint tar \
      -v "$VOLUME_NAME:/data:ro" \
      -v "$RUN_BACKUP_DIR:/backups" \
      "$CURRENT_IMAGE" \
      -czf "/backups/$(basename "$TARBALL_FILE")" -C /data .; then
    die "Volume backup failed; refusing to continue. Container $CONTAINER_NAME is stopped."
  fi
  if [[ ! -s "$TARBALL_FILE" ]] || ! tar -tzf "$TARBALL_FILE" >/dev/null 2>&1; then
    die "Volume tarball missing, empty, or corrupt; refusing to continue. Container $CONTAINER_NAME is stopped."
  fi
  log "Volume backup verified: $TARBALL_FILE ($(du -h "$TARBALL_FILE" | awk '{print $1}'))"
fi

chmod 700 "$RUN_BACKUP_DIR"

cat > "$RUN_BACKUP_DIR/metadata.env" <<EOF
OLD_IMAGE=$CURRENT_IMAGE
OLD_VERSION=$CURRENT_VERSION
TARGET_IMAGE=$TARGET_IMAGE
TARGET_VERSION=$TARGET_VERSION
CONTAINER_NAME=$CONTAINER_NAME
VOLUME_NAME=$VOLUME_NAME
DUMP_FILE=$DUMP_FILE
VOLUME_TARBALL=$TARBALL_FILE
PRE_NODES=$PRE_NODES
PRE_RELS=$PRE_RELS
PRE_CONSTRAINTS=$PRE_CONSTRAINTS
PRE_INDEXES=$PRE_INDEXES
PRE_STORE=$PRE_STORE
TO_BLOCK=$TO_BLOCK
CREATED_UTC=$TS
EOF
chmod 600 "$RUN_BACKUP_DIR/metadata.env"

if $HOP_LTS; then
  log "Step 1/3: Starting intermediate $LTS_IMAGE (5.26 LTS checkpoint)…"
  start_image "$LTS_IMAGE"
  wait_for_ready 240 || die "5.26 LTS failed to start. Restore backup from $RUN_BACKUP_DIR before retrying."
  if [[ -z "$PRE_NODES" ]]; then
    capture_counts
  fi
  stop_neo4j
  log "Running neo4j-admin database migrate neo4j on 5.26 LTS…"
  if ! docker run --rm -v "$VOLUME_NAME:/data" "$LTS_IMAGE" \
      neo4j-admin database migrate neo4j > "$RUN_BACKUP_DIR/migrate-5.26.log" 2>&1; then
    tail -n 30 "$RUN_BACKUP_DIR/migrate-5.26.log" >&2 || true
    die "5.26 LTS store migration failed. Restore backup from $RUN_BACKUP_DIR."
  fi
fi

if $TO_BLOCK; then
  log "Migrating 'neo4j' database to block store format on $TARGET_IMAGE…"
  if ! docker run --rm -v "$VOLUME_NAME:/data" "$TARGET_IMAGE" \
      neo4j-admin database migrate --to-format=block neo4j > "$RUN_BACKUP_DIR/migrate-block.log" 2>&1; then
    tail -n 30 "$RUN_BACKUP_DIR/migrate-block.log" >&2 || true
    die "Block store format migration failed. Restore backup from $RUN_BACKUP_DIR."
  fi
fi

if ! $NO_COMPOSE_EDIT && [[ -n "$COMPOSE_FILE" && -f "$COMPOSE_FILE" ]]; then
  cp "$COMPOSE_FILE" "$RUN_BACKUP_DIR/$(basename "$COMPOSE_FILE").bak"
  log "Updating $COMPOSE_FILE service '$COMPOSE_SERVICE' to image: $TARGET_IMAGE"
  update_compose_image "$TARGET_IMAGE"
fi

log "Starting target image $TARGET_IMAGE…"
start_image "$TARGET_IMAGE"
wait_for_ready 240 || die "Neo4j $TARGET_VERSION failed to become ready. Roll back with: $0 --rollback \"$RUN_BACKUP_DIR\""
wait_for_healthy 120 || warn "Healthcheck not reported healthy yet; Bolt is responding."

POST_VERSION="$(scalar_query "CALL dbms.components() YIELD name, versions WHERE name STARTS WITH 'Neo4j' RETURN versions[0];")"
POST_NODES="$(scalar_query 'MATCH (n) RETURN count(n);')"
POST_RELS="$(scalar_query 'MATCH ()-[r]->() RETURN count(r);')"
POST_CONSTRAINTS="$(scalar_query 'SHOW CONSTRAINTS YIELD name RETURN count(name);')"
POST_INDEXES="$(scalar_query 'SHOW INDEXES YIELD name RETURN count(name);')"
POST_STORE="$(scalar_query "SHOW DATABASES YIELD name, store WHERE name = 'neo4j' RETURN store;")"

log "Post-upgrade state: version=$POST_VERSION nodes=$POST_NODES rels=$POST_RELS constraints=$POST_CONSTRAINTS indexes=$POST_INDEXES store=$POST_STORE"

if [[ -n "$PRE_NODES" && "$PRE_NODES" != "$POST_NODES" ]] || \
   [[ -n "$PRE_RELS" && "$PRE_RELS" != "$POST_RELS" ]] || \
   [[ -n "$PRE_CONSTRAINTS" && "$PRE_CONSTRAINTS" != "$POST_CONSTRAINTS" ]] || \
   [[ -n "$PRE_INDEXES" && "$PRE_INDEXES" != "$POST_INDEXES" ]]; then
  print_rollback_help "$RUN_BACKUP_DIR" "$CURRENT_IMAGE" >&2
  die "Post-upgrade counts do not match pre-upgrade counts! Roll back using the backup above."
fi

cat > "$RUN_BACKUP_DIR/ROLLBACK.txt" <<EOF
Neo4j upgrade $CURRENT_VERSION -> $POST_VERSION completed at $(date -u +%Y-%m-%dT%H:%M:%SZ).

To roll back (Neo4j does not support in-place downgrades):
  ./scripts/neo4j-upgrade.sh --rollback "$RUN_BACKUP_DIR"
  ./scripts/neo4j-upgrade.sh --rollback-dump "$RUN_BACKUP_DIR" --from-image "$CURRENT_IMAGE"
EOF

log "Upgrade to $TARGET_IMAGE ($POST_VERSION) completed and verified."
print_rollback_help "$RUN_BACKUP_DIR" "$CURRENT_IMAGE"

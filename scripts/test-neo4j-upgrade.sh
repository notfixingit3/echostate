#!/usr/bin/env bash
# End-to-end Docker test for scripts/neo4j-upgrade.sh.
#
# Uses only uniquely named throwaway containers, volumes, networks, and random
# localhost ports. Never touches existing EchoState or other running containers.
#
# Coverage:
#   1. neo4j:5 (floating) -> neo4j:2026.11.0 with seeded EchoState graph data,
#      custom constraints/indexes, backup verification, property checksums,
#      healthcheck, Go integration tests, idempotence, and both rollback modes.
#   2. neo4j:5.23.0 -> neo4j:5.26.35 (LTS checkpoint) -> neo4j:2026.11.0.
#   3. Optional block store format migration (--to-block) on 2026.11.0.
#
# Usage:
#   ./scripts/test-neo4j-upgrade.sh

set -euo pipefail
{ set +x; } 2>/dev/null || true
umask 077

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root"

command -v docker >/dev/null 2>&1 || { echo "ERROR: docker is required" >&2; exit 1; }
docker info >/dev/null 2>&1 || { echo "ERROR: Docker daemon is not reachable" >&2; exit 1; }

RUN_ID="$$-$(date +%s)"
PROJECT="echostate-neo4j-test-${RUN_ID}"
CONTAINER="echostate-neo4j-test-${RUN_ID}"
VOLUME="echostate-neo4j-test-vol-${RUN_ID}"
WORK_DIR="$(mktemp -d /tmp/echostate-neo4j-test-XXXXXX)"
COMPOSE_FILE="$WORK_DIR/docker-compose.yml"
ENV_FILE="$WORK_DIR/test.env"
BACKUP_DIR="$WORK_DIR/backups"
UPGRADE_SCRIPT="$repo_root/scripts/neo4j-upgrade.sh"

TEST_NEO4J_USER="neo4j"
TEST_NEO4J_PASSWORD="test-$(date +%s%N)-$$"

log() { printf '\n=== %s ===\n' "$*"; }

cleanup() {
  local rc=$?
  docker compose --env-file "$ENV_FILE" -p "$PROJECT" -f "$COMPOSE_FILE" down -v --remove-orphans >/dev/null 2>&1 || true
  docker rm -f "$CONTAINER" >/dev/null 2>&1 || true
  docker volume rm -f "$VOLUME" >/dev/null 2>&1 || true
  docker network rm "${PROJECT}_default" >/dev/null 2>&1 || true
  rm -rf "$WORK_DIR"
  if (( rc == 0 )); then
    echo "Cleanup complete: removed throwaway containers, volumes, and temp files."
  fi
}
trap cleanup EXIT

write_compose() {
  local image="$1"
  cat > "$COMPOSE_FILE" <<EOF
services:
  neo4j:
    image: ${image}
    container_name: ${CONTAINER}
    environment:
      NEO4J_AUTH: \${NEO4J_USER:-neo4j}/\${NEO4J_PASSWORD:?missing NEO4J_PASSWORD}
    ports:
      - "127.0.0.1::7687"
      - "127.0.0.1::7474"
    volumes:
      - neo4j_data:/data
    healthcheck:
      test: ["CMD-SHELL", "cypher-shell -a bolt://localhost:7687 -u \\"\$\${NEO4J_AUTH%%/*}\\" -p \\"\$\${NEO4J_AUTH#*/}\\" --format plain 'RETURN 1;' >/dev/null 2>&1 || exit 1"]
      interval: 5s
      timeout: 5s
      retries: 30
      start_period: 60s
volumes:
  neo4j_data:
    external: true
    name: ${VOLUME}
EOF
  cat > "$ENV_FILE" <<EOF
NEO4J_USER=${TEST_NEO4J_USER}
NEO4J_PASSWORD=${TEST_NEO4J_PASSWORD}
EOF
  chmod 600 "$ENV_FILE"
}

cy() {
  if [[ $# -gt 0 ]]; then
    NEO4J_USERNAME="$TEST_NEO4J_USER" NEO4J_PASSWORD="$TEST_NEO4J_PASSWORD" \
      docker exec -e NEO4J_USERNAME -e NEO4J_PASSWORD "$CONTAINER" \
      cypher-shell -a "bolt://127.0.0.1:7687" --format plain "$@" </dev/null
  else
    NEO4J_USERNAME="$TEST_NEO4J_USER" NEO4J_PASSWORD="$TEST_NEO4J_PASSWORD" \
      docker exec -i -e NEO4J_USERNAME -e NEO4J_PASSWORD "$CONTAINER" \
      cypher-shell -a "bolt://127.0.0.1:7687" --format plain
  fi
}

scalar() {
  cy "$1" | tail -n 1 | tr -d '\r' | sed 's/^"//; s/"$//'
}

wait_ready() {
  for _ in $(seq 1 90); do
    if cy 'RETURN 1;' >/dev/null 2>&1; then
      return 0
    fi
    sleep 2
  done
  docker logs --tail 50 "$CONTAINER" >&2 || true
  echo "ERROR: Neo4j did not become ready" >&2
  return 1
}

wait_healthy() {
  for _ in $(seq 1 90); do
    local st
    st="$(docker inspect -f '{{.State.Health.Status}}' "$CONTAINER" 2>/dev/null || true)"
    if [[ "$st" == "healthy" ]]; then
      return 0
    fi
    sleep 2
  done
  echo "ERROR: healthcheck did not pass" >&2
  return 1
}

host_port() {
  docker port "$CONTAINER" "$1/tcp" | head -n 1 | awk -F: '{print $NF}'
}

seed_graph() {
  log "Seeding EchoState graph schema, constraints, indexes, and sample data"
  cy >/dev/null <<'CYPHER'
CREATE CONSTRAINT target_id_unique IF NOT EXISTS FOR (t:Target) REQUIRE t.id IS UNIQUE;
CREATE CONSTRAINT snapshot_id_unique IF NOT EXISTS FOR (s:Snapshot) REQUIRE s.id IS UNIQUE;
CREATE INDEX asn_number_idx IF NOT EXISTS FOR (a:ASN) ON (a.number);
CREATE INDEX hop_ip_idx IF NOT EXISTS FOR (h:Hop) ON (h.ip);

CREATE (t1:Target {id: '11111111-1111-1111-1111-111111111111', host: 'example.com', created_at: 1735689600})
CREATE (t2:Target {id: '22222222-2222-2222-2222-222222222222', host: 'api.example.com', created_at: 1735689600})
CREATE (s1:Snapshot {id: 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', scanned_at: 1735776000, data_hash: 'hash-a1'})
CREATE (s2:Snapshot {id: 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', scanned_at: 1735862400, data_hash: 'hash-b1'})
CREATE (t1)-[:HAS_SNAPSHOT]->(s1)
CREATE (t2)-[:HAS_SNAPSHOT]->(s2)

CREATE (asn:ASN {number: '15169'})
CREATE (ip:IP {address: '93.184.216.34'})
CREATE (pfx:Prefix {cidr: '93.184.216.0/24', hijack_risk: 'low', rpki_status: 'valid'})
CREATE (jarm:JARM {hash: '27d40d40d29d40d1dc28d1d000a1d0a1d2d2d0002d1d2d2d2d2d2d2d2d2d2d2d2'})
CREATE (ja3s:JA3S {hash: 'f4fe1c9b2d1e8a7c6b5d4e3f2a1b0c9d'})
CREATE (fav:Favicon {mmh3: '-123456789'})
CREATE (issuer:CertIssuer {name: "Let's Encrypt"})
CREATE (ix:IX {id: 1, name: 'Equinix Ashburn', country: 'US', city: 'Ashburn'})

CREATE (t1)-[:HOSTED_ON {snapshot_id: 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', scanned_at: 1735776000}]->(asn)
CREATE (t1)-[:RESOLVES_TO {snapshot_id: 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', scanned_at: 1735776000}]->(ip)
CREATE (t1)-[:IN_PREFIX {snapshot_id: 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', scanned_at: 1735776000}]->(pfx)
CREATE (t1)-[:HAS_JARM {snapshot_id: 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', scanned_at: 1735776000}]->(jarm)
CREATE (t2)-[:HAS_JARM {snapshot_id: 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', scanned_at: 1735862400}]->(jarm)
CREATE (t1)-[:HAS_JA3S {snapshot_id: 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', scanned_at: 1735776000}]->(ja3s)
CREATE (t1)-[:HAS_FAVICON {snapshot_id: 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', scanned_at: 1735776000}]->(fav)
CREATE (t1)-[:SIGNED_BY {snapshot_id: 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', scanned_at: 1735776000}]->(issuer)
CREATE (asn)-[:ANNOUNCES {matches_origin: true, risk: 'low', rpki_status: 'valid', snapshot_id: 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', scanned_at: 1735776000, target_id: '11111111-1111-1111-1111-111111111111'}]->(pfx)
CREATE (asn)-[:VISIBLE_ORIGIN {matches_origin: true, risk: 'low', rpki_status: 'valid', snapshot_id: 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', scanned_at: 1735776000, target_id: '11111111-1111-1111-1111-111111111111'}]->(pfx)
CREATE (t1)-[:HAS_AS_PATH {path_index: 0, position: 0, snapshot_id: 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', scanned_at: 1735776000}]->(asn)
CREATE (asn)-[:AS_PATH_NEXT {target_id: '11111111-1111-1111-1111-111111111111', path_index: 0, position: 1, snapshot_id: 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', scanned_at: 1735776000}]->(asn)
CREATE (asn)-[:PATH_TO_PREFIX {target_id: '11111111-1111-1111-1111-111111111111', path_index: 0, snapshot_id: 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', scanned_at: 1735776000}]->(pfx)
CREATE (asn)-[:PRESENT_AT_IX {speed: 10000, snapshot_id: 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', scanned_at: 1735776000, target_id: '11111111-1111-1111-1111-111111111111'}]->(ix)

CREATE (sub:Subdomain {host: 'api.example.com'})
CREATE (san:CertSAN {name: 'shared.example.com'})
CREATE (dns:DNSHost {host: 'ns1.example.com'})
CREATE (mx:DNSHost {host: 'mail.example.com'})
CREATE (dmarc:DMARCPolicy {policy: 'reject', subdomain_policy: 'quarantine', record: 'v=DMARC1; p=reject'})
CREATE (soa:SOAZone {zone: 'example.com', mname: 'ns1.example.com', rname: 'hostmaster.example.com', serial: 2026010101, record: 'ns1.example.com. hostmaster.example.com. 2026010101'})
CREATE (caa:CAARecord {record: 'issue:letsencrypt.org', tag: 'issue', value: 'letsencrypt.org', flags: 128})
CREATE (mta:MTASTSPolicy {mode: 'enforce', policy_url: 'https://mta-sts.example.com/.well-known/mta-sts.txt', version: 'STSv1'})
CREATE (dnssec:DNSSECStatus {status: 'signed', zone: 'example.com', signed: true})
CREATE (bimi:BIMIRecord {record: 'v=BIMI1; l=https://example.com/logo.svg', logo_url: 'https://example.com/logo.svg', authority: ''})
CREATE (contact:SecurityContact {address: 'mailto:security@example.com', source: 'well-known'})
CREATE (wb:WaybackURL {url: 'https://example.com/old', timestamp: '20250101000000'})
CREATE (ev:IntelEvent {id: 'evt-1', type: 'asn_changed', severity: 'medium', summary: 'Origin ASN changed', field: 'asn.asn', detail: 'AS64500 -> AS15169', detected_at: 1735776000, snapshot_id: 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', source: 'diff'})
CREATE (hit:EnrichmentHit {id: 'enrich:abc123', provider: 'shodan', summary: 'Shodan host 93.184.216.34 (Example Org)', snapshot_id: 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', detected_at: 1735776000, source: 'enrichment'})

CREATE (sub)-[:SCANNED_AS]->(t2)
CREATE (san)-[:SCANNED_AS]->(t2)
CREATE (t1)-[:DISCOVERED_VIA_CT {snapshot_id: 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', scanned_at: 1735776000}]->(sub)
CREATE (t1)-[:HAS_SAN {snapshot_id: 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', scanned_at: 1735776000}]->(san)
CREATE (t1)-[:USES_NS {snapshot_id: 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', scanned_at: 1735776000}]->(dns)
CREATE (t1)-[:USES_MX {snapshot_id: 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', scanned_at: 1735776000}]->(mx)
CREATE (t1)-[:ALIASES_TO {snapshot_id: 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', scanned_at: 1735776000}]->(dns)
CREATE (t1)-[:HAS_DMARC {snapshot_id: 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', scanned_at: 1735776000}]->(dmarc)
CREATE (t1)-[:HAS_SOA {snapshot_id: 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', scanned_at: 1735776000}]->(soa)
CREATE (t1)-[:HAS_CAA {snapshot_id: 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', scanned_at: 1735776000}]->(caa)
CREATE (t1)-[:HAS_MTA_STS {snapshot_id: 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', scanned_at: 1735776000}]->(mta)
CREATE (t1)-[:HAS_DNSSEC {snapshot_id: 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', scanned_at: 1735776000}]->(dnssec)
CREATE (t1)-[:HAS_BIMI {snapshot_id: 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', scanned_at: 1735776000}]->(bimi)
CREATE (t1)-[:HAS_SECURITY_CONTACT {snapshot_id: 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', scanned_at: 1735776000}]->(contact)
CREATE (t1)-[:ARCHIVED_AT {snapshot_id: 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', scanned_at: 1735776000}]->(wb)
CREATE (s1)-[:DETECTED {order: 0}]->(ev)
CREATE (t1)-[:HAS_INTEL_EVENT]->(ev)
CREATE (s1)-[:ENRICHED_BY]->(hit)
CREATE (t1)-[:HAS_ENRICHMENT_HIT]->(hit)

CREATE (h1:Hop {target_id: '11111111-1111-1111-1111-111111111111', hop: 1, vantage: 'local', snapshot_id: 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', ip: '192.0.2.1', timeout: false, rtt_ms: 1.5, country: 'US', city: 'Ashburn', latitude: 39.04, longitude: -77.48, vantage_label: 'Local scanner', scanned_at: 1735776000})
CREATE (h2:Hop {target_id: '11111111-1111-1111-1111-111111111111', hop: 2, vantage: 'local', snapshot_id: 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', ip: '93.184.216.34', timeout: false, rtt_ms: 12.3, country: 'US', city: 'Reston', latitude: 38.96, longitude: -77.35, vantage_label: 'Local scanner', scanned_at: 1735776000})
CREATE (shared:SharedHop {ip: '93.184.216.34'})
CREATE (t1)-[:TRACEROUTE_HOP {order: 1, vantage: 'local', snapshot_id: 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', scanned_at: 1735776000}]->(h1)
CREATE (t1)-[:TRACEROUTE_HOP {order: 2, vantage: 'local', snapshot_id: 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', scanned_at: 1735776000}]->(h2)
CREATE (h1)-[:NEXT_HOP {snapshot_id: 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', scanned_at: 1735776000}]->(h2)
CREATE (h2)-[:SHARED_AT {snapshot_id: 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', scanned_at: 1735776000}]->(shared)
CREATE (h2)-[:REACHES {snapshot_id: 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', scanned_at: 1735776000}]->(ip);
CYPHER
}

snapshot_state() {
  local out_dir="$1"
  mkdir -p "$out_dir"
  cy 'MATCH (n) RETURN count(n);' | tail -n 1 | tr -d '\r' > "$out_dir/nodes"
  cy 'MATCH ()-[r]->() RETURN count(r);' | tail -n 1 | tr -d '\r' > "$out_dir/rels"
  cy 'SHOW CONSTRAINTS YIELD name RETURN count(name);' | tail -n 1 | tr -d '\r' > "$out_dir/constraints"
  cy 'SHOW INDEXES YIELD name RETURN count(name);' | tail -n 1 | tr -d '\r' > "$out_dir/indexes"
  cy 'MATCH (n) RETURN labels(n) AS l, properties(n) AS p;' | tr -d '\r' | LC_ALL=C sort | sha256sum | awk '{print $1}' > "$out_dir/node_props_sha"
  cy 'MATCH (a)-[r]->(b) RETURN type(r) AS t, properties(r) AS p, labels(a) AS al, properties(a) AS ap, labels(b) AS bl, properties(b) AS bp;' | tr -d '\r' | LC_ALL=C sort | sha256sum | awk '{print $1}' > "$out_dir/rel_props_sha"
  printf 'nodes=%s rels=%s constraints=%s indexes=%s\n' \
    "$(cat "$out_dir/nodes")" "$(cat "$out_dir/rels")" \
    "$(cat "$out_dir/constraints")" "$(cat "$out_dir/indexes")"
}

assert_state_eq() {
  local expected="$1" actual="$2"
  local f
  for f in nodes rels constraints indexes node_props_sha rel_props_sha; do
    if [[ "$(cat "$expected/$f")" != "$(cat "$actual/$f")" ]]; then
      echo "ERROR: state mismatch in $f: expected $(cat "$expected/$f"), got $(cat "$actual/$f")" >&2
      return 1
    fi
  done
  echo "State verified identical: $(cat "$actual/nodes") nodes, $(cat "$actual/rels") rels, $(cat "$actual/constraints") constraints, $(cat "$actual/indexes") indexes (property checksums match)"
}

assert_no_password_leak() {
  local logfile="$1"
  if grep -qF "$TEST_NEO4J_PASSWORD" "$logfile"; then
    echo "ERROR: password leaked in output log $logfile" >&2
    return 1
  fi
}

run_go_tests() {
  local bolt_port
  bolt_port="$(host_port 7687)"
  log "Running Go Neo4j tests against bolt://127.0.0.1:${bolt_port}"
  ECHOSTATE_REQUIRE_NEO4J=1 \
  NEO4J_URI="bolt://127.0.0.1:${bolt_port}" \
  NEO4J_USER="$TEST_NEO4J_USER" \
  NEO4J_PASSWORD="$TEST_NEO4J_PASSWORD" \
    go test -v -count=1 ./internal/db -run 'Neo4j|Graph'
}

echo "Docker version check:"
docker version --format 'Client: {{.Client.Version}} | Server: {{.Server.Version}}'
docker pull neo4j:5 >/dev/null
docker pull neo4j:2026.11.0 >/dev/null
docker pull neo4j:5.23.0 >/dev/null

docker volume create "$VOLUME" >/dev/null
cat > "$ENV_FILE" <<EOF
NEO4J_USER=${TEST_NEO4J_USER}
NEO4J_PASSWORD=${TEST_NEO4J_PASSWORD}
EOF
chmod 600 "$ENV_FILE"

# ---------------------------------------------------------------------------
# Scenario 1: floating neo4j:5 -> neo4j:2026.11.0, idempotence, rollback
# ---------------------------------------------------------------------------
log "Scenario 1: floating neo4j:5 -> neo4j:2026.11.0"
write_compose "neo4j:5"
docker compose --env-file "$ENV_FILE" -p "$PROJECT" -f "$COMPOSE_FILE" up -d --no-deps neo4j >/dev/null
wait_ready
wait_healthy
seed_graph

PRE_DIR="$WORK_DIR/state-pre"
POST_DIR="$WORK_DIR/state-post"
echo "Pre-upgrade:  $(snapshot_state "$PRE_DIR")"
OLD_VERSION="$(scalar "CALL dbms.components() YIELD name, versions WHERE name STARTS WITH 'Neo4j' RETURN versions[0];")"
echo "Old server version: $OLD_VERSION"

log "Dry-run check (must not stop container or create backups)"
"$UPGRADE_SCRIPT" --dry-run \
  --compose-file "$COMPOSE_FILE" --project "$PROJECT" --container "$CONTAINER" \
  --env-file "$ENV_FILE" --backup-dir "$BACKUP_DIR"
[[ "$(docker inspect -f '{{.State.Running}}' "$CONTAINER")" == "true" ]]
[[ ! -d "$BACKUP_DIR" ]]

log "Running upgrade script"
UPGRADE_LOG="$WORK_DIR/upgrade-1.log"
"$UPGRADE_SCRIPT" \
  --compose-file "$COMPOSE_FILE" --project "$PROJECT" --container "$CONTAINER" \
  --env-file "$ENV_FILE" --backup-dir "$BACKUP_DIR" 2>&1 | tee "$UPGRADE_LOG"
assert_no_password_leak "$UPGRADE_LOG"

wait_ready
wait_healthy
NEW_VERSION="$(scalar "CALL dbms.components() YIELD name, versions WHERE name STARTS WITH 'Neo4j' RETURN versions[0];")"
[[ "$NEW_VERSION" == "2026.11.0" ]] || { echo "ERROR: expected 2026.11.0, got $NEW_VERSION" >&2; exit 1; }
grep -q 'image: neo4j:2026.11.0' "$COMPOSE_FILE"
echo "Post-upgrade: $(snapshot_state "$POST_DIR") (server $NEW_VERSION, healthcheck healthy)"
assert_state_eq "$PRE_DIR" "$POST_DIR"

run_go_tests

log "Idempotence check (second run must be a no-op)"
SECOND_CONTAINER_ID="$(docker inspect -f '{{.Id}}' "$CONTAINER")"
SECOND_LOG="$WORK_DIR/upgrade-2.log"
"$UPGRADE_SCRIPT" \
  --compose-file "$COMPOSE_FILE" --project "$PROJECT" --container "$CONTAINER" \
  --env-file "$ENV_FILE" --backup-dir "$BACKUP_DIR" 2>&1 | tee "$SECOND_LOG"
assert_no_password_leak "$SECOND_LOG"
grep -q 'Nothing to do' "$SECOND_LOG"
[[ "$(docker inspect -f '{{.Id}}' "$CONTAINER")" == "$SECOND_CONTAINER_ID" ]]
[[ "$(find "$BACKUP_DIR" -mindepth 1 -maxdepth 1 -type d | wc -l)" == "1" ]]
echo "Idempotence verified: no container recreation, no new backups."

BACKUP_SNAPSHOT="$(find "$BACKUP_DIR" -mindepth 1 -maxdepth 1 -type d | head -n 1)"
[[ -s "$BACKUP_SNAPSHOT/neo4j-${OLD_VERSION}.dump" ]]
[[ -s "$BACKUP_SNAPSHOT/neo4j-data-${OLD_VERSION}.tar.gz" ]]

log "Rollback test A: restore pre-upgrade .dump into old image (neo4j:${OLD_VERSION})"
DUMP_ROLLBACK_LOG="$WORK_DIR/rollback-dump.log"
"$UPGRADE_SCRIPT" --rollback-dump "$BACKUP_SNAPSHOT" --from-image "neo4j:${OLD_VERSION}" \
  --compose-file "$COMPOSE_FILE" --project "$PROJECT" --container "$CONTAINER" \
  --env-file "$ENV_FILE" --backup-dir "$BACKUP_DIR" 2>&1 | tee "$DUMP_ROLLBACK_LOG"
assert_no_password_leak "$DUMP_ROLLBACK_LOG"
wait_ready
wait_healthy
RESTORED_DUMP_DIR="$WORK_DIR/state-restored-dump"
echo "After dump rollback: $(snapshot_state "$RESTORED_DUMP_DIR") (version $(scalar "CALL dbms.components() YIELD name, versions WHERE name STARTS WITH 'Neo4j' RETURN versions[0];"))"
assert_state_eq "$PRE_DIR" "$RESTORED_DUMP_DIR"

log "Re-upgrade to neo4j:2026.11.0, then rollback test B: full volume tarball restore"
"$UPGRADE_SCRIPT" \
  --compose-file "$COMPOSE_FILE" --project "$PROJECT" --container "$CONTAINER" \
  --env-file "$ENV_FILE" --backup-dir "$BACKUP_DIR" > "$WORK_DIR/upgrade-3.log" 2>&1
assert_no_password_leak "$WORK_DIR/upgrade-3.log"
wait_ready
[[ "$(scalar "CALL dbms.components() YIELD name, versions WHERE name STARTS WITH 'Neo4j' RETURN versions[0];")" == "2026.11.0" ]]

VOL_ROLLBACK_LOG="$WORK_DIR/rollback-volume.log"
"$UPGRADE_SCRIPT" --rollback "$BACKUP_SNAPSHOT" \
  --compose-file "$COMPOSE_FILE" --project "$PROJECT" --container "$CONTAINER" \
  --env-file "$ENV_FILE" --backup-dir "$BACKUP_DIR" 2>&1 | tee "$VOL_ROLLBACK_LOG"
assert_no_password_leak "$VOL_ROLLBACK_LOG"
wait_ready
wait_healthy
RESTORED_VOL_DIR="$WORK_DIR/state-restored-vol"
echo "After volume rollback: $(snapshot_state "$RESTORED_VOL_DIR") (version $(scalar "CALL dbms.components() YIELD name, versions WHERE name STARTS WITH 'Neo4j' RETURN versions[0];"))"
assert_state_eq "$PRE_DIR" "$RESTORED_VOL_DIR"

reset_volume() {
  docker compose --env-file "$ENV_FILE" -p "$PROJECT" -f "$COMPOSE_FILE" down >/dev/null 2>&1 || true
  docker rm -f "$CONTAINER" >/dev/null 2>&1 || true
  docker volume rm -f "$VOLUME" >/dev/null 2>&1 || true
  docker volume create "$VOLUME" >/dev/null
}

reset_volume

# ---------------------------------------------------------------------------
# Scenario 2: pre-5.26 (5.23.0) -> 5.26.35 LTS checkpoint -> 2026.11.0
# ---------------------------------------------------------------------------
log "Scenario 2: neo4j:5.23.0 -> neo4j:5.26.35 (LTS hop) -> neo4j:2026.11.0"
write_compose "neo4j:5.23.0"
docker compose --env-file "$ENV_FILE" -p "$PROJECT" -f "$COMPOSE_FILE" up -d --no-deps neo4j >/dev/null
wait_ready
cy >/dev/null <<'CYPHER'
CREATE CONSTRAINT target_id_unique IF NOT EXISTS FOR (t:Target) REQUIRE t.id IS UNIQUE;
CREATE (:Target {id: '33333333-3333-3333-3333-333333333333', host: 'hop.example.com', created_at: 1735689600});
CYPHER

HOP_PRE="$WORK_DIR/state-hop-pre"
HOP_POST="$WORK_DIR/state-hop-post"
echo "Pre-hop (5.23.0): $(snapshot_state "$HOP_PRE")"
HOP_LOG="$WORK_DIR/upgrade-hop.log"
"$UPGRADE_SCRIPT" \
  --compose-file "$COMPOSE_FILE" --project "$PROJECT" --container "$CONTAINER" \
  --env-file "$ENV_FILE" --backup-dir "$BACKUP_DIR" 2>&1 | tee "$HOP_LOG"
assert_no_password_leak "$HOP_LOG"
grep -q '5.26.35 (5.26 LTS checkpoint)' "$HOP_LOG"
wait_ready
wait_healthy
[[ "$(scalar "CALL dbms.components() YIELD name, versions WHERE name STARTS WITH 'Neo4j' RETURN versions[0];")" == "2026.11.0" ]]
echo "Post-hop:         $(snapshot_state "$HOP_POST")"
assert_state_eq "$HOP_PRE" "$HOP_POST"

# ---------------------------------------------------------------------------
# Scenario 3: standalone (--no-compose-edit) + --to-block store format migration
# ---------------------------------------------------------------------------
log "Scenario 3: standalone container + --to-block store migration on 2026.11.0"
reset_volume
docker run -d --name "$CONTAINER" \
  -e "NEO4J_AUTH=${TEST_NEO4J_USER}/${TEST_NEO4J_PASSWORD}" \
  -p "127.0.0.1::7687" -p "127.0.0.1::7474" \
  -v "$VOLUME:/data" \
  neo4j:5.26.35 >/dev/null
wait_ready
cy >/dev/null <<'CYPHER'
CREATE CONSTRAINT target_id_unique IF NOT EXISTS FOR (t:Target) REQUIRE t.id IS UNIQUE;
CREATE INDEX target_host_idx IF NOT EXISTS FOR (t:Target) ON (t.host);
CREATE (:Target {id: '44444444-4444-4444-4444-444444444444', host: 'block.example.com', created_at: 1735689600});
CYPHER

BLK_PRE="$WORK_DIR/state-block-pre"
BLK_POST="$WORK_DIR/state-block-post"
echo "Pre-block (5.26.35 aligned): $(snapshot_state "$BLK_PRE")"
BLK_LOG="$WORK_DIR/upgrade-block.log"
"$UPGRADE_SCRIPT" --no-compose-edit --to-block \
  --container "$CONTAINER" --volume "$VOLUME" \
  --env-file "$ENV_FILE" --backup-dir "$BACKUP_DIR" 2>&1 | tee "$BLK_LOG"
assert_no_password_leak "$BLK_LOG"
wait_ready
echo "Post-block (2026.11.0):      $(snapshot_state "$BLK_POST")"
[[ "$(scalar "SHOW DATABASES YIELD name, store WHERE name = 'neo4j' RETURN store;")" == *block* ]]
for f in nodes rels constraints indexes; do
  [[ "$(cat "$BLK_PRE/$f")" == "$(cat "$BLK_POST/$f")" ]] || { echo "ERROR: block migration changed $f" >&2; exit 1; }
done
HOST_PROP="$(scalar "MATCH (t:Target {id: '44444444-4444-4444-4444-444444444444'}) RETURN t.host;")"
[[ "$HOST_PROP" == "block.example.com" ]]
run_go_tests
echo "Block store format migration verified (counts, constraints, indexes, and sample properties intact)."

log "ALL NEO4J UPGRADE TESTS PASSED"

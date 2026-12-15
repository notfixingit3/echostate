# Deploying EchoState

Guide for running EchoState in production-like environments. For local development see [README.md](README.md) and [CONTRIBUTING.md](CONTRIBUTING.md).

---

## Release checklist

Before tagging a release (beta or `v1.0.0`):

1. Bump `VERSION` and run `./scripts/sync-version.sh`.
2. Update `CHANGELOG.md` and `TODO.md`.
3. Run the full test suite locally:

   ```bash
   go test $(go list ./... | grep -v '/frontend/')
   cd frontend && npm run typecheck && npm run build
   cd frontend && npm run test:e2e
   ```

4. Promote `dev` → `main` when shipping stable `:main` images.
5. Tag with a `v` prefix and push the tag to trigger GHCR binaries/images.

E2E reuses your local Compose stack and **does not** run `docker compose down -v` against the default project (dev data is preserved). CI uses an isolated `echostate-e2e` compose project with fresh volumes.

---

## Quick production start

```bash
cp .env.example .env
# Edit .env — see Required secrets below

docker compose -f docker-compose.yml -f docker-compose.prod.yml pull
docker compose -f docker-compose.yml -f docker-compose.prod.yml up -d

docker compose run --rm api auth bootstrap-admin --name "Admin"
```

Open the UI, enter the enrollment code at `/login`, and register a passkey.

Pin a specific release instead of `:main`:

```bash
ECHOSTATE_API_IMAGE=ghcr.io/notfixingit3/echostate:0.0.1
ECHOSTATE_FRONTEND_IMAGE=ghcr.io/notfixingit3/echostate-frontend:0.0.1
```

Set both images to the **same** version tag.

---

## Required secrets

| Variable | Purpose |
| -------- | ------- |
| `ECHOSTATE_ENV` | Set to `production` (enables Gin release mode and `Secure` session cookies). |
| `ECHOSTATE_AUTH_PEPPER` | HMAC pepper for enrollment-code and session hashing. Generate a long random string. |
| `ECHOSTATE_BREAK_GLASS_SECRET` | Secret for `auth issue-admin-code` recovery CLI. |
| `FRONTEND_URL` | Public HTTPS origin of the UI (WebAuthn RP ID/origin must match). |
| `POSTGRES_PASSWORD` | Strong database password (change from compose defaults). |
| `NEO4J_PASSWORD` | Strong Neo4j password if graph sync is enabled. |

Optional but recommended:

- Reverse proxy TLS termination (nginx, Caddy, Traefik).
- Unique `ECHOSTATE_API_KEY` only for automation before passkeys exist — remove after bootstrap.

---

## TLS and reverse proxy

EchoState expects:

- Browser → **HTTPS** → reverse proxy → frontend (`:3001`) and API (`:8080`).
- `FRONTEND_URL` set to the public origin (e.g. `https://echostate.example.com`).
- API `TrustedProxies` includes common private CIDRs (see `main.go`); extend if your proxy uses other ranges.

The frontend nginx image proxies `/api` to the API service inside Compose. External proxies can either:

- Expose only the frontend port and let it proxy `/api`, or
- Route `/api` directly to the API container (set `NEXT_PUBLIC_API_URL` at frontend build time if the API is on a separate host).

---

## Authentication hardening

- **Bootstrap before exposure** — Do not expose the stack to the internet until `auth bootstrap-admin` has run and a passkey is registered.
- **Pre-bootstrap behavior** — With zero users, write endpoints accept an optional legacy API key; reads are open. This matches early betas and is unsafe on a public URL.
- **Recovery** — Store `ECHOSTATE_BREAK_GLASS_SECRET` offline; use `docker compose run --rm api auth issue-admin-code` if admins lose passkeys.
- **Session cookies** — `HttpOnly`, `SameSite=Lax`, `Secure` when `ECHOSTATE_ENV=production`.

---

## Backup and restore

### PostgreSQL volume

Back up the `postgres_data` Docker volume on a schedule (e.g. `pg_dump` from the `db` container).

### Application export (admin)

```bash
curl -b echostate_session=... \
  "https://echostate.example.com/api/export?include_blobs=true&include_config=false" \
  -o echostate-export.json
```

Restore via `POST /api/import` (admin) from **Admin → Data** or the API. See `internal/export` for conflict options.

### Neo4j

If graph views matter, back up the `neo4j_data` volume before every upgrade (`./scripts/neo4j-upgrade.sh` does this automatically), or plan to rebuild the graph from PostgreSQL snapshots after restore (`rebuild_graph` on import, **Admin → Data → Import → Rebuild Neo4j graph after import**).

---

## Upgrades

1. Back up Postgres (and Neo4j if used).
2. Pin new image tags in `.env` or pull `:main` / a semver tag.
3. `docker compose pull && docker compose up -d` — migrations run automatically on API boot (`db.Migrate()`).
4. Smoke-test: `/health`, sign-in, one scan, one report download.

Test the upgrade path in staging before production (`beta.N` → `beta.N+1` or `1.0.0`).

### Neo4j 5 to 2026.x upgrade

EchoState pins Neo4j Community Edition to **`neo4j:2026.11.0`** (multi-arch digest `sha256:c105b85158dc45022ad53f976d59feb00502d128292f1b75fe61aaa13b4847a2`, released 2026-12-10). Earlier Compose files used the floating `neo4j:5` tag. **Do not run `docker compose up -d neo4j` on an existing `neo4j_data` volume without upgrading first** — Neo4j does not support downgrades once a newer server has opened the store.

#### Why `neo4j:2026.11.0`

- Exact three-part calendar-versioned tag (not floating `2026` or `2026.11`).
- Latest 2026.x release at the time of the upgrade: fixes CVE-2026-119078, CVE-2026-89407, CVE-2026-89425, CVE-2026-91776, and CVE-2026-91777, plus transaction-log rotation disk overhead, index deletion, and uniqueness-constraint race fixes.
- Contributes the `block` store format to Community Edition (default for *new* databases in 2026.11+). Existing `aligned` databases from Neo4j 5 continue to work unchanged; no store-format rewrite is required.

#### Upgrade path and compatibility (verified against official Neo4j docs)

- **LTS checkpoints are mandatory:** Neo4j requires passing through each LTS checkpoint. Versions older than **5.26 LTS** (`neo4j:5` pulled before 5.26) must upgrade to **5.26 LTS** (`neo4j:5.26.35`) first, then to 2026.x. `scripts/neo4j-upgrade.sh` performs this hop automatically when needed. Direct `5.26 LTS → 2026.11.0` is supported (standalone servers require downtime).
- **Store format:** There are no store-format changes between 4.4 and 2025–2026. Minor store-format updates run automatically on startup; older 5.x formats (e.g. `aligned-1.0`, `standard`) are migrated with `neo4j-admin database migrate` during the 5.26 LTS step. `standard` and `high_limit` were deprecated in 5.23 and will stop starting **after** the 2026 LTS release. Optional `--to-block` migrates to `block` on 2026.11+ (changes internal element IDs; one-way without backup restore).
- **Cypher:** Neo4j 2026.02+ sets `db.query.default_language=CYPHER_25` in `neo4j.conf`, and 2026.11 runs Cypher 25 by default (`SHOW SETTINGS` reports `db.query.default_language=CYPHER_25`). EchoState's Cypher (`internal/db/neo4j*.go`) uses no syntax removed in Cypher 25 and is covered by live Go integration tests (`internal/db/neo4j_live_test.go`). Note: 2026.11 no longer accepts `db.query.default_language` via `NEO4J_*` environment variables — strict config validation aborts startup ("No declared setting with name: db_query_default_language"), so the Compose service does not set it.
- **Go driver / Bolt:** `github.com/neo4j/neo4j-go-driver/v5` **v5.28.4** is officially supported for Neo4j 4.4.x, 5.x, 2025.x, and 2026.x. `bolt://neo4j:7687` and basic auth (`NEO4J_AUTH`) are unchanged.
- **Config / env vars:** Removed or renamed 2025.01 settings are mostly Enterprise clustering/discovery v1 options (`server.discovery.*`, `dbms.cluster.discovery.*`, `server.groups`, `server.max_databases` → `dbms.max_databases`, etc.). The script scans the existing container's `NEO4J_*` environment and refuses to proceed if removed settings are present. Native auth is unchanged; the minimum password length stays 8 in 2026.11.0 (16 only takes effect after the 2026 LTS release, and existing users are unaffected).
- **Docker image:** Base image changed from `debian:bullseye-slim` to `debian:trixie-slim` (2026.01+) with bundled **OpenJDK 25** (Java 17 was dropped in 2025.01). Volumes (`/data`, `/logs`), the `neo4j` runtime user (`7474`), `tini` entrypoint, and `/usr/bin/wget` are unchanged (`curl` is not installed). The Compose healthcheck runs `cypher-shell` over Bolt with the container's `NEO4J_AUTH` credentials, which proves Bolt + auth readiness for the API's `service_healthy` dependency on both fresh and upgraded volumes; `scripts/test-neo4j-upgrade.sh` uses the same check.
- **APOC / plugins / Browser:** EchoState uses no APOC or custom plugins. APOC Core 2026.11.0 is bundled in `/var/lib/neo4j/labs`. The legacy Neo4j Browser was removed in 2026.11.0; the current Browser remains available on port `7474`.

#### Running the upgrade

```bash
# 1. Make sure NEO4J_USER and NEO4J_PASSWORD are set in the environment or .env
#    (the script never prints passwords or tokens).

# 2. Preview the detected versions and planned steps (no changes made):
./scripts/neo4j-upgrade.sh --dry-run

# 3. Run the backup + migration + verification:
./scripts/neo4j-upgrade.sh

# Optional: also rewrite the database to the block store format (2026.11+):
# ./scripts/neo4j-upgrade.sh --to-block
```

What the script does:

1. Detects the running/configured Neo4j image and version. If the container is already on `neo4j:2026.11.0`, it exits as a no-op (safe to re-run).
2. Pulls `neo4j:2026.11.0` (and `neo4j:5.26.35` if an LTS hop is required) and checks free disk space (at least 2× `/data`).
3. Records pre-upgrade node, relationship, constraint, and index counts.
4. Stops Neo4j gracefully, then creates `backups/neo4j/<UTC-timestamp>-<old-version>/` (`0700`) containing:
   - `neo4j-<old-version>.dump` — offline `neo4j-admin database dump neo4j`
   - `neo4j-data-<old-version>.tar.gz` — full `/data` volume tarball (includes `system` DB, users/auth, and transaction logs)
   - `metadata.env` and `ROLLBACK.txt`
   If either backup is missing, empty, or corrupt, the script **refuses to continue**.
5. Runs the 5.26 LTS hop if needed, optionally migrates to `block`, pins `neo4j:2026.11.0` in `docker-compose.yml` (backing up the old file as `docker-compose.yml.bak`), starts the new container, waits for the healthcheck and Bolt auth, and verifies counts match.

See every flag with `./scripts/neo4j-upgrade.sh --help`. For non-Compose setups, pass `--no-compose-edit --container <name> --volume <volume>`.

#### Rollback (reversibility)

**Neo4j does not support in-place downgrades.** Starting 2026.11.0 (or running `--to-block`) modifies on-disk metadata so older binaries cannot open the upgraded store; restoring a pre-upgrade backup is the only supported rollback.

```bash
# Full volume restore (recommended: restores graph, system DB, users, and config):
./scripts/neo4j-upgrade.sh --rollback backups/neo4j/<timestamp>-<old-version>

# Dump-only restore into the previous image (also updates docker-compose.yml):
./scripts/neo4j-upgrade.sh --rollback-dump backups/neo4j/<timestamp>-<old-version> \
  --from-image neo4j:5.26.35
```

Dump-only rollback deletes the upgraded `neo4j` and `system` store/transaction-log directories before running `neo4j-admin database load` (newer transaction-log versions cannot be read by older binaries), while preserving `/data/dbms/auth.ini` so existing credentials continue to work. Prefer the full volume restore if you need the exact pre-upgrade `system` database.

**Fallback without a backup:** if you do not need to preserve custom graph-only edits, you can start with an empty `neo4j_data` volume on `neo4j:2026.11.0` and rebuild the graph from PostgreSQL snapshots via **Admin → Data → Import** with `rebuild_graph` ("Rebuild Neo4j graph after import"). Export a bundle first (**Admin → Data → Export**) if Postgres itself is also being restored.

#### Repeatable container test

```bash
./scripts/test-neo4j-upgrade.sh
```

Uses only uniquely named throwaway containers, volumes, and random localhost ports (cleans up on exit). It verifies `neo4j:5 → 2026.11.0`, `5.23.0 → 5.26.35 → 2026.11.0`, `--to-block`, backup/restore (both modes), idempotence, password non-disclosure, healthchecks, and the Go Neo4j integration tests.

---

## Resource sizing (starting point)

| Service | Notes |
| ------- | ----- |
| **API** | 1 CPU, 512MB–1GB; scales with scan concurrency in Settings. |
| **browserless** | 1–2 CPU, 1–2GB; one Chrome session per concurrent web/screenshot gatherer. |
| **PostgreSQL** | 1GB+ RAM; grows with snapshot `raw_data` and PDF bytea. |
| **Neo4j** | 1–2GB heap for medium graphs; optional. |
| **Frontend** | Static nginx — minimal CPU/RAM. |

Enable retention (Settings → keep-N per target) to cap snapshot growth.

---

## Observability

EchoState now ships structured logging, request IDs, Prometheus metrics, and OpenTelemetry distributed tracing. All telemetry is opt-in and can be disabled for minimal deployments.

### Logging

The API writes structured JSON logs to stdout via Go's standard `log/slog`. Every request gets a unique `request_id` (via `gin-contrib/requestid`) and the current trace context is attached when tracing is enabled.

| Variable | Default | Description |
| -------- | ------- | ----------- |
| `ECHOSTATE_LOG_LEVEL` | `info` | One of `debug`, `info`, `warn`, `error`. |
| `ECHOSTATE_LOG_FORMAT` | `text` (`json` in prod) | `json` for machine-readable logs, `text` for human-friendly dev output. |

Log level can also be changed at runtime in **Admin → System → Log level** without restarting the API.

### Metrics

Prometheus metrics are exposed on a **separate internal port** (default `9090`, configurable via `ECHOSTATE_METRICS_PORT`). The `/metrics` endpoint is not registered on the public API router and should not be exposed to the internet.

**Restricting metrics in production:**

- Bind the metrics port to `127.0.0.1` in your reverse proxy or Compose config. The local observability overlay does this automatically.
- Use host firewall rules to block external access to the metrics port.
- If you use an external metrics scraper, place it inside the same private network.

Metrics collected: HTTP request counts and latency histograms (by method, path template, and status), worker job outcomes (scan, report, enrichment, pWhois) with queue depth and wait-time histograms, plus Go runtime and process collectors.

### Local observability overlay

For development and staging, a Docker Compose overlay provides Prometheus and Jaeger alongside the base stack:

```bash
docker compose -f docker-compose.yml \
               -f docker-compose.observability.yml \
               up -d
```

This adds:

| Service | Host port | Purpose |
| ------- | --------- | ------- |
| Prometheus | `9091` | Scrapes `api:9090` every 15s. UI at http://localhost:9091. |
| Jaeger | `16686` | Distributed tracing UI at http://localhost:16686. |
| Jaeger OTLP gRPC | `4317` | OTLP/gRPC ingest endpoint for the API tracer provider. |

Port `9091` is used for Prometheus (not `9090`) to avoid conflict with the API metrics port.

### Distributed tracing (OpenTelemetry)

When `OTEL_EXPORTER_OTLP_ENDPOINT` is set, the API configures an OTLP/gRPC exporter and propagates W3C `traceparent` headers across scan jobs and report workers. If the endpoint is empty (the default), tracing is a zero-overhead no-op.

| Variable | Default | Description |
| -------- | ------- | ----------- |
| `OTEL_EXPORTER_OTLP_ENDPOINT` | _(empty)_ | OTLP/gRPC collector address (e.g. `http://jaeger:4317`). |
| `OTEL_TRACES_SAMPLER` | `parentbased_traceidratio` | Sampler type. `always_on` or `always_off` also accepted. |
| `OTEL_TRACES_SAMPLER_ARG` | `0.1` (prod) / `1.0` (dev) | Sampling rate as a float. 1.0 = 100%, 0.1 = 10%. |

**Default sampling:** in development (`ECHOSTATE_ENV=development`) the sampler arg defaults to `1.0` so every trace is captured. In production the default is `0.1` to keep overhead low while preserving a representative sample.

Trace context propagates to async workers via `traceparent` columns on `scan_jobs` and `reports`. When a worker picks up a queued job, it reads the traceparent, reconstructs the span context, and continues the trace.

**Jaeger setup (local):** set `OTEL_EXPORTER_OTLP_ENDPOINT=http://jaeger:4317` in `.env` and use the observability overlay. Traces appear at http://localhost:16686.

### Health and readiness

| Endpoint | Purpose | Dependencies checked |
| -------- | ------- | -------------------- |
| `GET /health` | **Liveness** — is the process alive? | None (always returns 200 if the server is running). |
| `GET /ready` | **Readiness** — is the service healthy? | Postgres (required), Neo4j and browserless Chrome (optional). |

Use `/health` for your orchestrator's liveness probe. Use `/ready` for readiness checks and load-balancer health checks. The Docker Compose healthcheck now uses `/ready` so `depends_on` waits for database connectivity before marking the API as healthy.

---

## Security

See [SECURITY.md](SECURITY.md) for vulnerability reporting.

Third-party licenses and external API cost models: [THIRD_PARTY.md](THIRD_PARTY.md).
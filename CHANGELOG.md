# Changelog

All notable changes to this project are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Security

- Resolved HIGH/CRITICAL findings from the new CVE scan: Go toolchain 1.26.1 → 1.26.12 (`go.mod`, Docker builder `golang:1.26.12-alpine`), `gobwas/ws` 1.4.0 → 1.5.0, OpenTelemetry OTLP trace exporters 1.44.0 → 1.45.0, `apk upgrade` in all Alpine runtime stages (backend and nginx), and frontend dependency updates (Next.js 16.2.6 → 16.5.3 plus refreshed transitive packages in `package-lock.json`).

### Added

- **CVE scanning workflow** (`.github/workflows/security.yml`) — pinned Trivy (filesystem and backend/frontend images) and `govulncheck` on PRs and pushes to `dev`, plus weekly on Mondays.
- **Structured JSON logging** with Go's standard `log/slog` — configurable log level and format (`text`/`json`), runtime log-level changes via Admin → System.
- **Request IDs** via `gin-contrib/requestid` — every HTTP request gets a unique request ID attached to the response header and context logger.
- **Prometheus metrics** on a separate internal port (default `9090`, configurable via `ECHOSTATE_METRICS_PORT`) — HTTP request counts and latency histograms, worker job outcomes (scan, report, enrichment, pWhois), queue depth, and wait-time histograms.
- **OpenTelemetry distributed tracing** with OTLP/gRPC exporter — configurable sampler (default 1.0 in dev, 0.1 in production), W3C `traceparent` propagation across async scan/report workers, and `otelpgx` database tracing.
- **Worker trace propagation** via `traceparent` columns on `scan_jobs` and `reports` — workers reconstruct span context when picking up queued jobs.
- **Health and readiness endpoints** — `GET /health` (liveness, no dependency checks) and `GET /ready` (readiness, requires Postgres, optional Neo4j/browserless).
- **Docker Compose observability overlay** (`docker-compose.observability.yml`) — adds Prometheus (port 9091) and Jaeger all-in-one (UI on 16686, OTLP gRPC on 4317) for local development.
- **Neo4j live integration test** (`internal/db/neo4j_live_test.go`, skips when Neo4j is unreachable unless `ECHOSTATE_REQUIRE_NEO4J=1`) and **container upgrade test** (`scripts/test-neo4j-upgrade.sh`).

### Changed

- **Neo4j pinned to `neo4j:2026.11.0`** (was floating `neo4j:5`), with configurable `NEO4J_IMAGE`. Supersedes Dependabot #14. The Compose healthcheck runs `cypher-shell` over Bolt (fresh and upgraded volumes), and the previously documented `NEO4J_DEFAULT_LANGUAGE` toggle was dropped: Neo4j 2026.11 rejects `db.query.default_language` via `NEO4J_*` env vars under strict config validation, and Cypher 25 is already the default.
- Updated WebAuthn to 0.18.2, OpenTelemetry Trace to 1.48.0 and OTLP protobuf definitions to 1.11.1, with the transitive Go module updates they require (OpenTelemetry otel 1.48 and sdk 1.46, gRPC 1.84, x/crypto, x/net and others) and a refreshed go.sum.
- Updated React and React DOM to 19.3.1, their TypeScript definitions to 19.3.0 and Recharts to 3.11.3.
- Switched the backend runtime to Alpine 3.25 and frontend builds to Node.js 25. CI reads the Go version from `go.mod` and the Docker builder uses Go 1.26.1 (since bumped to 1.26.12, see Security).
- Updated GitHub Actions for checkout, Go setup, Node.js setup and Docker build/push to v7, and Buildx setup to v4.

### Upgrade notes

- **Existing Neo4j data (`neo4j_data` volume):** Neo4j does not support in-place downgrades. Before recreating the Neo4j container on `neo4j:2026.11.0`, run `./scripts/neo4j-upgrade.sh --dry-run` and then `./scripts/neo4j-upgrade.sh`. The script automatically passes pre-5.26 data through `neo4j:5.26.35` (LTS checkpoint), takes a verified offline `neo4j-admin database dump` plus a full `/data` volume tarball into `backups/neo4j/`, migrates, and verifies counts and health. Roll back with `./scripts/neo4j-upgrade.sh --rollback <backup-dir>`. As a fallback, the graph can be rebuilt from Postgres via `rebuild_graph` on import. See [DEPLOY.md](DEPLOY.md#neo4j-5-to-2026x-upgrade).

## [0.0.2-dev.0] - 2026-06-19

Development kickoff for the 0.0.2 cycle (post-stable 0.0.1).

## [0.0.1] - 2026-06-19

First stable release. Includes all beta.50 features plus security hardening and post-beta fixes.

### Added

- **Configurable timeouts** — Admin **Server settings → System** exposes scan HTTP timeout, enrichment HTTP timeout, and Wayback timeout for slow networks.

### Changed

- **Traceroute** — External vantage (HackerTarget) is skipped; local path only (API returns 404).
- **Enrollment security** — Per-IP failed-attempt tracking, stricter rate limit on `POST /api/auth/enroll/verify`, and production startup requires `ECHOSTATE_AUTH_PEPPER`.
- **Enrichment errors** — API failures are redacted before storage (no raw URLs or API keys in snapshot JSON).

### Fixed

- **PDF reports** — Long snapshot-change lines no longer clip in tables; timeout and upstream errors show friendly messages without raw Wayback URLs.
- **Settings save** — Masked VirusTotal API key is preserved when saving other settings (same as other integration secrets).
- **Shodan key leak** — Shodan and other enrichment provider errors no longer persist request URLs containing API keys.

## [0.0.1-beta.50] - 2026-06-19

### Changed

- **PDF reports** — Larger cover logo, teal section headers, security findings table with severity colors, styled traceroute and JS asset tables (clickable URLs), color-coded scores and risks (mail grade, cert expiry, hijack risk, DNSSEC), TOC with page numbers, and PDF bookmarks for section navigation.

## [0.0.1-beta.49] - 2026-06-19

### Added

- **Audit log filters** — Action-type dropdown and expandable rows (user agent, full detail JSON, event IDs).
- **SEO basics** — `/robots.txt` and `/sitemap.xml` (home page only); `metadataBase` from `NEXT_PUBLIC_SITE_URL`.

### Changed

- **Audit pagination** — Compact page control with ellipses instead of listing every page number.

## [0.0.1-beta.48] - 2026-06-19

### Added

- **Audit log IP context** — Client IP is resolved from proxy headers when needed; public IPs are enriched via pWhois (ASN, org, location, prefix) and shown in the admin audit table.

## [0.0.1-beta.47] - 2026-06-19

### Added

- **Intel glossary tooltips** — Plain-language ? help on jargon fields (JARM, JA3S, MMH3, BGP, CT, etc.) in summary cards, detail panels, graph inspector, and home page features.
- **Snapshot context help** — Tooltips on snapshot metadata, PDF report options, intelligence summary heading, intel tab names, and the Changes diff tab.

## [0.0.1-beta.46] - 2026-06-19

### Changed

- **Home page** — Two-column layout puts the scan form above the fold; tighter spacing, no duplicate hero logo, and compact feature list instead of three cards.

## [0.0.1-beta.45] - 2026-06-19

### Added

- **Add target** — Create a target from the Targets page without running a scan (`POST /api/targets`, scanner+).
- **Account menu** — Profile and Sign out combined in a dropdown on the signed-in user's display name.

### Changed

- **Top navigation** — Admins see a single **Server settings** link (replaces duplicate Admin/Settings entries).

## [0.0.1-beta.44] - 2026-06-19

### Added

- **Audit log** — `audit_events` table, admin `GET /api/audit`, and **Admin → Audit log** UI for sign-ins, deletes, settings, import/export, and user management.
- **Audit retention** — `audit_retention_days` in System Settings (0 = keep forever; default 90). Hourly purge plus immediate purge on settings save.

### Fixed

- **Targets table** — Fixed layout prevents horizontal scrolling; long host, ASN, and date values truncate with hover titles.
- **E2E smoke** — Footer version assertion accepts stable `v0.0.1` and prerelease `v0.0.1-beta.N`.

## [0.0.1-beta.43] - 2026-06-19

### Fixed

- **E2E delete tests** — Playwright accepts the themed confirm dialog (`data-testid` hooks) instead of the removed browser `confirm()` popup.

## [0.0.1-beta.42] - 2026-06-19

### Added

- **Themed confirm dialogs** — Delete and other destructive actions use in-app alert dialogs instead of the browser `confirm()` popup.

### Fixed

- **Page edge clipping** — Container horizontal padding, table spacing, and chart/tab layout no longer clip text against the left screen edge.

## [0.0.1-beta.41] - 2026-06-19

### Added

- **Scan target validation** — Hostnames must include a domain suffix (e.g. `example.com`); bare labels like `ipmcom` are rejected client- and server-side before enqueue.
- **Cancel scan** — Cancel button on the scan form and `DELETE /api/scans/:id` for pending/running jobs.
- **Delete target** — Admin trash action on the targets list; removes snapshots, reports, and related scan jobs.

### Fixed

- **Recovery passkeys** — Recovery codes now route straight to passkey registration and revoke other registered passkeys when the new one is created (one active device set after break-glass recovery).
- **E2E data safety** — Playwright no longer runs `docker compose down -v` on the default dev project; CI uses isolated `echostate-e2e` volumes.
- **E2E auth setup** — Login helper waits for hydration before choosing enrollment-code vs passkey step (fixes CI flake on `login-use-code-button`).

## [0.0.1-beta.40] - 2026-06-19

### Added

- **PWA icons** — Dedicated maskable launcher icons (192/512) and refreshed Apple touch icon; `scripts/generate-pwa-icons.py` regenerates from `assets/logo.png`.
- **Bulk delete** — Multi-select with select-all on snapshot and report list pages; bulk action bar with confirm (admin / scanner+).
- **E2E suite** — Playwright auth setup (virtual WebAuthn), smoke/auth/delete/report specs, and CI job against Docker Compose.
- **DEPLOY.md** — Production checklist, secrets, TLS, backup/restore, and upgrade notes.

### Changed

- **Login page** — `data-testid` hooks for enrollment and passkey registration (E2E).

## [0.0.1-beta.39] - 2026-06-19

### Added

- **Navigation** — Profile and server Settings links in the top menu (Settings is admin-only, `/admin/system`).
- **Snapshots & reports** — Delete actions on list pages (snapshots: admin; reports: authenticated scanner+).
- **Traceroute privacy** — Local scanner paths redact private LAN hops and the first public ISP hop by default (admin setting under Scan Performance).
- **PWA / mobile** — Web app manifest, installable standalone mode, service worker shell caching, safe-area layout, and 192/512 icons.

### Changed

- **PDF reports** — Table of contents page, cleaner cover logo, GitHub project URL (replaces echostate.io). Raw WHOIS dump omitted (structured WHOIS/RDAP fields retained).
- **Report downloads** — Filename uses target host and date (`echostate-example.com-2026-06-18.pdf`) instead of the report UUID.
- **Snapshot intel layout** — Overview/summary grids no longer stretch short cards to row height; ASN/BGP uses structured routing/PeeringDB sections instead of a tall JSON block.
- **Documentation** — README, TODO, and appmap synced with nav, delete APIs, traceroute privacy, PWA, and P6 backlog.

### Fixed

- **API multi-arch Docker** — CI cross-compiles linux/amd64 and linux/arm64 on the native runner, then packages per-arch binaries (avoids slow QEMU Go builds).

## [0.0.1-beta.38] - 2026-06-18

### Changed

- **Node.js 24** — CI, frontend Docker builds, and local dev require Node 24 LTS (replaces Node 22).

### Fixed

- **Frontend multi-arch Docker** — CI builds the static export on the native runner, then packages `dist/` into nginx (avoids QEMU `Illegal instruction` during `npm ci` on emulated linux/arm64).

## [0.0.1-beta.37] - 2026-06-18

### Added

- **THIRD_PARTY.md** — Direct Go/npm dependency licenses, Docker image terms, and external API cost models (free vs paid enrichment).

### Fixed

- **Missing Checkbox UI component** — Restores `npm run typecheck` / snapshot report “wait for enrichment” control.
- **Version drift** — `frontend/package.json`, `.env.example`, and README health example synced to current `VERSION`.

## [0.0.1-beta.36] - 2026-06-18

### Added

- **P5 diff rules** — `change_details` for CAA, DNSSEC, MTA-STS, TLS-RPT, BIMI, security.txt contacts, redirect chains, HSTS preload, cookie names, security headers, CT certificates, and TLS version/OCSP changes.
- **Mail & DNS security alert preset** — Default alert rule and Settings UI preset for mail/DNS/security change types.
- **Neo4j intel sync** — Security contacts, CAA, MTA-STS, DNSSEC, BIMI, and Wayback URL nodes/edges on snapshot sync.
- **PDF enrichment polish** — Human-readable Shodan/Censys summaries with port lists, vuln IDs, favicon/JARM match hosts (not raw map dumps).

### Changed

- **Webhooks** — Structured payloads now include the expanded change type catalog; alert-rule filters document new types in help copy.
- **E2E report spec** — Asserts generated PDF exceeds minimum size after full intel sections ship.

## [0.0.1-beta.35] - 2026-06-18

### Added

- **CT certificate metadata** — crt.sh issuances parsed into `ct.certificates` (issuer, serial, validity, SANs).
- **DNSSEC status** — DNSKEY/DS lookups with EDNS0 DO bit; `dns.DNSSEC` summary on DNS tab.
- **TLS hardening** — Negotiated `tls_version`, `negotiated_cipher`, leaf `serial`, and `ocsp_stapled` on TLS gatherer.
- **HSTS preload check** — hstspreload.org lookup when `Strict-Transport-Security` is present.
- **Cookie name fingerprint** — `web.cookie_names` from document load and Set-Cookie headers (names only).

### Changed

- **Intel UI + PDF** — Summary cards and report sections for TLS version, DNSSEC, CT certs, HSTS preload, and cookies.

## [0.0.1-beta.34] - 2026-06-18

### Added

- **Shodan host lookup** — Enrichment worker queries resolved IP host profile (ports, org, vulns) in addition to favicon-hash search.
- **Censys host lookup** — IP host profile via Censys API v2, plus existing JARM correlation.
- **Wayback/CDX URLs** — Passive Internet Archive URL history for domain targets (no API key).
- **VirusTotal passive DNS** — Optional `virustotal_api_key` in Settings for domain resolution history.
- **Enrichment status** — Snapshots mark `enrichment.status: pending` until async worker completes.
- **Enrichment diffs** — `change_details` and webhooks when Shodan/Censys/HIBP/RiskIQ/Wayback/VT results change.
- **Report wait option** — `wait_for_enrichment` on report creation; PDF footnote when enrichment still pending.

### Changed

- **Intel UI + PDF** — Enrichment summary cards, pending badge with auto-refresh, human-readable PDF enrichment sections.

## [0.0.1-beta.33] - 2026-06-18

### Added

- **humans.txt / ads.txt / app-ads.txt** — Crawl gatherer fetches optional text files; crawl tab + PDF sections.
- **BIMI DNS** — `default._bimi` TXT lookup; included in mail posture grade.
- **PTR records** — Reverse DNS when scan target is a raw IP address.
- **Expanded DKIM selectors** — 15 built-in selectors plus optional `dkim_selectors` in Settings.
- **Storage from rendered HTML** — Bucket and provider-hint detection on Chrome-captured page HTML, merged into storage intel.
- **Meta / OG tags** — `description`, `generator`, `canonical`, and `og:*` from rendered page scrape.
- **RDAP WHOIS fallback** — RDAP enrichment when classic WHOIS is thin; registrant/abuse emails for HIBP.
- **CDN / mail provider labels** — `INFRA_LABELS` summarizes CNAME CDN and MX-hosted email providers.
- **Provider hints** — Firebase, Supabase, CloudFront, Fastly, Vercel, Netlify URL patterns in HTML.
- **Split A vs AAAA** — DNS gatherer stores IPv4 (`A`) and IPv6 (`AAAA`) separately.

### Changed

- **Intel UI + PDF** — New summary cards and report sections for all P2 signals; WHOIS tab shows RDAP fields.

## [0.0.1-beta.32] - 2026-06-18

### Added

- **security.txt** — Crawl gatherer fetches and parses `/.well-known/security.txt` (contacts, expires, canonical, policies).
- **Plain-text sitemaps** — `/sitemap.txt` and one-URL-per-line sitemap formats.
- **MTA-STS + TLS-RPT** — DNS/mail intel for `/.well-known/mta-sts.txt` and `_smtp._tls` TXT; included in mail posture grade.
- **CAA records** — DNS gatherer queries CAA (type 257) with zone walk.
- **Redirect chain** — Web gatherer records HTTP/HTTPS redirect hops with status codes.
- **Web contact emails** — Visible page emails stored on `web.contact_emails` for HIBP enrichment.
- **Security headers** — Permissions-Policy, Referrer-Policy, and Cross-Origin-* headers in web intel.

### Fixed

- **HIBP email extraction** — Enrichment worker now reads `security_txt` contacts and `web.contact_emails` (was looking for nonexistent `crawl.robots_txt`).

### Changed

- **Intel UI + PDF** — New fields in DNS/Crawl/Web tabs, summary cards, and PDF sections for P1 signals.

## [0.0.1-beta.31] - 2026-06-18

### Added

- **Crawl gatherer** — Recursively follows sitemap index files, tries common sitemap paths (`/sitemap.xml`, `/sitemap_index.xml`, `/sitemap-index.xml`), and surfaces robots-declared sitemaps.
- **PDF enrichment** — Reports include async Shodan/Censys/HIBP/RiskIQ correlation when present in `raw_data`.
- **PDF submitter intel** — Full `pwhois_data` record plus sitemap/bucket counts in intel highlights.

### Fixed

- **Sitemap index parsing** — Child sitemap URLs from `<sitemapindex>` are fetched for page URLs instead of being stored as page paths.

## [0.0.1-beta.30] - 2026-06-18

### Added

- **PDF report overhaul** — Reports now mirror intel-tab coverage: wrapping key/value layout, paginated raw WHOIS, pWhois snapshot fields, full DNS (SOA, SPF/DKIM/DMARC, mail posture), BGP routing/hijack/path stability, TLS cert chain, web headers/tech stack/WordPress, favicon, crawl, storage buckets, CT subdomains, traceroute hops, and gatherer errors.

### Fixed

- **PDF DNS sections** — Renderer reads uppercase gatherer keys (`A`, `MX`, `NS`, etc.) so DNS/mail intel appears in reports.

## [0.0.1-beta.29] - 2026-06-18

### Fixed

- **E2E teardown** — Playwright global teardown now runs `docker compose down` without `-v`, so postgres/neo4j volumes are preserved after tests (previously wiped all targets and snapshots).

## [0.0.1-beta.28] - 2026-06-18

### Added

- **Richer PDF reports** — Cover branding with EchoState logo, web screenshot thumbnail, snapshot change summaries, intel highlights, and expanded DNS/TLS sections.
- **Report state hydration** — Snapshot detail restores the latest report for that snapshot on page load (pending, running, or completed).
- **Scan result downloads** — Home scan result card now offers **Download PDF** when a report completes (matching snapshot detail).

### Changed

- **Report E2E** — Playwright flow stays on the snapshot page, waits for completion, and downloads via `snapshot-download-report-button`. E2E global setup builds local dev images and recreates volumes when auth is bootstrapped.

## [0.0.1-beta.27] - 2026-06-18

### Fixed

- **Snapshot create report** — Snapshot detail now polls report status, shows in-card progress, and offers **View report** / **Download PDF** when complete (previously only a brief “queued” alert).
- **Report downloads** — Shared `downloadReport()` helper uses credentialed fetch so PDF downloads work behind auth on snapshot, report detail, and reports table pages.

### Changed

- **Reports list** — `/reports?snapshot_id=` pre-fills the snapshot filter from the snapshot page **View reports** link.

## [0.0.1-beta.26] - 2026-06-18

### Changed

- **API Docker image** — Dropped bundled Chromium (~630 MB); web scans continue to use the `browserless/chrome` compose service via `BROWSER_WS_URL`.
- **Node.js 22** — CI and frontend Docker builds use Node 22 LTS (replaces Node 20).

## [0.0.1-beta.25] - 2026-06-18

### Fixed

- **Graph node drag** — Dragged nodes stay pinned instead of snapping back when released.
- **Docker semver on dev** — Dev CI now publishes `ghcr.io/.../echostate(-frontend):<VERSION>` from the root `VERSION` file so semver pins work without waiting on a separate tag workflow.

### Changed

- **docker-compose** — Removed obsolete top-level `version` key (silences compose v2 warning).

## [0.0.1-beta.24] - 2026-06-18

### Added

- **Export all / import bundle** — Admin **Data transfer** page with `GET /api/export` and `POST /api/import` to move targets, snapshots, collections, notes, saved graph views, and optional blobs/settings between installs.
- **Graph canvas sizing** — Graph view now fills its container and re-measures on tab and window resize.

### Fixed

- **Collections selects** — Collection and target pickers show names instead of UUIDs after selection.

## [0.0.1-beta.23] - 2026-06-18

### Added

- **Profile display name** — Edit and save your display name via `PATCH /api/auth/profile`.
- **Device enrollment codes** — **Profile → Issue device code** (`POST /api/auth/device-code`) for signing in on another browser or phone.
- **Per-user theme** — Light/dark/system preference stored on the account; synced on sign-in and from the nav theme toggle (`users.theme`).

### Changed

- **Navigation split** — `/profile` for personal settings; `/admin` for server configuration (admin-only nav link). Legacy `/settings/*` redirects.
- **Passkey rename** — `PUT` alias added alongside `PATCH` for credential nickname updates.

## [0.0.1-beta.22] - 2026-06-18

### Added

- **Profile page** — Nav and Admin **Profile** with timezone preference, passkey register/rename/remove (replaces Account & passkeys).
- **Passkey rename** — `PATCH /api/users/:id/credentials/:credId` and inline rename in Profile.
- **User timezone** — `users.timezone` column and `PATCH /api/auth/profile`.
- **`scripts/docker-clean.sh`** — Prune local EchoState dev images and Docker build cache.

### Changed

- **Login** — Passkey-first sign-in; enrollment/recovery code is secondary. Sign-out no longer clears saved account id (fixes missing passkey button after logout).
- **Login shell** — Hide nav/footer until authenticated; centered login card with theme toggle.
- **CI** — Workflow concurrency, job timeouts, and `go test -timeout 12m` to avoid hung/stuck Actions runs.

## [0.0.1-beta.21] - 2026-06-17

### Added

- **Admin console** — Settings renamed to Admin with sidebar navigation: Account & passkeys, Integrations, System, Authentication, and User management.
- **Account & passkeys** — `/settings/account` for registering and removing passkeys on the signed-in account (nav **Account** link).
- **Login device enrollment** — After code verification, choose **Sign in with passkey** or **Register passkey on this device** instead of auto-attempting passkey login.

### Changed

- **User management** — Users and enrollment codes moved from monolithic Settings to **Admin → User management**.
- **Nav** — Top-level **Settings** link renamed **Admin**; **Account** shortcut added to the user menu (desktop and mobile).

## [0.0.1-beta.20] - 2026-06-17

### Added

- **Passkey authentication** — WebAuthn passkeys with HTTP-only session cookies (`echostate_session`) and enrollment cookies (`echostate_enroll`).
- **Enrollment codes** — Configurable-length numeric codes and alphanumeric recovery codes; single-use, HMAC-hashed, with attempt rate limiting.
- **Roles** — `admin` (full access) and `scanner` (scan, reports, read intel); session middleware on protected API routes.
- **Auth settings** — Admin-configurable defaults in Settings: auth toggle, code TTL/length, session TTL, attempt limits, WebAuthn RP ID/origin.
- **User management** — Settings UI to create users and issue enrollment/recovery codes; credential list/delete API.
- **CLI** — `echostate auth bootstrap-admin` and `echostate auth issue-admin-code` for first admin and break-glass recovery.
- **Login page** — `/login` with enrollment code verification, passkey registration, and returning passkey sign-in.

### Changed

- Protected `/api/*` routes use session auth when users exist; legacy API key still works for admin mutations before bootstrap.
- CORS allows `X-API-Key`; frontend `fetchApi` sends cookies (`credentials: include`).

## [0.0.1-beta.19] - 2026-06-17

### Added

- **Saved graph views** — `graph_views` table and CRUD API (`/api/graph/views`) to bookmark graph lenses.
- **Graph view restore** — Save/load view tab, target filter, vantage, snapshot compare pair, pinned node layout, and selected node from the `/graph` toolbar.

## [0.0.1-beta.18] - 2026-06-17

### Added

- **Investigation notes** — `investigation_notes` table and CRUD API with archive, trash, restore, and permanent delete from trash.
- **Note references** — Structured URL, target, snapshot, collection, and graph-node reference chips alongside sanitized HTML links in note bodies.
- **Trash retention** — Trashed notes auto-purge after 30 days; manual **Delete forever** from the trash tab.
- **Notes UI** — `/notes` page plus embedded panels on target detail, graph node inspector, and collections.

## [0.0.1-beta.17] - 2026-06-17

### Added

- **Target collections** — `target_collections` tables, CRUD API (`/api/collections`), member management, and bulk rescan enqueue; `/collections` UI with watchlist manager.
- **Graph export** — PNG (canvas snapshot) and SVG (node positions) download buttons on the graph toolbar.
- **Settings tooltips** — `HelpTip` / `LabelWithHelp` across Settings sections; expanded `help-copy.ts` for collections and export.

### Changed

- **JA3S CI fix** — Removed `dreadl0ck/ja3` / `gopacket` dependency; inline TLS ServerHello parse and JA3S hashing (`tls_server_hello.go`, `ja3s_hash.go`).
- Graph shows a rescan hint when a target has fewer than two snapshots (temporal history needs multiple scans).

## [0.0.1-beta.16] - 2026-06-17

### Changed

- Traceroute external vantage label renamed to **External vantage** (no HackerTarget wording in the UI).

### Added

- **JA3S TLS fingerprint** — ServerHello hash on port 443; synced to Neo4j `JA3S` nodes with `HAS_JA3S` edges on the infrastructure graph.
- **JS asset analysis** — Passive script/stylesheet URL collection with library, CDN, and analytics hints merged into `tech_stack`.
- **Email posture score** — Composite SPF/DKIM/DMARC grade (`MAIL_POSTURE`) with A–F rating and findings in the DNS intel tab.
- **BGP path profiling** — `path_profile` stability label (stable / diverse / volatile) from RIPEstat AS-path diversity.
- **Tech auto-tags** — Targets auto-tag `shopify`, `nextjs`, `drupal`, `react`, `vue`, and `angular` from detected stack signals.

### Changed

- Snapshot diffs alert on JA3S changes, mail posture grade shifts, and BGP path stability transitions.

## [0.0.1-beta.15] - 2026-06-17

### Added

- **Temporal graph topology** — versioned Neo4j edges with `snapshot_id`; history slider reloads the canvas for all 7 views when a target is selected.
- **Graph compare modes** — `vs previous` and `vs latest` toggles with green/red topology diff overlay on nodes and edges.
- **Graph canvas controls** — zoom, fit, reset layout, drag-to-pin nodes, neighbor highlighting, and inspector cross-view jumps.
- **Contextual tooltips** — dense `HelpTip` icons across graph, scan form, intel summary, and page headers (`help-copy.ts` registry).

### Changed

- `GET /api/graph` accepts `snapshot_id`, `compare_snapshot_id`, and `compare_mode`; returns `topology_diff`.
- Route diff API supports arbitrary snapshot pairs for BGP/traceroute narrative panels.

## [0.0.1-beta.14] - 2026-06-17

### Added

- **SOA DNS records** — zone authority lookup (walks parent labels on subdomains), parsed fields in the DNS intel tab, snapshot diffs for serial/mname/rname/TTL changes, and `SOAZone` nodes on the DNS graph view.

## [0.0.1-beta.13] - 2026-06-17

### Added

- **Graph intel events (G15)** — snapshot diffs and enrichment hits sync to Neo4j; `/graph` shows an Intel events panel per target.
- **DMARC graph nodes** — `DMARCPolicy` nodes and `HAS_DMARC` edges on the DNS view.
- **WordPress plugin & theme detection** — passive extraction from page assets, intel summary badges, and snapshot diffs.
- **Version update indicator** — branch-aware status light in the footer (`GET /api/version`).
- **Graph UX** — structured node inspector, neighbor navigation, snapshot history bar on BGP/traceroute views.

### Changed

- Targets auto-tag `wordpress` when WP signals are detected on scan.
- Theme versions fetched from `style.css` when asset URLs lack `?ver=`.
- Dev CORS allows any localhost origin against the Docker API.

## [0.0.1-beta.12] - 2026-06-17

### Added

- **HIBP enrichment** — breach checks for WHOIS/crawl emails (up to 3 per snapshot) when `hibp_api_key` is set.
- **RiskIQ / PassiveTotal enrichment** — passive DNS correlation for the scanned host.
- **Graph drift alerting (G13)** — BGP visible-origin, AS-path, RPKI, and traceroute hop changes flow into `change_details` and webhooks.
- **Alert rule builder** — per-rule webhook targeting, graph-drift preset, and unified system-config save.
- **Enrichment intel tab** — Shodan, Censys, HIBP, and RiskIQ results in the snapshot UI.

### Changed

- Settings page wraps all system configuration in one save action (API keys, scheduler, retention, alert rules).

## [0.0.1-beta.11] - 2026-06-17

### Added

- **Async scan jobs** — `POST /api/scan` returns `202` with a job ID; poll `GET /api/scans/:id` until complete.
- **Field-level snapshot diffs** — structured `change_details` (type, severity, summary) stored per snapshot and shown in the Changes intel tab.
- **Richer webhooks** — structured change payloads with configurable alert rules (severity/type filters).
- **Scheduled rescans** — background scheduler re-enqueues stale targets (configurable interval and max age).
- **Snapshot retention** — optional pruning of old snapshots per target after each scan.
- **Blob offload** — screenshot thumbnails stored in `snapshot_blobs` instead of inline `raw_data`.
- **API key auth** — optional `ECHOSTATE_API_KEY` (or Settings UI key) protects write endpoints; read/browse stays open.
- **Enrichment worker** — optional Shodan/Censys lookups keyed off Settings API keys.
- **Deeper passive intel** — SPF/DKIM/DMARC parsing, TLS chain + expiry, CertSpotter CT fallback.
- **Settings expansion** — scan concurrency, per-gatherer timeouts, scheduler, retention, alert rules, and enrichment keys in the UI.

### Changed

- Scan handler no longer blocks on long CT/TLS gathers; work runs in a bounded-concurrency worker pool.
- Dedup hash excludes volatile fields (screenshot thumbnails, scan timestamps).

## [0.0.1-beta.10] - 2026-06-17

### Added

- Certificate transparency gatherer via crt.sh with CT intel tab and click-to-scan subdomains.
- Interactive infrastructure graph at `/graph` with seven views: `infra`, `ct`, `dns`, `cert`, `bgp`, `traceroute`, `peering` (`GET /api/graph?view=`).
- Neo4j graph sync: CT subdomains, DNS dependencies, cert SAN overlap, BGP AS-path enrichment, shared-hop convergence, RPKI/hijack risk edges, infra community clusters, and historical route diff on BGP/traceroute views.
- Multi-vantage traceroute (local + HackerTarget) with vantage filter and divergence panel.
- PeeringDB ASN enrichment with IX nodes and peering graph view.
- Visual screenshot gatherer (chromedp JPEG thumbnails), screenshot timeline intel tab, and `GET /api/targets/:id/screenshots`.
- Hop geo map on traceroute view (RIPEstat geolocation).
- Rescan target button on target detail (re-POST `/api/scan`).
- Query-param static routes `/target?id=` and `/target/snapshots?id=` for Docker static export.
- Per-gatherer scan timeouts (CT 80s, traceroute 40s, screenshot 25s) and 100s scan handler budget.

### Changed

- Scan & Report button on the home page for one-click scan plus PDF queue.
- Brand wordmark corrected to **EchoState** across SVG, UI, and PNG assets.

### Fixed

- Graph page target filter no longer shows raw UUIDs; Neo4j subgraph query rewritten.
- Graph API returns `"edges": []` instead of `null` for empty graphs (fixes CT/DNS tab crashes).
- crt.sh CT requests use 60s HTTP timeout with fast-failure retries (502/503) for slow domains.
- Local Docker version badge reads `ECHOSTATE_VERSION` / root `VERSION` file (beta.10).

## [0.0.1-beta.5] - 2026-06-17

### Added

- **Scan & Report** button on the home page — one-click scan plus PDF report generation.

### Changed

- Brand wordmark corrected to **EchoState** (single word) across SVG logo, UI component, and PNG assets.

### Fixed

- Graph page target filter no longer shows raw UUIDs or fails to load; Neo4j subgraph query rewritten.

## [0.0.1-beta.4] - 2026-06-17

### Added

- Certificate transparency subdomain enumeration via crt.sh (`ct` gatherer, CT intel tab).
- Clickable CT subdomain badges prefill the scan form (`/?scan=hostname`).
- Interactive infrastructure graph UI at `/graph` with drag-and-drop force layout.
- `GET /api/graph` exposes Neo4j nodes and edges (`?target_id=` for subgraph).
- Neo4j sync links targets to shared JARM hashes, favicon MMH3, and certificate issuers.

## [0.0.1-beta.3] - 2026-06-17

### Added

- Central `VERSION` file and build-time injection for API (`/health`) and frontend footer.
- Redesigned footer with brand mark, capability badges, changelog link, and version badge.
- Pushover notification integration with configurable priority, sound, device, title, and emergency retry/expire settings (documented in Settings UI).
- Favicon MMH3/SHA256 fingerprinting (Shodan-compatible hash).
- `robots.txt` and `sitemap.xml` crawl extraction.
- JARM TLS server fingerprinting on port 443.
- Cloud storage bucket reference detection (S3, Azure, GCP, DO Spaces).
- BGP hijack risk heuristics via RIPEstat routing visibility and RPKI validation.

### Changed

- Light mode is now the default theme (system preference still available via toggle).
- Web gatherer captures HTTP response headers from the browser's final document load (`header_url`), not a separate root `GET`.
- Expanded `tech_stack` heuristics: infra headers (`Server`, `X-Powered-By`, `Via`, ASP.NET, Varnish, Cloudflare, etc.) plus HTML hints (`meta generator`, WordPress, Drupal, Shopify, Next.js).

## [0.0.1-beta.2] - 2026-06-17

### Changed

- New EchoState brand identity — radar echo mark with theme-aware SVG logo (light/dark), refreshed favicon, and updated README assets.

### Added

- DNS gatherer — A/AAAA, MX, NS, TXT, CNAME, and DMARC records via configurable resolvers.
- TLS gatherer — certificate issuer, SANs, validity window, and signature algorithm.
- Web gatherer enhancements — HTTP security headers (HSTS, CSP, X-Frame-Options, X-Content-Type-Options) and `Server`/`X-Powered-By` tech-stack hints.
- Intel UI — DNS and TLS tabs, cert expiry and A-record summary cards; security headers and tech stack in the Web tab.
- `TODO.md` roadmap — items 1–4 (TLS, DNS, tech fingerprinting, security headers) marked complete.

### Fixed

- `storeSnapshot` no longer panics when handler `config` is nil (CI test failure).
- Release workflow cleans up stale GitHub releases before retagging.

### Removed

- `.omo/` agent artifacts removed from the repository.

## [0.0.1-beta.1] - 2026-06-17

### Added

- Target tags, snapshot diff viewer, dynamic settings UI, and webhook notifications.

## [0.0.1-beta.0] - 2026-06-17

### Added

- Initial EchoState release — Go API, Next.js UI, PostgreSQL snapshots, PDF reports, WHOIS/ASN/web gatherers, Docker Compose stack.

[0.0.1-beta.29]: https://github.com/notfixingit3/echostate/releases/tag/v0.0.1-beta.29
[0.0.1-beta.28]: https://github.com/notfixingit3/echostate/releases/tag/v0.0.1-beta.28
[0.0.1-beta.27]: https://github.com/notfixingit3/echostate/releases/tag/v0.0.1-beta.27
[0.0.1-beta.26]: https://github.com/notfixingit3/echostate/releases/tag/v0.0.1-beta.26
[0.0.1-beta.25]: https://github.com/notfixingit3/echostate/releases/tag/v0.0.1-beta.25
[0.0.1-beta.24]: https://github.com/notfixingit3/echostate/releases/tag/v0.0.1-beta.24
[0.0.1-beta.23]: https://github.com/notfixingit3/echostate/releases/tag/v0.0.1-beta.23
[0.0.1-beta.22]: https://github.com/notfixingit3/echostate/releases/tag/v0.0.1-beta.22
[0.0.1-beta.21]: https://github.com/notfixingit3/echostate/releases/tag/v0.0.1-beta.21
[0.0.1-beta.20]: https://github.com/notfixingit3/echostate/releases/tag/v0.0.1-beta.20
[0.0.1-beta.19]: https://github.com/notfixingit3/echostate/releases/tag/v0.0.1-beta.19
[0.0.1-beta.18]: https://github.com/notfixingit3/echostate/releases/tag/v0.0.1-beta.18
[0.0.1-beta.17]: https://github.com/notfixingit3/echostate/releases/tag/v0.0.1-beta.17
[0.0.1-beta.16]: https://github.com/notfixingit3/echostate/releases/tag/v0.0.1-beta.16
[0.0.1-beta.15]: https://github.com/notfixingit3/echostate/releases/tag/v0.0.1-beta.15
[0.0.1-beta.14]: https://github.com/notfixingit3/echostate/releases/tag/v0.0.1-beta.14
[0.0.1-beta.13]: https://github.com/notfixingit3/echostate/releases/tag/v0.0.1-beta.13
[0.0.1-beta.12]: https://github.com/notfixingit3/echostate/releases/tag/v0.0.1-beta.12
[0.0.1-beta.11]: https://github.com/notfixingit3/echostate/releases/tag/v0.0.1-beta.11
[0.0.1-beta.10]: https://github.com/notfixingit3/echostate/releases/tag/v0.0.1-beta.10
[0.0.1-beta.5]: https://github.com/notfixingit3/echostate/releases/tag/v0.0.1-beta.5
[0.0.1-beta.4]: https://github.com/notfixingit3/echostate/releases/tag/v0.0.1-beta.4
[0.0.1-beta.3]: https://github.com/notfixingit3/echostate/releases/tag/v0.0.1-beta.3
[0.0.1-beta.2]: https://github.com/notfixingit3/echostate/releases/tag/v0.0.1-beta.2
[0.0.1-beta.1]: https://github.com/notfixingit3/echostate/releases/tag/v0.0.1-beta.1
[0.0.1-beta.0]: https://github.com/notfixingit3/echostate/releases/tag/v0.0.1-beta.0
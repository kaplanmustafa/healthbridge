# HealthBridge REST API (self-hosted MVP)

A NestJS + PostgreSQL companion for HealthBridge iOS 1.2. It receives the existing JSON v2 export and lets separately authorized clients read the same records. **No hosted service or Apple credentials are included.** The repository contains synthetic examples only.

A free cloud test deployment is described in [RENDER-PREVIEW.md](RENDER-PREVIEW.md). Its public endpoint accepts **only the exact synthetic fixture**, never actual health exports.

## Development / test

Node 22+ (CI and Docker use Node 24) and PostgreSQL 17.

```sh
cd backend
npm ci --ignore-scripts
npm run build
# Dedicated disposable database named healthbridge_test, never production:
TEST_DATABASE_URL='postgresql://test:YOUR_TEST_PASSWORD@localhost:5432/healthbridge_test' npm test
```

## Private deployment

From the repository root, on a Linux machine with Docker Compose:

```sh
umask 077
printf 'POSTGRES_PASSWORD=%s\nHEALTHBRIDGE_ENCRYPTION_KEY=%s\n' \
  "$(openssl rand -hex 32)" "$(openssl rand -base64 32)" > backend/.env
docker compose --env-file backend/.env -f backend/compose.yml up -d --build
curl http://127.0.0.1:3000/healthz
```

Generate the environment file only once; **never overwrite the encryption key of an existing installation**. Back it up separately from encrypted database backups, securely and offline. Losing it makes records unreadable. Don't commit the file, tokens or uploads. PostgreSQL is not exposed; the API is bound to localhost. To reach it from iPhone use a correctly configured HTTPS reverse proxy or private VPN with trusted TLS, request and concurrency/rate limits, no request-body/Authorization/query-string logging, and access restricted to the intended users. Do not expose port 3000 directly. Verify externally that the database is unreachable and plain HTTP is rejected. A TLS proxy must cap request and response sizes, handle up to 25 MiB JSON uploads, enforce timeouts, and not cache responses. Use encrypted disk/storage/backups and restrict database access, including the backup service. If using remote PostgreSQL, require verified TLS.

Provision a user locally on the trusted host:

```sh
docker compose --env-file backend/.env -f backend/compose.yml exec api npm run create-user
```

The command returns the new owner's management token once. Store it in a password manager, not a chat, shell history, log, email, GitHub issue or source file. Never use it in iOS or a reading integration. Owners are provisioned by a trusted operator; this is not a public signup or billing system.

## API

All routes except `GET /healthz` require `Authorization: Bearer <token>`. Each key is owned by one user, with one scope and a separate metric allowlist. The API never accepts an owner ID from an external caller. Use request headers, not URLs, for tokens.

Create two different scoped keys with the owner's management token:

```http
POST /v1/tokens
Authorization: Bearer <owner management token>
Content-Type: application/json

{
  "label": "iPhone sync",
  "scope": "upload",
  "metrics": ["steps", "sleep", "heartRate", "workouts"],
  "expiresAt": "REPLACE_WITH_FUTURE_RFC3339_TIMESTAMP"
}
```

Repeat with `"scope":"read"`, a distinct label and only the metrics the receiving app really needs. Expiry is required, up to 366 days. Store the returned `token` immediately; it is never returned again. `GET /v1/tokens` lists key metadata; `DELETE /v1/tokens/:id` revokes an upload/read key. Management keys do not read or upload records. There is no public management token reset/recovery yet.

In HealthBridge iOS choose **API / URL**, set the endpoint to `https://YOUR_PRIVATE_API_HOST/v1/health/sync`, enter the upload token, select the same metrics or a subset, and send a small date range manually first. Only enable automatic synchronization after checking the results and giving the app permission. The existing iOS app uses HTTPS, a Bearer token and schemaVersion 2. `POST /api/health` is also supported. The backend returns HTTP 201 after database commit. The response provides accepted record count and readIssueCount, not a claim that every HealthKit metric was available. Multiple submissions of the same UUID upsert a record within its owner; a UUID cannot change its metric. Rejected batches are atomic.

| Endpoint | Scope | Purpose |
| --- | --- | --- |
| POST /v1/health/sync | upload | HealthBridge v2 export |
| GET /v1/health/metrics | read | Token-permitted metrics |
| GET /v1/health/records | read | Raw samples for any permitted metric |
| GET /v1/health/records/:id | read | Full sample including optional detail series |
| GET /v1/health/steps | read | Raw step records |
| GET /v1/health/sleep | read | Raw sleep records |
| GET /v1/health/heart-rate | read | Raw heart-rate records |
| GET /v1/health/workouts | read | Raw workout records |
| GET /v1/health/summary | read | Per-metric raw record count and first/last timestamps |
| POST /v1/tokens | manage | Issue new scoped, expiring token |
| GET /v1/tokens | manage | List token metadata |
| DELETE /v1/tokens/:id | manage | Revoke scoped token |
| DELETE /v1/health/records | manage | Erase owner's stored health data and revoke all read/upload tokens |

Read example (synthetic example dates):

```http
GET /v1/health/records?metric=steps&from=2025-12-31T21:00:00Z&to=2026-01-01T21:00:00Z&limit=100
Authorization: Bearer <read token>
```

The time range is half-open [from,to), max 366 days, and includes overlapping intervals and zero-duration samples within the range. Lists are ordered by UUID, paginated (limit 1–200), and omit details; follow `nextCursor` with unchanged metric/date filters. A cursor is not a snapshot; concurrent sync can add records between pages. Fetch a full record by ID when needed. The schema currently enumerates 192 metric types; availability depends on iOS, devices, granted HealthKit permissions and existing data. Summary counts raw records, **not** Apple Health's deduplicated steps, calorie or sleep totals. Overlapping sources must not be blindly summed; no medical interpretation is provided.

To erase an owner's cloud records, explicitly send JSON `{"confirm":"DELETE_ALL_HEALTH_DATA"}` with DELETE /v1/health/records and the management key. This deletes only that owner's database records and revokes their upload/read keys; it does not erase Apple Health, copies in receiving apps, backups, or storage snapshots. Disable automatic sync on the iPhone first; backup expiry and any external copies must be handled separately.

## Security boundaries and next steps

- JSON Schema 2020-12, request size limit, date/metric checks, atomic upserts and parameterized SQL.
- All payload/preview values are encrypted with AES-256-GCM; associated data binds the owner, UUID and metric. UUIDs, metric names, timestamps, token metadata, ciphertext length and row counts remain visible in database indexes/metadata. This is server-side encryption, **not** end-to-end encryption; the server holds the decryption key. Keys are stored only as SHA-256 hashes in PostgreSQL (random 256-bit tokens).
- Scope and owner checks on every protected transaction; token revocation and deletion are serialized with sync/read operations for that owner. No automatic CORS, no response caching, generic API errors, no application logging of request data or tokens.
- This is a private-prototype backend, not a production multi-tenant health service. Before real data/public launch: review hosting location and health-data obligations; document explicit consent, purposes, third-party processing, privacy/retention/deletion; add rate limits, monitoring without sensitive data, per-user quotas, backups/restore drills, key rotation/recovery, account/OAuth onboarding, and an independent security review. No automatic propagation of HealthKit deletions; no automatic retention/expiry yet.
- An eventual ChatGPT MCP server should sit on top of the read API with user-authenticated OAuth and explicit per-metric authorization, never a shared master token. This repository does not yet include an MCP server or public integration.

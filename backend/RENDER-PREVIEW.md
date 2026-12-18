# Render: synthetic-only cloud preview

This Blueprint provisions a public HTTPS **test** API and free private PostgreSQL in Frankfurt. It does not accept any real Apple Health exports. Even an authorized upload token can submit only the exact synthetic repository fixture. Never enter this API URL in HealthBridge's live automatic sync settings.

## Create

1. Sign in to Render and connect GitHub. Use only the HealthBridge repository, and verify your workspace's spending controls; do not upgrade a paid plan without approving the cost.
2. Generate a unique owner token on your own trusted computer with Node.js (no Mac needed): `node backend/scripts/preview-owner.cjs`. Store OWNER_TOKEN securely (password manager). Do not put this token in GitHub, chat, logs, or Render Blueprint YAML. The SHA-256 hash is the only value needed for first boot.
3. Render Dashboard → New → Blueprint → connect `kaplanmustafa/healthbridge`, branch `main`, root `render.yaml`. Confirm both selected plans are Free and the region is Frankfurt. Enter only the generated hex hash for `HEALTHBRIDGE_PREVIEW_OWNER_HASH`. Render creates the independent encryption key and supplies the internal database URL. PostgreSQL public ingress is disabled.
4. Apply the Blueprint, wait until the service reports Live. If a deploy fails, check the logs without copying credentials. Curl/fetch `https://<actual-service-host>/healthz`; expected JSON: `{"status":"ok","mode":"synthetic-preview"}`. Unauthenticated `GET /v1/tokens` must return 401.
5. First startup provisions the one owner once. Removing the hash after first boot is safe; replacing it will **not** reset the owner token. The stored token hash and bootstrap marker remain in the DB across app restarts. Keep the management token private.

## Smoke-test (synthetic data only)

Run from the repository root with `HEALTHBRIDGE_PREVIEW_URL` set to the real HTTPS origin and `HEALTHBRIDGE_PREVIEW_OWNER_TOKEN` supplied privately via a local secret environment, outside shell history:

```sh
node backend/scripts/smoke-preview.cjs
```

The script verifies the public health check and auth rejection, creates temporary scoped tokens, uploads the example fixture, reads an example step record, and revokes the temporary tokens. It does not delete existing rows or expose tokens; it refuses redirects and non-HTTPS endpoints. The synthetic records remain in the test database. It never uses genuine Apple Health data.

## Limits and production follow-up

- Free web services can sleep after 15 minutes without traffic; warm-up can take about a minute. Free PostgreSQL expires after 30 days and has no managed backups. Review usage and possible overages in your Render dashboard; this is not an always-on free production service.
- Public preview has a small JSON body limit and a single-process global traffic cap; these are not a substitute for distributed per-user limits and monitoring.
- The app refuses to start on Render without synthetic preview mode. A DB bootstrapped as preview cannot be reopened in ordinary self-hosted mode. No real data should be transferred here.
- Before a real-data service, choose durable hosting, a separately reviewed deployment, privacy/consent, data transfer and retention policies, account security, recovery, monitoring, backups, and encryption-key rotation. Do not repurpose or silently upgrade the synthetic preview database.

## $0/month alternative: Render Free + Neon Free

If the 30-day Render database expiry is undesirable, use a new **Neon Free** project (PostgreSQL 17, European region if available) and choose *only* `render-neon.yaml` as the Blueprint path. This creates a single free Render web service rather than a Render database. Use a dedicated empty Neon database, not an existing health database. Do not add a payment method or upgrade either plan; check the current service limits. At writing (2026-11-28), Neon Free advertises 1 GB storage and 100 CU-hours per project per month; usage limits, suspension and terms can change. No uptime guarantee. Render may restrict Free services with high external network traffic.

In Neon, obtain a connection URI (prefer direct for this preview with a small idle pool), ensure it has a single `sslmode=verify-full` query parameter, and enter it as Render's secret `DATABASE_URL`. Do not put the URI in GitHub or chat. The application refuses external DB URLs missing verified TLS. The Blueprint uses `/livez` to avoid waking Neon for every platform liveness check; use `/healthz` manually to check DB readiness. Initial boot still requires the separately generated preview owner hash. No genuine health records are allowed in either preview. Keep the accounts on Free and verify no paid resources or automatic upgrades are selected.

## Port-scan deployment failures

Render must be able to reach the HTTP listener on all IPv4 interfaces. When `RENDER=true`, the API now binds to `0.0.0.0` using the platform's `PORT`, regardless of `HOST`. Self-hosted defaults remain loopback. Startup logs contain only the actual numeric port, a fixed binding category and a fixed failure stage; never dump environment variables or raw errors. Backend CI boots the final Docker image against disposable synthetic PostgreSQL and checks `/livez`, `/healthz` and unauthenticated access from another container. This does not prove a future Render deployment succeeded: verify its deploy status and health check after explicitly approved deployment.

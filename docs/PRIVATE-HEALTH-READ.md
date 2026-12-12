# Private health read — foundation, not enabled

The existing Render and Neon preview, iOS preview path and HealthBridge OAuth plugin remain synthetic-only. This branch adds internal consent infrastructure, not a usable real-data integration. Do not point actual Apple Health data at the preview or reuse its database, tokens, keys or OAuth issuer for private reads.

## Consent and identity
- The future server adapter must independently verify OAuth signature, exact issuer, target audience, subject, client identity, expiration and scope, and derive the owner from the server-side binding, never from a tool argument or request body.
- Linking must prove ownership of the local management credential AND the external OAuth identity in the same CSRF-protected, short-lived, one-time flow; consent is explicitly for ChatGPT health/fitness use. The internal TypeScript interface alone is not proof.
- First release candidate: opt-in read-only steps, weight and sleep, fixed UTC range up to 30 days, permission lifetime up to 30 days, no implicit renewal. Other metrics, raw records with identifiers, GPS, ECG, reproductive data are outside this initial grant.
- Store issuer/subject/client binding and versioned grant; lock owner row and recheck grant on each read; deletion revokes grants in the same transaction. No raw token or health payload in logs. Do not claim revocation retracts data already transferred.
- Future aggregation must distinguish HealthKit statistics from raw overlapping samples, avoid double counting, and state timezone, missing data and freshness. Prefer minimum necessary summaries, not raw records.

## Mandatory before any real-data transfer
1. Evaluate Apple's HealthKit terms and OpenAI plugin guidelines, recipient privacy controls, applicable privacy law (including special-category data and cross-border transfers), hosting terms, retention/deletion/backups, and explicit consent UI. No compliance claim until reviewed. Sources: https://developer.apple.com/app-store/review/guidelines/ ; https://developer.apple.com/support/terms/apple-developer-program-license-agreement/ ; https://developers.openai.com/plugins/plugin-guidelines
2. Choose separate private infrastructure with reviewed storage and processing terms, TLS, least-privilege DB role, key rotation, rate limits, encrypted backups and recovery plan; free hosting is not assumed suitable. Do not provision paid services without authorization.
3. Implement independently authenticated linking and revoke UX, consent status, secure device upload enrollment, and a restricted read-only MCP tool with explicit verified grant checks. No public route or tool is registered by this foundation.
4. Test with synthetic fixtures: cross-owner reads, wrong issuer/client/audience, replay, expiry, missing permissions, revocation/erasure, race conditions, pagination, and failure-closed behavior. Confirm preview stays synthetic.
5. Test physical iPhone permissions and sync, then a minimal actual-data transfer only after specific informed user opt-in and all gates are met. Do not place real records in GitHub, CI, plugin preview, or diagnostic logs.

The first branch adds internal SQL grant and revocation semantics and tests only. There is no production account linking, read API, data migration, actual data collection or deployment.

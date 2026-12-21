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

## Internal pairing protocol (second development stage)

- A verified management session starts a pairing. The server returns an opaque 256-bit random code and a pairing UUID; only the hash is stored. Starting a new pairing invalidates any prior pending pairing for that owner.
- A separately authenticated OAuth session (future private adapter, not the synthetic preview) claims the code. The server binds verified issuer, subject and client ID, then returns a second 256-bit random proof to the claimant. A claim creates no read grant.
- The owner explicitly approves the chosen metrics, dates and expiry, presenting the matching proof using trusted UI. The same owner must have initiated the pairing. Proofs never travel through chat, query parameters or logs. The future UI must verify recipient identity and prevent phishing, CSRF and session confusion; the internal API is not yet a UI or publicly available endpoint.
- The code and proof expire within ten minutes; the claim and final approval are each single-use. Owner-row locking makes concurrent claims and approvals atomic. Invalid, expired, replayed, foreign-owner and mismatched-scope requests fail closed. Revocation or erasure cancels outstanding pairings; erasure also revokes existing grants.
- Production adapters must independently verify the exact OAuth issuer, resource, client and scope; impose rate limits, use short-lived secure sessions, enforce the client/recipient allowlist, and review proof exchange UX before enabling this functionality. No actual device pairing or health-data transfer is enabled in this branch.

## Pairing API development stage

An opt-in native/server HTTP adapter is implemented at POST /v1/private/pairing/{begin,claim,confirm,cancel,revoke}. Default disabled (404); the flag HEALTHBRIDGE_PRIVATE_PAIRING_ENABLED=true fails startup in synthetic preview. It requires a separate exact HTTPS issuer, MCP resource ending /mcp/private and explicitly pinned client ID (HEALTHBRIDGE_PRIVATE_ISSUER, HEALTHBRIDGE_PRIVATE_RESOURCE, HEALTHBRIDGE_PRIVATE_CLIENT_ID). Known preview endpoints are prohibited. Claim independently verifies the access token with the Neon SDK and checks issuer, subject, audience, expiry, openid scope and client ID. Begin, confirm, cancel and revoke use existing owner-management authentication. JSON payloads cannot provide identity or owner ID. Browser origins are rejected until a reviewed browser session/CSRF flow exists.

Do not enable this flag on any live service yet. This adapter has no real-data MCP endpoint or iOS consent UI; the real client enrollment, secure proof exchange without chat exposure, short-lived management authentication, route-specific rate limiting and production logging/retention controls remain release gates. Tests use fictional identity and records only. The local verifier test exercises signed tokens using an isolated test IdP; HTTP route tests exercise management and rejection paths, not a complete real OAuth pairing flow.

## Minimal summary service

The internal PrivateHealthSummary service calls the existing grant check and uses its transaction, owner, metrics and date range to query only encrypted preview records. Results contain metric, value, unit, status and aggregation method, not identifiers, sources or raw samples. Steps sum only fully contained non-overlapping positive-duration integer count samples; overlap or boundary-crossing is ambiguous (null). Weight uses the latest kg point with no conflicting simultaneous values; sleep unions recorded asleep intervals clipped to the granted range. Missing is null, not zero. No completeness or Apple Health source-priority equivalence is implied. Per-metric cap is 10,000 records; larger requests fail and require a smaller window. This is not a public route or MCP tool, and is unavailable in synthetic preview through the consent check. Future work: trusted source-level aggregates, freshness, production authorization and recipient-specific consent UX.

## Private summary MCP adapter (not activated)

The separate /mcp/private endpoint and its protected resource metadata are off by default; enabling HEALTHBRIDGE_PRIVATE_MCP_ENABLED requires a configured non-preview private pairing deployment. The controller independently verifies each supplied OAuth bearer against the pinned issuer, resource, client and scope before making a verified identity available to the tool. Anonymous discovery returns descriptors only; tool calls without a verified identity get an OAuth challenge. The only tool, healthbridge_get_health_summary, takes metrics and a fixed UTC date range (no owner parameter), then runs the grant-bound summary service on every call. No raw records or device/source identifiers are returned. Error messages are generic and never include health data or tokens. SDK transport tests use a synthetic database; they do not establish live OAuth compatibility. Do not activate on a live host until the documented production gates, authenticated enrollment, reviewed consent flow, retention, privacy, and device tests are complete. No actual health data or paid resources have been provisioned.

## Device enrollment (opt-in, not deployed)

A trusted owner-management session can issue a one-time random 256-bit invitation via POST /v1/private/pairing/enrollment/issue. The native device exchanges the invitation via POST /v1/private/pairing/enrollment/redeem, with no other bearer. Only the SHA-256 hash is stored. Invitations expire in ten minutes. The resulting hbp_ credential expires in 15 minutes and is accepted solely by pairing begin/confirm/cancel/revoke operations; it cannot read/upload records, manage tokens, issue invitations or erase records. A new redemption rotates the prior session and cancels pending pairing; an administrator can revoke device enrollment via POST /v1/private/pairing/enrollment/revoke. Data erasure invalidates outstanding invitations and device sessions as well as read grants. Device session revocation does not retract an already granted MCP consent; revoke that separately. This is a short-lived bearer session, not hardware-backed device attestation. The iOS client still needs enrollment integration and a trusted UI for invitation/proof handoff. Never transmit invitations, proofs or tokens through chat, URLs or logs. Before live activation, review secure enrollment, rate limits, retention, TLS and actual hosting/privacy terms. No real data or production service is enabled.


## Private deployment preflight (planning only)

All items below are release blockers until evidence is recorded. Do not enable either private feature flag or provision paid resources as part of this checklist.

| Gate | Required evidence |
| --- | --- |
| Hosting isolation | Separate private service, database, issuer, client and credentials; preview remains synthetic |
| Privacy review | Reviewed HealthKit and recipient terms, applicable law, processing locations, retention and deletion policy |
| Transport and storage | TLS, least-privilege database role, encryption and tested backup/restore |
| Enrollment | Trusted owner UI, one-time invitation delivery and proof exchange outside chat |
| Authorization | Pinned issuer/resource/client, grant checks, scope and expiry, independent revocation |
| Abuse controls | Route-specific rate limits, generic errors and redacted logs |
| Device verification | Synthetic physical iPhone tests, cancellation, backgrounding, expiration and consent changes |
| Release | Explicit approval, successful CI and documented rollback; actual data remains prohibited until all gates pass |

Rollback planning: disable private MCP and pairing access, revoke affected grants and device sessions through the trusted management path, verify denied reads, and investigate without exporting health payloads or credentials. Disabling an endpoint alone does not erase stored data or retract previously transferred information.

The local SwiftUI pairing preview uses only generated fictional credentials and does not implement trusted enrollment or production consent. A successful preview or CI run is not evidence of production readiness.

The DEBUG-only local enrollment rehearsal now exercises invitation consumption, the 15-minute pairing-only session, the 10-minute pairing deadline, explicit scope approval, cancellation and background reset. It uses a fixed fictional token in memory, accepts no real invitation or credential, and has no network or HealthKit calls. Its deterministic unit tests cover expiration boundaries, invalid transitions, single-use approval and scope changes. Trusted owner invitation handoff and actual device enrollment remain release gates.

## Owner management status (disabled with private pairing)

POST /v1/private/pairing/enrollment/status returns only the expiry timestamps of a currently valid invitation, pairing-only session and unconsumed/uncancelled pending pairing for the authenticated owner (null if absent or expired). POST /v1/private/pairing/consent/status returns the count and next expiry of unrevoked, unexpired grants of the current consent version. They are separate because revoking enrollment does not revoke existing read consent. Both accept only an owner-management bearer and an empty JSON body, reject browser origins, inherit no-store and private rate limiting, and return 404 when private pairing is disabled, including synthetic preview. No codes, tokens, hashes, identity identifiers or health values are returned. Status is a point-in-time snapshot, not device attestation or proof that an OAuth token can currently read. Tests use isolated synthetic owners. Trusted management UI, actual device enrollment, production isolation and all other release gates remain required.

## Internal proof-bound device registration (not exposed)

The internal registration service uses the P-256 proof verifier, with an owner-locked invitation lookup and server-retained challenge bound to the exact configured HTTPS audience, invitation and public key. The five-minute challenge never outlives its invitation. Successful redemption consumes both in one transaction, registers or rotates the public key, and cancels the previous bearer session and pending pairing. A duplicate key belonging to another owner is rejected. Legacy bearer redemption rejects owners with a pending proof challenge or registered key. Invitation rotation invalidates the old challenge; management revocation and explicit erasure remove challenges and registered keys. New tables are created only in non-preview databases.

No live route invokes this service; a separately gated local rehearsal is described below. It accepts no health data and issues no bearer token or read/upload grant. Possession of a P-256 key is not proof of hardware attestation or owner consent. A trusted owner UI, reviewed proof exchange and key-bound authenticated requests are still mandatory. Do not enable live flags or transfer real data.

### Explicit proof-only invitation mode (internal)

Owner management must explicitly issue a proof-only invitation through the internal `issueProof` method. The server stores the mode at issuance, before any device challenge. Legacy invitations remain legacy-only and cannot enter the proof flow; a proof-only invitation cannot be redeemed for a legacy bearer, including before the first challenge. Legacy issuance also rejects an owner with a proof invitation, challenge, or registered device; the owner must issue another proof invitation or explicitly revoke enrollment. Existing invitation rows migrate as legacy-only; preview does not create or migrate these tables. No HTTP adapter, private feature flag, data access or production deployment is introduced. All documented release gates stay in force.

### Internal signed pairing-begin authorization

The registered-device action verifier is connected to a non-preview, server-retained 60-second challenge and the existing pending-pairing transaction. The device UUID is a lookup hint only; the server locks its owner, re-reads the current registration and key, and checks the exact configured audience and signed nonce. Repeated challenge requests return the same live challenge rather than invalidating it. Successful proof consumption and pending pairing creation are atomic; concurrent replay fails, registration rotation deletes outstanding challenges, and revocation/erasure cascade them. This generates only a pending pairing code, never a bearer or consent grant. A separately gated loopback-only HTTP rehearsal is described below. The iOS action signer, trusted owner/recipient UI, explicit consent confirmation, production abuse controls, private infrastructure and all other release gates remain required. Synthetic database tests cover the action, cross-owner denial, replay, expiry, rotation and erasure. Do not activate real-data access.

### Idempotent proof enrollment challenge

For a valid proof-only invitation, repeated or concurrent enrollment-begin calls with the same key and exact configured audience return the original live challenge, including its original expiry. A different key or audience cannot overwrite it while it is live. After expiry, a new challenge may be issued if the invitation is still valid; owner management can instead rotate the invitation at any time, invalidating the old challenge. The existing owner lock serializes these decisions. This is retry safety, not proof of owner identity: protect invitation delivery and require all existing release gates. No route, live flag or data transfer is added.

### Loopback-only synthetic proof enrollment HTTP rehearsal

Three rehearsal POST handlers under `/v1/private/pairing/proof-enrollment/{issue,challenge,redeem}` are disabled by default, including the public preview. Activation requires **all** of: explicit `HEALTHBRIDGE_PRIVATE_PROOF_REHEARSAL_ENABLED=true`, `NODE_ENV=test`, normal non-preview private pairing configuration with the fixed fictional issuer/resource/client, IPv4 loopback HTTP binding, and a matching `DATABASE_URL`/`TEST_DATABASE_URL` pointing at the dedicated local `healthbridge_test` PostgreSQL database without URL overrides. Invalid combinations fail startup. Do not set these flags on a live host, proxy the routes, point the test database at real records or use real invitations.

Issue requires owner-management authentication and an empty body; challenge accepts only invitation code and P-256 public key; redeem accepts only those fields and the signature. The server supplies the configured fictional audience and never accepts a client owner, audience, challenge state or authority. Challenge and redeem reject bearer headers. All three reject browser origins, forwarded headers and non-loopback sockets, use the existing no-store/generic-error middleware and have separate bounded rate-limit buckets. An invitation stays proof-only, the challenge is server-retained, and redemption obtains a device ID only, not a bearer, grant or permission to upload health data. Existing owner revocation invalidates the registration.

The integration test uses generated fictional invitations and keys in the isolated local database: verifies 404 while disabled, malformed inputs and incompatible startup config, replay rejection, grant absence, cross-owner status isolation and revocation. This is synthetic HTTP wiring for local rehearsal only; the production registered-device action API, trusted physical iPhone enrollment UI, distributed abuse controls, independent OAuth claim, reviewed private infrastructure and all other release gates remain required. No configuration file or deployed service is changed.

### Loopback-only signed device action HTTP rehearsal

The same synthetic-only rehearsal startup and per-request checks now guard POST `/v1/private/pairing/proof-action/{challenge,begin}`. Challenge takes only the registered device UUID; begin takes only this UUID and a P-256 signature over the server-retained action transcript. Both reject bearer headers, browser origins, forwarding headers and extra fields; audience and action are fixed by trusted configuration and the server. Each has its own eight-request-per-minute bucket within the existing 30-request aggregate. No production route or flag is activated.

A valid signature consumes the 60-second action nonce atomically with creating only a pending pairing. The UUID/challenge alone is not authorization; the registered key is rechecked under the owner lock. No bearer, read grant or upload permission is returned. The synthetic HTTP test checks stable retries, wrong-key denial, injected fields, replay and revoked registration, pending status isolation and zero read grants; existing internal transaction tests cover races, expiry, rotation and erasure. Preview stays disabled. A reviewed iOS signer and consent flow, production identity, privacy and infrastructure gates, physical-device verification and separate informed consent all remain required. Do not enable on a live host or use real health records.

### iOS offline signed-action request bodies

The registered iOS identity now builds the exact JSON bodies for the synthetic proof-action challenge and begin contract. It rejects oversized or malformed challenge JSON, missing or extra fields, and invalid typed challenges before signing against the locally bound device ID, audience and key. Only the device ID goes into the challenge request, and only the local device ID and generated signature go into the begin request. Tests verify the generated signature and reject foreign identity, wrong action, altered key, malformed encoding, expiry and unexpected fields. This is serialization and signature validation only: no HTTP client, endpoint activation, Keychain mutation, bearer, permission or health-data transfer, and no evidence of server-side registration or device consent. Server-side nonce consumption and all existing release gates remain mandatory.

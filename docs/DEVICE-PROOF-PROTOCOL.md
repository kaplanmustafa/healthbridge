# Device enrollment proof (internal, not wired)

This module is an isolated foundation for the documented trusted device enrollment
gate in [PRIVATE-HEALTH-READ.md](PRIVATE-HEALTH-READ.md). It does not change existing
bearer enrollment, register a route, modify a deployment, or establish production trust.

## Wire representation v1

- Public key: P-256, X9.63 uncompressed point, 65 bytes (04 || X || Y).
- Signature: SHA-256 ECDSA, raw 64-byte r || s (IEEE P1363).
- Binary fields: canonical unpadded base64url.
- The server derives the exact HTTPS MCP resource audience from trusted private
  configuration. It generates a 32-byte nonce, a five-minute expiry in Unix
  milliseconds, SHA-256 of the canonical UTF-8 invitation code (matching the
  existing stored invitation digest), and SHA-256 of the public key bytes.
- Transcript: UTF-8, newline-delimited fields in this exact order, no trailing
  newline: domain healthbridge.private-device-enrollment.v1, audience, nonce,
  invitationHash, publicKeyHash, expiresAt (decimal milliseconds).
- Server verification rejects incorrect audience, altered invitation or key,
  invalid points, malformed signature, expiry, and mismatched challenge.

Before wiring this module, an owner-locked server transaction must look up a
valid invitation, store a server-generated challenge bound to that invitation
and device key, enforce a maximum lifetime, and atomically consume challenge
and invitation only after proof verification. Never accept client-supplied
challenge state as authoritative. Replay prevention is a database responsibility;
a signature on its own can be verified repeatedly. A registered device key must
be revoked/rotated and subsequent device-authenticated operations must be
bound to fresh challenges. No raw invitation, signature, or token in logs,
URLs, CI or chat. Key possession does not prove hardware-backed attestation,
owner consent, or authorization to read or upload health data.

iOS interoperability remains to be tested with synthetic fixtures and the
CryptoKit public key and raw signature representations. Reference:
- https://developer.apple.com/documentation/cryptokit/p256/signing/publickey
- https://developer.apple.com/documentation/cryptokit/p256/signing/ecdsasignature/rawrepresentation
- https://nodejs.org/api/crypto.html

The existing synthetic preview remains unchanged. All production gates in
PRIVATE-HEALTH-READ.md stay in force.

## Registered-device action proof (internal, not wired)

The first post-registration operation is deliberately limited to the empty-body `pairing.begin` action. The P-256 wire encoding above is reused, but with a distinct domain and six fields: `healthbridge.private-device-action.v1`, exact configured audience, current canonical UUID v4 device ID, literal `pairing.begin`, 32-byte nonce, SHA-256 of the registered public key, Unix-millisecond expiry. Join with LF and no trailing LF; the nonce expires within 60 seconds. The expected audience, device ID and public key are derived from trusted server state, never an input key or owner ID. Enrollment signatures cannot authorize this operation, nor can proof for one registered key authorize another.

The verifier is a primitive, not an authorization adapter: before wiring it, a server-side transaction must lock the owner, re-read the live key, atomically consume the exact server-retained unexpired nonce with the empty-body operation, and reject revoked/rotated keys, replay, and other actions. No other endpoint, bearer token, read/upload grant, or consent is issued. The iOS action signer, actual device verification and all PRIVATE-HEALTH-READ.md release gates remain required. Synthetic cryptographic tests only.

An internal iOS CryptoKit action signer now uses the same in-memory enrolled key handle, validates the locally held registered ID, pinned audience, exact action, canonical encoding, public key hash and 60-second expiry, and signs the separate action transcript. A backend-generated public-only test vector and DEBUG software-key tests exercise interoperability and domain separation. Trusted UI, network endpoints and new data access remain unavailable; physical device validation is outstanding.

## Local registered identity persistence (internal only)

A successfully enrolled device can be saved by an explicit internal vault operation after a future trusted caller verifies the authenticated server registration receipt. The single versioned Keychain item binds the canonical device ID, the build-approved exact private audience and public key hash to CryptoKit's opaque, device-bound Secure Enclave representation (not raw key material). The key and the Keychain item require a device passcode; the item is non-synchronizing and device-only. Signing still requires user presence. Restoring checks the item protection, schema, audience, UUID and reconstructed public key before returning an identity that can sign only the existing narrow pairing-begin proof.

The vault inserts once and never silently overwrites, rotates, auto-generates a key or falls back to software. Missing or inaccessible storage is not evidence of enrollment; malformed or mismatched records and failed hardware restore are errors. If the app stops before the verified registration is saved, or the device passcode is removed, recover through explicit owner-managed revocation and a fresh invitation. Explicit local deletion does not invalidate an in-memory key or revoke server grants; the server-side owner revocation flow is still required. The vault has no UI, networking or HealthKit call sites, and no real data path is enabled. Simulator fixtures test envelope validation and rejection of software keys, not hardware restoration or actual local/remote revocation. Physical iPhone testing remains a release gate.

Reference: [Apple — Storing CryptoKit Keys in the Keychain](https://developer.apple.com/documentation/cryptokit/storing-cryptokit-keys-in-the-keychain).

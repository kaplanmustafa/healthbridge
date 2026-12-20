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

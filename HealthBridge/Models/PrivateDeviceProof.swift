import Foundation
import CryptoKit
import Security

enum PrivateDeviceProofError: Error {
    case invalidChallenge, invalidEncoding, secureEnclaveUnavailable
}

/// Wire contract for the private enrollment proof. No endpoint or HealthKit caller is wired.
/// A signature proves key possession, not owner consent or remote device attestation.
struct PrivateDeviceProofChallenge: Codable {
    static let maximumLifetimeMillis: Int64 = 300_000
    private static let maxSafeMillis: Int64 = 9_007_199_254_740_991
    let audience: String
    let nonce: String
    let invitationHash: String
    let publicKeyHash: String
    let expiresAt: Int64

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func decode(_ value: String, count: Int) throws -> Data {
        guard value.utf8.count == (count * 4 + 2) / 3,
              value.utf8.allSatisfy({
                (65...90).contains($0) || (97...122).contains($0) ||
                (48...57).contains($0) || $0 == 45 || $0 == 95
              }) else { throw PrivateDeviceProofError.invalidEncoding }
        let padded = value.replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
            + String(repeating: "=", count: (4 - value.count % 4) % 4)
        guard let data = Data(base64Encoded: padded), data.count == count,
              base64URL(data) == value else { throw PrivateDeviceProofError.invalidEncoding }
        return data
    }

    static func hash(_ data: Data) -> String {
        base64URL(Data(SHA256.hash(data: data)))
    }

    fileprivate static func validateAudience(_ audience: String, expectedAudience: String) throws {
        guard audience == expectedAudience, audience.hasSuffix("/mcp/private"),
              let parts = URLComponents(string: audience),
              parts.scheme == "https", let host = parts.host,
              parts.port == nil, parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil,
              audience == "https://" + host + "/mcp/private",
              (try? PrivatePairingClient.validOrigin("https://" + host)) != nil else {
            throw PrivateDeviceProofError.invalidChallenge
        }
    }

    fileprivate static func validateExpiry(_ expiresAt: Int64, now: Date, maximumLifetimeMillis: Int64) throws {
        let unixMillis = now.timeIntervalSince1970 * 1000
        guard unixMillis.isFinite, unixMillis >= 0,
              unixMillis <= Double(Self.maxSafeMillis),
              expiresAt >= 0, expiresAt <= Self.maxSafeMillis else {
            throw PrivateDeviceProofError.invalidChallenge
        }
        let current = Int64(unixMillis.rounded(.down))
        guard expiresAt > current, expiresAt - current <= maximumLifetimeMillis else {
            throw PrivateDeviceProofError.invalidChallenge
        }
    }

    /// The caller supplies the build-approved resource and locally held invitation;
    /// never derive the expected audience from the challenge received from the server.
    func validatedTranscript(expectedAudience: String, invitationCode: String,
                             publicKey: Data, now: Date = Date()) throws -> Data {
        try Self.validateAudience(audience, expectedAudience: expectedAudience)
        try Self.validateExpiry(expiresAt, now: now, maximumLifetimeMillis: Self.maximumLifetimeMillis)
        _ = try Self.decode(nonce, count: 32)
        _ = try Self.decode(invitationHash, count: 32)
        _ = try Self.decode(publicKeyHash, count: 32)
        _ = try Self.decode(invitationCode, count: 32)
        guard publicKey.count == 65, publicKey.first == 4,
              (try? P256.Signing.PublicKey(x963Representation: publicKey)) != nil,
              invitationHash == Self.hash(Data(invitationCode.utf8)),
              publicKeyHash == Self.hash(publicKey) else {
            throw PrivateDeviceProofError.invalidChallenge
        }
        return Data(["healthbridge.private-device-enrollment.v1", audience, nonce,
                     invitationHash, publicKeyHash, String(expiresAt)].joined(separator: "\n").utf8)
    }
}

/// Separate proof for the exact empty-body pairing-begin action. The expected
/// device ID must be the locally held registration ID, not an echoed challenge.
struct PrivateDeviceActionChallenge: Codable {
    static let maximumLifetimeMillis: Int64 = 60_000
    let audience: String
    let deviceId: String
    let action: String
    let nonce: String
    let publicKeyHash: String
    let expiresAt: Int64

    func validatedTranscript(expectedAudience: String, registeredDeviceId: String,
                             publicKey: Data, now: Date = Date()) throws -> Data {
        try PrivateDeviceProofChallenge.validateAudience(audience, expectedAudience: expectedAudience)
        try PrivateDeviceProofChallenge.validateExpiry(expiresAt, now: now,
            maximumLifetimeMillis: Self.maximumLifetimeMillis)
        let bytes = Array(deviceId.utf8)
        let allowedVariants: [UInt8] = [56, 57, 97, 98] // 8, 9, a, b
        guard action == "pairing.begin", deviceId == registeredDeviceId,
              bytes.count == 36, bytes[14] == 52, allowedVariants.contains(bytes[19]),
              let parsed = UUID(uuidString: deviceId), parsed.uuidString.lowercased() == deviceId else {
            throw PrivateDeviceProofError.invalidChallenge
        }
        _ = try PrivateDeviceProofChallenge.decode(nonce, count: 32)
        _ = try PrivateDeviceProofChallenge.decode(publicKeyHash, count: 32)
        guard publicKey.count == 65, publicKey.first == 4,
              (try? P256.Signing.PublicKey(x963Representation: publicKey)) != nil,
              publicKeyHash == PrivateDeviceProofChallenge.hash(publicKey) else {
            throw PrivateDeviceProofError.invalidChallenge
        }
        return Data(["healthbridge.private-device-action.v1", audience, deviceId, action,
                     nonce, publicKeyHash, String(expiresAt)].joined(separator: "\n").utf8)
    }
}

/// An in-memory key handle; storage, trusted UI and server challenge consumption
/// remain separate gates. The live factory is Secure Enclave only, with user presence.
/// It does not read or persist anything and is not called by the application UI.
struct PrivateDeviceProofSigner {
    let publicKey: Data
    private let signBytes: (Data) throws -> Data

    private init(publicKey: Data, signBytes: @escaping (Data) throws -> Data) {
        self.publicKey = publicKey
        self.signBytes = signBytes
    }

    static func secureEnclave() throws -> Self {
        guard SecureEnclave.isAvailable,
              let control = SecAccessControlCreateWithFlags(nil,
                  kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
                  [.privateKeyUsage, .userPresence], nil) else {
            throw PrivateDeviceProofError.secureEnclaveUnavailable
        }
        let key = try SecureEnclave.P256.Signing.PrivateKey(accessControl: control)
        return Self(publicKey: key.publicKey.x963Representation,
                    signBytes: { try key.signature(for: $0).rawRepresentation })
    }

    #if DEBUG
    /// Simulator fixtures only; no automatic software fallback in the live factory.
    static func synthetic() -> Self {
        let key = P256.Signing.PrivateKey()
        return Self(publicKey: key.publicKey.x963Representation,
                    signBytes: { try key.signature(for: $0).rawRepresentation })
    }
    #endif

    func sign(challenge: PrivateDeviceProofChallenge, expectedAudience: String,
              invitationCode: String, now: Date = Date()) throws -> String {
        let transcript = try challenge.validatedTranscript(expectedAudience: expectedAudience,
            invitationCode: invitationCode, publicKey: publicKey, now: now)
        let signature = try signBytes(transcript)
        guard signature.count == 64 else { throw PrivateDeviceProofError.invalidEncoding }
        return PrivateDeviceProofChallenge.base64URL(signature)
    }

    /// Uses the same key handle as enrollment; no identity/session token or
    /// health records are created by signing. No app UI or networking calls this.
    func signPairingBegin(challenge: PrivateDeviceActionChallenge, expectedAudience: String,
                          registeredDeviceId: String, now: Date = Date()) throws -> String {
        let transcript = try challenge.validatedTranscript(expectedAudience: expectedAudience,
            registeredDeviceId: registeredDeviceId, publicKey: publicKey, now: now)
        let signature = try signBytes(transcript)
        guard signature.count == 64 else { throw PrivateDeviceProofError.invalidEncoding }
        return PrivateDeviceProofChallenge.base64URL(signature)
    }
}

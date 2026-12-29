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

    fileprivate static func validDeviceId(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        let variants: [UInt8] = [56, 57, 97, 98] // 8, 9, a, b
        return bytes.count == 36 && bytes[14] == 52 && variants.contains(bytes[19])
            && UUID(uuidString: value)?.uuidString.lowercased() == value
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
        guard action == "pairing.begin", deviceId == registeredDeviceId,
              PrivateDeviceProofChallenge.validDeviceId(deviceId) else {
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

/// A signing handle with no network or HealthKit access. The live factory uses
/// Secure Enclave only, with user presence and a device passcode. Local persistence
/// of a successfully registered identity is an explicit, separate operation.
struct PrivateDeviceProofSigner {
    let publicKey: Data
    private let signBytes: (Data) throws -> Data
    // CryptoKit's device-bound encrypted representation, not the raw private key.
    // Only this file's registered-device Keychain vault may persist it.
    fileprivate let enclaveRepresentation: Data?

    private init(publicKey: Data, enclaveRepresentation: Data? = nil,
                 signBytes: @escaping (Data) throws -> Data) {
        self.publicKey = publicKey
        self.enclaveRepresentation = enclaveRepresentation
        self.signBytes = signBytes
    }

    static func secureEnclave() throws -> Self {
        guard SecureEnclave.isAvailable,
              let control = SecAccessControlCreateWithFlags(nil,
                  kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly,
                  [.privateKeyUsage, .userPresence], nil) else {
            throw PrivateDeviceProofError.secureEnclaveUnavailable
        }
        let key = try SecureEnclave.P256.Signing.PrivateKey(accessControl: control)
        return fromEnclave(key)
    }

    fileprivate static func restoreEnclave(_ representation: Data) throws -> Self {
        guard SecureEnclave.isAvailable else { throw PrivateDeviceProofError.secureEnclaveUnavailable }
        return fromEnclave(try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: representation))
    }

    private static func fromEnclave(_ key: SecureEnclave.P256.Signing.PrivateKey) -> Self {
        Self(publicKey: key.publicKey.x963Representation, enclaveRepresentation: key.dataRepresentation,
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

enum PrivateDeviceIdentityError: Error {
    case invalidRecord, nonHardwareKey, alreadyRegistered, keychainFailure(OSStatus)
}

/// Internal versioned envelope. Tests use fictional envelopes only; it is never
/// a network payload, backup/export document or bearer credential.
struct PrivateDeviceIdentityRecord: Codable {
    static let maximumBytes = 16_384
    let version: Int
    let audience: String
    let deviceId: String
    let publicKeyHash: String
    let wrappedKey: Data

    func validate(expectedAudience: String) throws {
        guard version == 1, PrivateDeviceProofChallenge.validDeviceId(deviceId),
              !wrappedKey.isEmpty, wrappedKey.count <= Self.maximumBytes else {
            throw PrivateDeviceIdentityError.invalidRecord
        }
        try PrivateDeviceProofChallenge.validateAudience(audience, expectedAudience: expectedAudience)
        _ = try PrivateDeviceProofChallenge.decode(publicKeyHash, count: 32)
    }

    static func decode(_ data: Data, expectedAudience: String) throws -> Self {
        guard !data.isEmpty, data.count <= maximumBytes else {
            throw PrivateDeviceIdentityError.invalidRecord
        }
        let record = try JSONDecoder().decode(Self.self, from: data)
        try record.validate(expectedAudience: expectedAudience)
        return record
    }

    func validateRestoredKey(_ publicKey: Data) throws {
        guard publicKeyHash == PrivateDeviceProofChallenge.hash(publicKey),
              (try? P256.Signing.PublicKey(x963Representation: publicKey)) != nil else {
            throw PrivateDeviceIdentityError.invalidRecord
        }
    }
}

/// A restored registration binds action signing to the locally stored ID and
/// the build-approved audience; never derive either from an incoming challenge.
struct PrivateRegisteredDeviceIdentity {
    let deviceId: String
    let audience: String
    fileprivate let signer: PrivateDeviceProofSigner

    #if DEBUG
    /// In-memory fixture only; never persists a software key or opens a connection.
    static func synthetic(deviceId: String, audience: String, signer: PrivateDeviceProofSigner) throws -> Self {
        guard signer.enclaveRepresentation == nil,
              PrivateDeviceProofChallenge.validDeviceId(deviceId) else {
            throw PrivateDeviceIdentityError.invalidRecord
        }
        try PrivateDeviceProofChallenge.validateAudience(audience, expectedAudience: audience)
        return Self(deviceId: deviceId, audience: audience, signer: signer)
    }
    #endif

    func signPairingBegin(challenge: PrivateDeviceActionChallenge, now: Date = Date()) throws -> String {
        try signer.signPairingBegin(challenge: challenge, expectedAudience: audience,
                                   registeredDeviceId: deviceId, now: now)
    }

    // Offline wire bodies for the synthetic proof-action rehearsal. No URL,
    // bearer, transport, persistence or consent operation is involved here.
    private struct ChallengeRequest: Encodable {
        let deviceId: String
    }

    private struct BeginRequest: Encodable {
        let deviceId: String
        let signature: String
    }

    func pairingBeginChallengeBody() throws -> Data {
        try JSONEncoder().encode(ChallengeRequest(deviceId: deviceId))
    }

    // The server emits a flat, six-field JSON object with ASCII strings and a
    // nonnegative integer timestamp. Parse that exact wire contract once,
    // without regex backtracking or Foundation's duplicate-key normalization.
    // Only slash escapes are accepted in values (JSONEncoder can emit \/).
    // Member names are always literal. No caller-supplied transcript is trusted.
    private struct PairingBeginChallengeDecoder {
        let bytes: [UInt8]
        var offset = 0

        mutating func skipWhitespace() {
            while offset < bytes.count {
                switch bytes[offset] {
                case 9, 10, 13, 32: offset += 1
                default: return
                }
            }
        }

        mutating func require(_ byte: UInt8) throws {
            guard offset < bytes.count, bytes[offset] == byte else {
                throw PrivateDeviceProofError.invalidChallenge
            }
            offset += 1
        }

        mutating func readString(allowEscapedSlash: Bool) throws -> String {
            try require(34) // opening quote
            var value = [UInt8]()
            while offset < bytes.count {
                let byte = bytes[offset]
                offset += 1
                switch byte {
                case 34: return String(decoding: value, as: UTF8.self)
                case 92: // escape
                    guard allowEscapedSlash, offset < bytes.count, bytes[offset] == 47 else {
                        throw PrivateDeviceProofError.invalidChallenge
                    }
                    value.append(47)
                    offset += 1
                case 32...126: value.append(byte)
                default: throw PrivateDeviceProofError.invalidChallenge
                }
            }
            throw PrivateDeviceProofError.invalidChallenge
        }

        mutating func readTimestamp() throws -> Int64 {
            let start = offset
            while offset < bytes.count, (48...57).contains(bytes[offset]) {
                offset += 1
            }
            guard offset > start, offset - start == 1 || bytes[start] != 48,
                  let value = Int64(String(decoding: bytes[start..<offset], as: UTF8.self)) else {
                throw PrivateDeviceProofError.invalidChallenge
            }
            return value
        }

        mutating func decode() throws -> PrivateDeviceActionChallenge {
            var seen = Set<String>()
            var fields = [String: String]()
            var expiresAt: Int64?
            skipWhitespace()
            try require(123) // {
            for fieldIndex in 0..<6 {
                skipWhitespace()
                let key = try readString(allowEscapedSlash: false)
                guard seen.insert(key).inserted else { throw PrivateDeviceProofError.invalidChallenge }
                skipWhitespace()
                try require(58) // :
                skipWhitespace()
                switch key {
                case "audience", "deviceId", "action", "nonce", "publicKeyHash":
                    fields[key] = try readString(allowEscapedSlash: true)
                case "expiresAt":
                    expiresAt = try readTimestamp()
                default: throw PrivateDeviceProofError.invalidChallenge
                }
                skipWhitespace()
                try require(fieldIndex == 5 ? 125 : 44) // } or ,
            }
            skipWhitespace()
            guard offset == bytes.count, let audience = fields["audience"],
                  let deviceId = fields["deviceId"], let action = fields["action"],
                  let nonce = fields["nonce"], let publicKeyHash = fields["publicKeyHash"],
                  let expiresAt else { throw PrivateDeviceProofError.invalidChallenge }
            return PrivateDeviceActionChallenge(audience: audience, deviceId: deviceId,
                action: action, nonce: nonce, publicKeyHash: publicKeyHash, expiresAt: expiresAt)
        }
    }

    /// Accept only the documented challenge fields and sign against the local
    /// registration. The response cannot supply a new device ID, key or audience.
    func pairingBeginBody(challengeData: Data, now: Date = Date()) throws -> Data {
        guard !challengeData.isEmpty, challengeData.count <= 4096 else {
            throw PrivateDeviceProofError.invalidChallenge
        }
        var decoder = PairingBeginChallengeDecoder(bytes: Array(challengeData))
        let challenge = try decoder.decode()
        let signature = try signPairingBegin(challenge: challenge, now: now)
        return try JSONEncoder().encode(BeginRequest(deviceId: deviceId, signature: signature))
    }
}

/// Internal Keychain foundation only. A trusted future caller must verify the
/// server enrollment response before saving. No app UI or route calls this.
enum PrivateDeviceIdentityVault {
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "HealthBridge.private-device-identity",
         kSecAttrAccount as String: "registered-v1",
         kSecAttrSynchronizable as String: false]
    }

    /// Insert once after a verified registration. Never replace an existing
    /// identity implicitly, even if a previous registration request is retried.
    static func saveRegistered(signer: PrivateDeviceProofSigner, deviceId: String,
                               expectedAudience: String) throws {
        guard let wrapped = signer.enclaveRepresentation else {
            throw PrivateDeviceIdentityError.nonHardwareKey
        }
        let record = PrivateDeviceIdentityRecord(version: 1, audience: expectedAudience,
            deviceId: deviceId, publicKeyHash: PrivateDeviceProofChallenge.hash(signer.publicKey),
            wrappedKey: wrapped)
        try record.validate(expectedAudience: expectedAudience)
        try record.validateRestoredKey(signer.publicKey)
        let data = try JSONEncoder().encode(record)
        guard data.count <= PrivateDeviceIdentityRecord.maximumBytes else {
            throw PrivateDeviceIdentityError.invalidRecord
        }
        var item = query
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly
        item[kSecValueData as String] = data
        let status = SecItemAdd(item as CFDictionary, nil)
        if status == errSecDuplicateItem { throw PrivateDeviceIdentityError.alreadyRegistered }
        guard status == errSecSuccess else { throw PrivateDeviceIdentityError.keychainFailure(status) }
    }

    /// Missing means unregistered locally, not permission to auto-enroll.
    /// Locked, malformed, mismatched and unrecoverable items fail closed.
    static func load(expectedAudience: String) throws -> PrivateRegisteredDeviceIdentity? {
        try PrivateDeviceProofChallenge.validateAudience(expectedAudience, expectedAudience: expectedAudience)
        var lookup = query
        lookup[kSecMatchLimit as String] = kSecMatchLimitOne
        lookup[kSecReturnAttributes as String] = true
        lookup[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(lookup as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw PrivateDeviceIdentityError.keychainFailure(status) }
        guard let item = result as? [String: Any],
              item[kSecAttrAccessible as String] as? String == (kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly as String),
              let data = item[kSecValueData as String] as? Data else {
            throw PrivateDeviceIdentityError.invalidRecord
        }
        let record = try PrivateDeviceIdentityRecord.decode(data, expectedAudience: expectedAudience)
        let signer = try PrivateDeviceProofSigner.restoreEnclave(record.wrappedKey)
        try record.validateRestoredKey(signer.publicKey)
        return PrivateRegisteredDeviceIdentity(deviceId: record.deviceId, audience: record.audience, signer: signer)
    }

    /// Explicit local removal only. It does not revoke the server registration,
    /// erase already transferred data or invalidate an in-memory signer.
    static func removeLocal() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw PrivateDeviceIdentityError.keychainFailure(status)
        }
    }
}

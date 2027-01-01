import Foundation
import Security

enum EndpointValidator {
    // This service is a synthetic-only public preview, never a real-health-data destination.
    static let previewHost = "healthbridge-neon-preview.onrender.com"

    static func isPreviewHost(_ url: URL) -> Bool {
        url.host?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")) == previewHost
    }

    static func healthUploadURL(from input: String) throws -> URL {
        let endpoint = try url(from: input)
        guard !isPreviewHost(endpoint) else { throw HealthBridgeError.syntheticPreviewOnly }
        return endpoint
    }

    static func url(from input: String) throws -> URL {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parts = URLComponents(string: trimmed),
              parts.scheme?.lowercased() == "https",
              let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil,
              let url = parts.url else { throw HealthBridgeError.invalidEndpoint }
        return url
    }
}

enum TokenVault {
    private static let service = "HealthBridge.API"
    private static let account = "bearer"

    private static var base: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    private struct Credential: Codable {
        let endpoint: String
        let token: String
    }

    static func save(_ token: String, endpoint: String) throws {
        let value = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.utf8.allSatisfy({ $0 >= 33 && $0 <= 126 }) else {
            throw HealthBridgeError.invalidToken
        }
        if value.isEmpty { try delete(); return }
        let data = try JSONEncoder().encode(Credential(endpoint: endpoint, token: value))
        let result = SecItemUpdate(base as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if result == errSecItemNotFound {
            var item = base
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            let insert = SecItemAdd(item as CFDictionary, nil)
            guard insert == errSecSuccess else { throw HealthBridgeError.keychainFailure(insert) }
        } else if result != errSecSuccess { throw HealthBridgeError.keychainFailure(result) }
    }

    static func load(endpoint: String) throws -> String {
        // A local-only installation has no destination and must not access Keychain.
        // Keep failures for configured destinations visible; never fall back to another credential.
        guard !endpoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return "" }
        var query = base
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return "" }
        guard status == errSecSuccess, let data = result as? Data,
              let credential = try? JSONDecoder().decode(Credential.self, from: data) else { throw HealthBridgeError.keychainFailure(status) }
        return credential.endpoint == endpoint ? credential.token : ""
    }

    static func delete() throws {
        let status = SecItemDelete(base as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw HealthBridgeError.keychainFailure(status) }
    }
}

// Reject redirects, so neither the health payload nor bearer token is forwarded to another destination.
private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct APIClient {
    func send(_ export: HealthExport, endpoint: String, token: String, consent: Bool) async throws -> Int {
        try Task.checkCancellation()
        guard consent else { throw HealthBridgeError.missingConsent }
        guard !export.records.isEmpty else { throw HealthBridgeError.noRecords }
        let url = try EndpointValidator.healthUploadURL(from: endpoint)
        let payload = try ExportService.json(export)
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(String(export.schemaVersion), forHTTPHeaderField: "X-HealthBridge-Schema")
        let normalizedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if !normalizedToken.isEmpty {
            guard normalizedToken.utf8.allSatisfy({ $0 >= 33 && $0 <= 126 }) else { throw HealthBridgeError.invalidToken }
            request.setValue("Bearer \(normalizedToken)", forHTTPHeaderField: "Authorization")
        }

        let session = privateAPISession()
        defer { session.finishTasksAndInvalidate() }

        try Task.checkCancellation()
        let (_, response) = try await session.upload(for: request, from: payload)
        guard let http = response as? HTTPURLResponse else { throw HealthBridgeError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else { throw HealthBridgeError.httpError(http.statusCode) }
        return http.statusCode
    }
}

// Both clients use ephemeral sessions without cookies, caching or redirect forwarding.
private func privateAPISession() -> URLSession {
    let config = URLSessionConfiguration.ephemeral
    config.httpCookieStorage = nil
    config.httpShouldSetCookies = false
    config.urlCache = nil
    config.requestCachePolicy = .reloadIgnoringLocalCacheData
    config.timeoutIntervalForRequest = 60
    config.timeoutIntervalForResource = 180
    return URLSession(configuration: config, delegate: NoRedirectDelegate(), delegateQueue: nil)
}

/// Transient input and explicit consent for the fixed synthetic fixture only.
/// Do not persist this draft or reuse its credential for private/HealthKit data.
struct SyntheticPreviewDraft: Equatable {
    private(set) var token = ""
    private(set) var accepted = false

    var canSend: Bool { accepted && !token.isEmpty }

    mutating func replaceToken(_ value: String) {
        guard token != value else { return }
        // Reset synchronously with the edit; do not wait on a SwiftUI onChange.
        accepted = false
        token = value
    }

    mutating func setAcceptance(_ value: Bool) {
        accepted = value && !token.isEmpty
    }

    mutating func takeAuthorizedToken() -> String? {
        guard canSend else { return nil }
        let credential = token
        self = Self()
        return credential
    }
}

/// Isolated from HealthKit, export selections, saved credentials and automatic synchronization.
/// Only the fixed repository fixture can ever be posted by this client.
struct CloudPreviewClient {
    static let origin = "https://" + EndpointValidator.previewHost
    private static let healthURL = URL(string: origin + "/healthz")!
    private static let uploadURL = URL(string: origin + "/v1/health/sync")!

    private struct Health: Decodable {
        let status: String
        let mode: String
    }

    private struct Receipt: Decodable {
        let schemaVersion: Int
        let accepted: Int
        let readIssueCount: Int
    }

    static func verifyHealth(_ data: Data) throws {
        let health = try JSONDecoder().decode(Health.self, from: data)
        guard health.status == "ok", health.mode == "synthetic-preview" else {
            throw HealthBridgeError.invalidResponse
        }
    }

    static func verifyReceipt(_ data: Data) throws -> Int {
        let receipt = try JSONDecoder().decode(Receipt.self, from: data)
        guard receipt.schemaVersion == 2, receipt.accepted == 3, receipt.readIssueCount == 0 else {
            throw HealthBridgeError.invalidResponse
        }
        return receipt.accepted
    }

    static func healthRequest() -> URLRequest {
        var request = URLRequest(url: healthURL)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    static func syntheticRequest(token: String, consent: Bool, bundle: Bundle = .main) throws -> URLRequest {
        guard consent else { throw HealthBridgeError.missingConsent }
        let normalized = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard normalized.range(of: #"^hb_[A-Za-z0-9_-]{43}$"#, options: .regularExpression) != nil else {
            throw HealthBridgeError.invalidToken
        }
        guard let fixture = bundle.url(forResource: "example-export-v2", withExtension: "json") else {
            throw HealthBridgeError.invalidResponse
        }
        var request = URLRequest(url: uploadURL)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("2", forHTTPHeaderField: "X-HealthBridge-Schema")
        request.setValue("Bearer \(normalized)", forHTTPHeaderField: "Authorization")
        request.httpBody = try Data(contentsOf: fixture)
        return request
    }

    func check() async throws {
        try Task.checkCancellation()
        let session = privateAPISession()
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: Self.healthRequest())
        try validateHTTP(response, expected: 200)
        try Self.verifyHealth(data)
    }

    func sendSynthetic(token: String, consent: Bool) async throws -> Int {
        try Task.checkCancellation()
        let request = try Self.syntheticRequest(token: token, consent: consent)
        // Verify preview mode immediately before sending the public synthetic fixture.
        try await check()
        try Task.checkCancellation()
        let session = privateAPISession()
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        try validateHTTP(response, expected: 201)
        return try Self.verifyReceipt(data)
    }

    private func validateHTTP(_ response: URLResponse, expected: Int) throws {
        guard let http = response as? HTTPURLResponse else { throw HealthBridgeError.invalidResponse }
        guard http.statusCode == expected else { throw HealthBridgeError.httpError(http.statusCode) }
    }
}

// Private pairing transport foundation. No UI or HealthKit caller is wired.
// Trust only a reviewed, build-time origin; never use the general export endpoint,
// preview host, or a user-entered URL as a management-credential destination.
enum PrivatePairingClientError: Error {
    case notConfigured, invalidOrigin, invalidCredential, invalidProof, invalidReceipt
}

struct PrivatePairingReceipt: Decodable {
    let id: UUID
    let code: String
    let expiresAt: String
}

struct PrivatePairingClient {
    enum Action: String { case begin, confirm, cancel, revoke; case redeem = "enrollment/redeem" }
    private let origin: URL

    init(bundle: Bundle = .main) throws {
        guard let configured = bundle.object(forInfoDictionaryKey: "HealthBridgePrivatePairingOrigin") as? String,
              !configured.isEmpty else { throw PrivatePairingClientError.notConfigured }
        origin = try Self.validOrigin(configured)
    }

    static func validOrigin(_ value: String) throws -> URL {
        let url = try EndpointValidator.url(from: value)
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let host = parts.host, host == host.lowercased(),
              parts.scheme == "https", parts.port == nil,
              parts.percentEncodedPath.isEmpty,
              !host.hasSuffix("."), host.contains("."),
              !EndpointValidator.isPreviewHost(url),
              host != "ep-super-math-bgo408yd.neonauth.c-9.eu-central-1.aws.neon.tech",
              value == "https://" + host else { throw PrivatePairingClientError.invalidOrigin }
        return url
    }

    static func validSecret(_ value: String) -> Bool {
        value.utf8.count == 43 && value.utf8.allSatisfy {
            (65...90).contains($0) || (97...122).contains($0) ||
            (48...57).contains($0) || $0 == 45 || $0 == 95
        }
    }

    struct EmptyBody: Encodable {}
    struct EnrollmentBody: Encodable { let code: String }
    struct SessionReceipt: Decodable {
        let token: String
        let scope: String
        let expiresAt: String

        // Recheck before each future pairing operation, not only on redemption.
        func isUsable(at now: Date = Date()) -> Bool {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            guard scope == "pairing-only", token.hasPrefix("hbp_"),
                  PrivatePairingClient.validSecret(String(token.dropFirst(4))),
                  let expiry = formatter.date(from: expiresAt) else { return false }
            return expiry > now && expiry.timeIntervalSince(now) <= 910
        }
    }
    struct Confirmation: Encodable {
        let id: String
        let proof: String
        let consent: PrivateReadConsentRequest
    }
    private struct Receipt: Decodable {
        let granted: Bool?
        let cancelled: Bool?
        let revoked: Bool?
    }

    static func request<B: Encodable>(origin: URL, action: Action, token: String?, body: B) throws -> URLRequest {
        let approved = try validOrigin(origin.absoluteString)
        if action == .redeem {
            guard token == nil else { throw PrivatePairingClientError.invalidCredential }
        } else {
            guard let token, token.hasPrefix("hbp_"), validSecret(String(token.dropFirst(4))) else {
                throw PrivatePairingClientError.invalidCredential
            }
        }
        var request = URLRequest(url: approved.appendingPathComponent("v1/private/pairing/" + action.rawValue))
        request.httpMethod = "POST"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        request.httpBody = try JSONEncoder().encode(body)
        return request
    }

    static func validateBegin(_ data: Data, now: Date = Date()) throws -> PrivatePairingReceipt {
        let receipt = try JSONDecoder().decode(PrivatePairingReceipt.self, from: data)
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        guard validSecret(receipt.code), let expiry = formatter.date(from: receipt.expiresAt),
              expiry > now, expiry.timeIntervalSince(now) <= 610 else {
            throw PrivatePairingClientError.invalidReceipt
        }
        return receipt
    }

    private func perform<B: Encodable>(_ action: Action, token: String?, body: B) async throws -> Data {
        try Task.checkCancellation()
        let request = try Self.request(origin: origin, action: action, token: token, body: body)
        let session = privateAPISession()
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.url == request.url else {
            throw HealthBridgeError.invalidResponse
        }
        guard http.statusCode == 201 else { throw HealthBridgeError.httpError(http.statusCode) }
        guard data.count <= 8192 else { throw PrivatePairingClientError.invalidReceipt }
        return data
    }

    static func validateSession(_ data: Data, now: Date = Date()) throws -> SessionReceipt {
        let receipt = try JSONDecoder().decode(SessionReceipt.self, from: data)
        guard receipt.isUsable(at: now) else {
            throw PrivatePairingClientError.invalidReceipt
        }
        return receipt
    }

    // Enrollment code comes from a trusted owner interface, never chat or URLs.
    // Keep the resulting short-lived token in memory; no export-vault reuse.
    func redeem(code: String) async throws -> SessionReceipt {
        guard Self.validSecret(code) else { throw PrivatePairingClientError.invalidProof }
        let data = try await perform(.redeem, token: nil, body: EnrollmentBody(code: code))
        return try Self.validateSession(data)
    }

    // Pairing operations accept only the short-lived pairing-only session.
    func begin(sessionToken: String) async throws -> PrivatePairingReceipt {
        let data = try await perform(.begin, token: sessionToken, body: EmptyBody())
        return try Self.validateBegin(data)
    }

    func confirm(sessionToken: String, id: UUID, proof: String, metrics: Set<PrivateReadMetric>,
                 from: Date, to: Date, expiresAt: Date, accepted: Bool) async throws {
        guard Self.validSecret(proof) else { throw PrivatePairingClientError.invalidProof }
        let consent = try PrivateReadConsentRequest(metrics: metrics, from: from, to: to,
            expiresAt: expiresAt, accepted: accepted)
        let data = try await perform(.confirm, token: sessionToken,
            body: Confirmation(id: id.uuidString.lowercased(), proof: proof, consent: consent))
        let receipt = try JSONDecoder().decode(Receipt.self, from: data)
        guard receipt.granted == true else { throw PrivatePairingClientError.invalidReceipt }
    }

    func cancel(sessionToken: String) async throws {
        let data = try await perform(.cancel, token: sessionToken, body: EmptyBody())
        guard try JSONDecoder().decode(Receipt.self, from: data).cancelled == true else {
            throw PrivatePairingClientError.invalidReceipt
        }
    }

    func revoke(sessionToken: String) async throws {
        let data = try await perform(.revoke, token: sessionToken, body: EmptyBody())
        guard try JSONDecoder().decode(Receipt.self, from: data).revoked == true else {
            throw PrivatePairingClientError.invalidReceipt
        }
    }
}


// In-memory lifecycle only. No network, persistence, or implicit grant.
struct PrivatePairingSessionState {
    enum Phase: Equatable {
        case idle, redeeming, active, expired, cancelled, failed
    }

    private(set) var phase: Phase = .idle
    private var attempt: UUID?
    private var receipt: PrivatePairingClient.SessionReceipt?

    mutating func start() -> UUID {
        receipt = nil
        let id = UUID()
        attempt = id
        phase = .redeeming
        return id
    }

    mutating func complete(_ id: UUID, receipt candidate: PrivatePairingClient.SessionReceipt,
                           now: Date = Date()) {
        guard phase == .redeeming, attempt == id else { return }
        attempt = nil
        guard candidate.isUsable(at: now) else {
            phase = .failed
            return
        }
        receipt = candidate
        phase = .active
    }

    mutating func fail(_ id: UUID) {
        guard phase == .redeeming, attempt == id else { return }
        attempt = nil
        receipt = nil
        phase = .failed
    }

    mutating func usableToken(now: Date = Date()) -> String? {
        guard phase == .active else { return nil }
        guard let receipt, receipt.isUsable(at: now) else {
            self.receipt = nil
            phase = .expired
            return nil
        }
        return receipt.token
    }

    mutating func cancel() {
        attempt = nil
        receipt = nil
        phase = .cancelled
    }
}

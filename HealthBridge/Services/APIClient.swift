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

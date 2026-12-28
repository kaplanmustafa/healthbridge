import Foundation
import BackgroundTasks
import Security
import SwiftUI
import UIKit

/// A separate, explicit grant. Manual export selection does not broaden this scope.
struct AutomaticSyncProfile: Codable, Equatable {
    let id: UUID
    let endpoint: String
    let token: String
    let metricIDs: [String]

    var metrics: Set<HealthMetric> { Set(metricIDs.compactMap(HealthMetric.init(rawValue:))) }

    func validate() throws {
        _ = try EndpointValidator.healthUploadURL(from: endpoint)
        guard !token.isEmpty, token.utf8.allSatisfy({ $0 >= 33 && $0 <= 126 }) else {
            throw HealthBridgeError.invalidToken
        }
        guard !metrics.isEmpty, metrics.count == metricIDs.count,
              metrics.isSubset(of: Set(HealthMetric.available)) else {
            throw HealthBridgeError.emptySelection
        }
    }

    static func window(endingAt now: Date) -> DateInterval {
        DateInterval(start: now.addingTimeInterval(-48 * 3600), end: now)
    }

    static func delay(afterSuccess: Bool) -> TimeInterval {
        afterSuccess ? 6 * 3600 : 3600
    }

    static func nextAttempt(after lastAttempt: Date?, succeeded: Bool, now: Date) -> Date {
        guard let lastAttempt, lastAttempt <= now else { return .distantPast }
        return lastAttempt.addingTimeInterval(delay(afterSuccess: succeeded))
    }
}

private enum AutomaticSyncVault {
    private static let base: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "HealthBridge.AutomaticSync",
        kSecAttrAccount as String: "profile"
    ]

    static func save(_ profile: AutomaticSyncProfile) throws {
        let data = try JSONEncoder().encode(profile)
        let result = SecItemUpdate(base as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if result == errSecItemNotFound {
            var item = base
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            let inserted = SecItemAdd(item as CFDictionary, nil)
            guard inserted == errSecSuccess else { throw HealthBridgeError.keychainFailure(inserted) }
        } else if result != errSecSuccess {
            throw HealthBridgeError.keychainFailure(result)
        }
    }

    static func load() throws -> AutomaticSyncProfile? {
        var query = base
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var value: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &value)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = value as? Data else {
            throw HealthBridgeError.keychainFailure(status)
        }
        return try JSONDecoder().decode(AutomaticSyncProfile.self, from: data)
    }

    static func delete() throws {
        let status = SecItemDelete(base as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw HealthBridgeError.keychainFailure(status)
        }
    }
}

/// Display-only status codes. Persist machine-readable codes, never localized text,
/// credentials, raw errors or health records. These do not authorize a transfer.
enum AutomaticSyncDisplayStatus: Codable, Equatable {
    case deviceLocked, grantRequired, configurationUnreadable, partialRead, noRecords
    case deferredLocked, acceptedByServer, interrupted, httpRejected(Int), failed, historyUnavailable

    var message: String {
        switch self {
        case .deviceLocked: return String(localized: "Device locked. Retrying at the next opportunity.")
        case .grantRequired: return String(localized: "Set up automatic transfer permission again.")
        case .configurationUnreadable: return String(localized: "Automatic transfer settings could not be read. Remove the connection and set it up again.")
        case .partialRead: return String(localized: "Some data types could not be read. No partial package was sent. Check permissions.")
        case .noRecords: return String(localized: "No records to transfer. Readings or read permission may be unavailable.")
        case .deferredLocked: return String(localized: "Device locked during transfer. Transfer deferred.")
        case .acceptedByServer: return String(localized: "The server accepted the transfer. Processing the records depends on the recipient.")
        case .interrupted: return String(localized: "Transfer interrupted. It will be retried next time.")
        case .httpRejected(let code):
            // HTTP codes are protocol identifiers, not localized measurements.
            let message = String(localized: "The server returned an HTTP error. Last successful transfer is unchanged.")
            return (100...599).contains(code) ? message + " (HTTP " + String(code) + ")" : message
        case .failed: return String(localized: "Transfer could not be completed. Check permissions, connection and data volume.")
        case .historyUnavailable: return String(localized: "Previous status is unavailable.")
        }
    }

    // Prefer the explicit outcome of the latest attempt. Older installations
    // have only timestamps and a display status; migrate only consistent evidence.
    static func restoreAttemptOutcome(saved: Bool?, lastAttempt: Date?, lastSuccess: Date?,
                                      status: Self?, now: Date) -> Bool {
        if let saved { return saved }
        guard let lastAttempt, let lastSuccess, status == .acceptedByServer else { return false }
        return lastAttempt <= lastSuccess && lastSuccess <= now
    }

    /// Old releases persisted localized strings. Do not redisplay arbitrary
    /// saved text or interpret it as a new successful transfer.
    static func restore(_ saved: Any?) -> Self? {
        guard let saved else { return nil }
        if let data = saved as? Data,
           let decoded = try? JSONDecoder().decode(Self.self, from: data) {
            return decoded
        }
        return .historyUnavailable
    }
}

@MainActor
final class AutomaticSync: ObservableObject {
    static let taskIdentifier = "com.kaplanmustafa.healthbridge.refresh"
    private static let enabledKey = "healthbridge.auto.enabled"
    private static let attemptKey = "healthbridge.auto.lastAttempt"
    private static let successKey = "healthbridge.auto.lastSuccess"
    private static let attemptSucceededKey = "healthbridge.auto.lastAttemptSucceeded"
    private static let statusKey = "healthbridge.auto.status"

    @Published private(set) var enabled: Bool
    @Published private(set) var profile: AutomaticSyncProfile?
    @Published private(set) var running = false
    @Published private(set) var lastAttempt: Date?
    @Published private(set) var lastSuccess: Date?
    @Published private(set) var status: AutomaticSyncDisplayStatus?
    @Published private(set) var scheduleWarning: String?

    private let defaults = UserDefaults.standard
    private let service = HealthKitService()
    private let api = APIClient()
    private var activeTask: Task<Void, Never>?
    // Track the outcome of the latest attempt independently of wall-clock dates.
    private var lastAttemptSucceeded = false

    init() {
        enabled = UserDefaults.standard.bool(forKey: Self.enabledKey)
        lastAttempt = UserDefaults.standard.object(forKey: Self.attemptKey) as? Date
        lastSuccess = UserDefaults.standard.object(forKey: Self.successKey) as? Date
        status = AutomaticSyncDisplayStatus.restore(UserDefaults.standard.object(forKey: Self.statusKey))
        if enabled {
            profile = try? AutomaticSyncVault.load()
            let savedOutcome = defaults.object(forKey: Self.attemptSucceededKey) as? Bool
            lastAttemptSucceeded = AutomaticSyncDisplayStatus.restoreAttemptOutcome(
                saved: savedOutcome, lastAttempt: lastAttempt, lastSuccess: lastSuccess, status: status, now: Date())
            if savedOutcome == nil {
                // Migrate once; a later clock change must not reinterpret old history.
                defaults.set(lastAttemptSucceeded, forKey: Self.attemptSucceededKey)
            }
        }
    }

    func enable(_ grant: AutomaticSyncProfile) throws {
        guard !running, !enabled else { return }
        try grant.validate()
        try AutomaticSyncVault.save(grant)
        profile = grant
        lastAttempt = nil
        lastSuccess = nil
        status = nil
        defaults.removeObject(forKey: Self.attemptKey)
        defaults.removeObject(forKey: Self.successKey)
        lastAttemptSucceeded = false
        defaults.removeObject(forKey: Self.attemptSucceededKey)
        defaults.removeObject(forKey: Self.statusKey)
        defaults.set(true, forKey: Self.enabledKey)
        enabled = true
        schedule()
    }

    func disable() throws {
        // Persist the revocation before touching Keychain or cancelling an in-flight request.
        defaults.set(false, forKey: Self.enabledKey)
        enabled = false
        profile = nil
        activeTask?.cancel()
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.taskIdentifier)
        lastAttempt = nil
        lastSuccess = nil
        status = nil
        scheduleWarning = nil
        defaults.removeObject(forKey: Self.attemptKey)
        defaults.removeObject(forKey: Self.successKey)
        lastAttemptSucceeded = false
        defaults.removeObject(forKey: Self.attemptSucceededKey)
        defaults.removeObject(forKey: Self.statusKey)
        try AutomaticSyncVault.delete()
    }

    /// Local configuration validity is not proof of a recipient connection or HealthKit authorization.
    var hasValidLocalProfile: Bool {
        guard enabled, let profile else { return false }
        do {
            try profile.validate()
            return true
        } catch {
            return false
        }
    }

    private var nextAttempt: Date {
        AutomaticSyncProfile.nextAttempt(after: lastAttempt, succeeded: lastAttemptSucceeded, now: Date())
    }

    func schedule() {
        guard enabled else { return }
        let request = BGAppRefreshTaskRequest(identifier: Self.taskIdentifier)
        request.earliestBeginDate = max(Date().addingTimeInterval(60), nextAttempt)
        do {
            try BGTaskScheduler.shared.submit(request)
            scheduleWarning = nil
        } catch {
            scheduleWarning = String(localized: "Background refresh could not be scheduled. It will be retried when the app opens.")
        }
    }

    /// Never requests HealthKit permission from a background task.
    /// The user must enable a grant in the foreground first.
    func runIfDue(force: Bool = false) async {
        guard enabled, !running, !Task.isCancelled else { return }
        defer { schedule() }
        guard UIApplication.shared.isProtectedDataAvailable else {
            status = .deviceLocked
            return
        }
        do {
            guard let grant = try AutomaticSyncVault.load() else {
                try disable()
                status = .grantRequired
                return
            }
            profile = grant
            try grant.validate()
            if !force && Date() < nextAttempt { return }
            let attemptedAt = Date()
            // Persist a non-success before starting work. A crash, cancellation or
            // failure must use the retry interval, even after a clock rollback.
            lastAttemptSucceeded = false
            defaults.set(false, forKey: Self.attemptSucceededKey)
            lastAttempt = attemptedAt
            defaults.set(attemptedAt, forKey: Self.attemptKey)
            running = true
            let work = Task { @MainActor in await self.perform(grant) }
            activeTask = work
            await withTaskCancellationHandler {
                await work.value
            } onCancel: {
                work.cancel()
            }
            activeTask = nil
            running = false
        } catch {
            status = .configurationUnreadable
        }
    }

    private func perform(_ grant: AutomaticSyncProfile) async {
        do {
            try Task.checkCancellation()
            let window = AutomaticSyncProfile.window(endingAt: Date())
            let export = try await service.read(metrics: grant.metrics, start: window.start, endExclusive: window.end) { _, _ in }
            guard enabled, profile?.id == grant.id else { return }
            try Task.checkCancellation()
            // Never report a partial query as a complete automatic sync.
            guard export.readIssues?.isEmpty ?? true else {
                setStatus(.partialRead)
                return
            }
            guard !export.records.isEmpty else {
                setStatus(.noRecords)
                return
            }
            guard UIApplication.shared.isProtectedDataAvailable else {
                setStatus(.deferredLocked)
                return
            }
            _ = try await api.send(export, endpoint: grant.endpoint, token: grant.token, consent: true)
            guard enabled, profile?.id == grant.id else { return }
            try Task.checkCancellation()
            let completedAt = Date()
            lastSuccess = completedAt
            defaults.set(completedAt, forKey: Self.successKey)
            setStatus(.acceptedByServer)
            lastAttemptSucceeded = true
            defaults.set(true, forKey: Self.attemptSucceededKey)
        } catch {
            guard enabled, profile?.id == grant.id else { return }
            if Task.isCancelled {
                setStatus(.interrupted)
            } else if case HealthBridgeError.httpError(let code) = error {
                setStatus(.httpRejected(code))
            } else {
                setStatus(.failed)
            }
        }
    }

    private func setStatus(_ value: AutomaticSyncDisplayStatus) {
        status = value
        if let encoded = try? JSONEncoder().encode(value) {
            defaults.set(encoded, forKey: Self.statusKey)
        } else {
            defaults.removeObject(forKey: Self.statusKey)
        }
    }
}

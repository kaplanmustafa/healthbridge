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

@MainActor
final class AutomaticSync: ObservableObject {
    static let taskIdentifier = "com.kaplanmustafa.healthbridge.refresh"
    private static let enabledKey = "healthbridge.auto.enabled"
    private static let attemptKey = "healthbridge.auto.lastAttempt"
    private static let successKey = "healthbridge.auto.lastSuccess"
    private static let statusKey = "healthbridge.auto.status"

    @Published private(set) var enabled: Bool
    @Published private(set) var profile: AutomaticSyncProfile?
    @Published private(set) var running = false
    @Published private(set) var lastAttempt: Date?
    @Published private(set) var lastSuccess: Date?
    @Published private(set) var status: String?
    @Published private(set) var scheduleWarning: String?

    private let defaults = UserDefaults.standard
    private let service = HealthKitService()
    private let api = APIClient()
    private var activeTask: Task<Void, Never>?

    init() {
        enabled = UserDefaults.standard.bool(forKey: Self.enabledKey)
        lastAttempt = UserDefaults.standard.object(forKey: Self.attemptKey) as? Date
        lastSuccess = UserDefaults.standard.object(forKey: Self.successKey) as? Date
        status = UserDefaults.standard.string(forKey: Self.statusKey)
        if enabled { profile = try? AutomaticSyncVault.load() }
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
        defaults.removeObject(forKey: Self.statusKey)
        try AutomaticSyncVault.delete()
    }

    private var nextAttempt: Date {
        guard let lastAttempt else { return .distantPast }
        let succeeded = lastSuccess.map { $0 >= lastAttempt } ?? false
        // A device clock change must not postpone synchronization indefinitely.
        let now = Date()
        guard lastAttempt <= now else { return .distantPast }
        return lastAttempt.addingTimeInterval(AutomaticSyncProfile.delay(afterSuccess: succeeded))
    }

    func schedule() {
        guard enabled else { return }
        let request = BGAppRefreshTaskRequest(identifier: Self.taskIdentifier)
        request.earliestBeginDate = max(Date().addingTimeInterval(60), nextAttempt)
        do {
            try BGTaskScheduler.shared.submit(request)
            scheduleWarning = nil
        } catch {
            scheduleWarning = "Arka plan görevi planlanamadı; uygulama açıldığında yeniden denenecek."
        }
    }

    /// Never requests HealthKit permission from a background task.
    /// The user must enable a grant in the foreground first.
    func runIfDue(force: Bool = false) async {
        guard enabled, !running, !Task.isCancelled else { return }
        defer { schedule() }
        guard UIApplication.shared.isProtectedDataAvailable else {
            status = "Cihaz kilitli; bir sonraki uygun çalışmada yeniden denenecek."
            return
        }
        do {
            guard let grant = try AutomaticSyncVault.load() else {
                try disable()
                status = "Otomatik aktarım iznini yeniden oluştur."
                return
            }
            profile = grant
            try grant.validate()
            if !force && Date() < nextAttempt { return }
            let attemptedAt = Date()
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
            status = "Otomatik aktarım ayarı okunamadı. Bağlantıyı kaldırıp yeniden oluştur."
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
                setStatus("Bazı türler okunamadı; kısmi paket gönderilmedi. İzinleri kontrol et.")
                return
            }
            guard !export.records.isEmpty else {
                setStatus("Aktarılabilir kayıt yok; ölçüm veya okuma izni bulunmayabilir.")
                return
            }
            guard UIApplication.shared.isProtectedDataAvailable else {
                setStatus("Cihaz kilitlendi; aktarım ertelendi.")
                return
            }
            _ = try await api.send(export, endpoint: grant.endpoint, token: grant.token, consent: true)
            guard enabled, profile?.id == grant.id else { return }
            try Task.checkCancellation()
            let completedAt = Date()
            lastSuccess = completedAt
            defaults.set(completedAt, forKey: Self.successKey)
            setStatus("Sunucu aktarımı kabul etti. Kayıtların işlenmesi alıcıya bağlıdır.")
        } catch {
            guard enabled, profile?.id == grant.id else { return }
            if Task.isCancelled {
                setStatus("Aktarım kesildi; sonraki çalışmada tekrar denenecek.")
            } else if case HealthBridgeError.httpError(let code) = error {
                setStatus("Sunucu HTTP \(code) yanıtı verdi; son başarılı aktarım değişmedi.")
            } else {
                setStatus("Aktarım tamamlanamadı. İzinleri, bağlantıyı ve veri hacmini kontrol et.")
            }
        }
    }

    private func setStatus(_ message: String) {
        status = message
        defaults.set(message, forKey: Self.statusKey)
    }
}

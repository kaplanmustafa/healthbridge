import Foundation
import SwiftUI

@MainActor
final class ExportViewModel: ObservableObject {
    let autoSync = AutomaticSync()
    let summary = SummaryViewModel()
    @Published var selected = HealthMetric.suggested { didSet { invalidatePreview() } }
    @Published var startDate = Calendar.current.date(byAdding: .day, value: -6, to: Date()) ?? Date() { didSet { invalidatePreview() } }
    @Published var endDate = Date() { didSet { invalidatePreview() } }
    @Published var format: ExportFormat = .json
    @Published private(set) var export: HealthExport?
    @Published private(set) var busy = false
    @Published private(set) var progress: Double = 0
    @Published var alert: String?
    @Published var sharedFile: SharedFile?
    @Published var endpoint: String = UserDefaults.standard.string(forKey: "healthbridge.endpoint") ?? "" {
        didSet {
            if oldValue != endpoint {
                stopAutoSyncIfEnabled()
                consent = false
                // Never reuse a saved credential for a changed destination.
                token = ""
                apiStatus = nil
            }
        }
    }
    @Published var token = "" {
        didSet {
            if oldValue != token {
                stopAutoSyncIfEnabled()
                consent = false
                apiStatus = nil
            }
        }
    }
    @Published var consent = false
    @Published private(set) var apiStatus: String?
    @Published private(set) var permissionRequested = false

    private let service = HealthKitService()
    private let api = APIClient()

    init() {
        do { token = try TokenVault.load(endpoint: endpoint) } catch { alert = error.localizedDescription }
    }

    struct SharedFile: Identifiable {
        let url: URL
        var id: URL { url }
    }

    var recordCount: Int { export?.records.count ?? 0 }
    var ready: Bool { export != nil && recordCount > 0 && !busy }

    func selectAll(in group: MetricGroup) {
        let types = Set(HealthMetric.available.filter { $0.group == group })
        if types.isSubset(of: selected) { selected.subtract(types) }
        else { selected.formUnion(types) }
    }

    func setRange(days: Int) {
        endDate = Date()
        startDate = Calendar.current.date(byAdding: .day, value: 1 - days, to: endDate) ?? endDate
    }

    func invalidatePreview() {
        export = nil
        consent = false
        apiStatus = nil
    }

    func prepare() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        invalidatePreview()
        progress = 0
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: startDate)
        guard let end = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: endDate)),
              start < end else { alert = HealthBridgeError.invalidRange.localizedDescription; return }
        let metrics = selected
        do {
            try await service.requestReadAccess(to: metrics)
            permissionRequested = true
            let result = try await service.read(metrics: metrics, start: start, endExclusive: end) { [weak self] done, total in
                self?.progress = Double(done) / Double(total)
            }
            export = result
            if result.records.isEmpty { alert = HealthBridgeError.noRecords.localizedDescription }
        } catch {
            alert = error.localizedDescription
        }
    }

    func makeShareFile() {
        guard ready, let export else { return }
        do { sharedFile = SharedFile(url: try ExportService.makeFile(export, format: format)) }
        catch { alert = error.localizedDescription }
    }

    func saveConnection() {
        do {
            let verified = try EndpointValidator.healthUploadURL(from: endpoint)
            try TokenVault.save(token, endpoint: verified.absoluteString)
            UserDefaults.standard.set(verified.absoluteString, forKey: "healthbridge.endpoint")
            alert = String(localized: "Connection settings saved. This save did not send any health records.")
        } catch { alert = error.localizedDescription }
    }

    func clearConnection() {
        stopAutomaticSync()
        endpoint = ""
        token = ""
        consent = false
        apiStatus = nil
        UserDefaults.standard.removeObject(forKey: "healthbridge.endpoint")
        do { try TokenVault.delete() } catch { alert = error.localizedDescription }
    }

    private func stopAutoSyncIfEnabled() {
        if autoSync.enabled { stopAutomaticSync() }
    }

    func stopAutomaticSync() {
        do { try autoSync.disable() }
        catch { alert = String(localized: "Automatic transfer was disabled, but the saved token could not be deleted. Try removing it again.") }
    }

    func enableAutomaticSync(consent: Bool) async {
        guard consent, !busy, !autoSync.enabled, !autoSync.running else { return }
        let metrics = selected
        let originalEndpoint = endpoint
        let originalToken = token
        busy = true
        defer { busy = false }
        do {
            let url = try EndpointValidator.healthUploadURL(from: originalEndpoint)
            let grant = AutomaticSyncProfile(id: UUID(), endpoint: url.absoluteString,
                                             token: originalToken.trimmingCharacters(in: .whitespacesAndNewlines),
                                             metricIDs: metrics.map(\.rawValue).sorted())
            try grant.validate()
            try await service.requestReadAccess(to: metrics)
            try Task.checkCancellation()
            guard endpoint == originalEndpoint, token == originalToken, selected == metrics else { return }
            try TokenVault.save(grant.token, endpoint: grant.endpoint)
            UserDefaults.standard.set(grant.endpoint, forKey: "healthbridge.endpoint")
            try autoSync.enable(grant)
            await autoSync.runIfDue(force: true)
        } catch {
            alert = error.localizedDescription
        }
    }

    func send() async {
        guard ready, let export else { return }
        busy = true
        apiStatus = nil
        defer { busy = false; consent = false }
        do {
            let originalEndpoint = endpoint
            let originalToken = token
            let status = try await api.send(export, endpoint: originalEndpoint, token: originalToken, consent: consent)
            // A response for invalidated settings must not appear as success for new settings.
            guard consent, endpoint == originalEndpoint, token == originalToken,
                  self.export?.exportedAt == export.exportedAt else { return }
            apiStatus = String(localized: "The server accepted the transfer. Processing the records depends on the recipient.")
                + " • HTTP " + String(status) + " • " + String(localized: "\(export.records.count) records")
        } catch { alert = error.localizedDescription }
    }
}

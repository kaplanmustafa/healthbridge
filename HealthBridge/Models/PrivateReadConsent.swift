import Foundation

enum PrivateReadMetric: String, CaseIterable, Identifiable, Codable {
    case steps, weight, sleep
    var id: String { rawValue }
    var title: String {
        switch self {
        case .steps: return "Adım"
        case .weight: return "Kilo"
        case .sleep: return "Uyku"
        }
    }
}

enum PrivateReadConsentError: Error {
    case missingConsent, missingMetrics, invalidRange, invalidExpiry
}

/// Only describes consent. It does not authenticate, read HealthKit or send requests.
struct PrivateReadConsentRequest: Encodable {
    static let version = "chatgpt-health-read-v1"
    static let maximumDuration: TimeInterval = 30 * 86400
    let confirm: String
    let version: String
    let metrics: [String]
    let from: String
    let to: String
    let expiresAt: String

    init(metrics: Set<PrivateReadMetric>, from: Date, to: Date, expiresAt: Date,
         accepted: Bool, now: Date = Date()) throws {
        guard accepted else { throw PrivateReadConsentError.missingConsent }
        guard !metrics.isEmpty else { throw PrivateReadConsentError.missingMetrics }
        guard from.timeIntervalSince1970.isFinite, to.timeIntervalSince1970.isFinite,
              to > from, to <= now,
              to.timeIntervalSince(from) <= Self.maximumDuration else {
            throw PrivateReadConsentError.invalidRange
        }
        guard expiresAt.timeIntervalSince1970.isFinite, expiresAt > now,
              expiresAt.timeIntervalSince(now) <= Self.maximumDuration else {
            throw PrivateReadConsentError.invalidExpiry
        }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        self.confirm = "ALLOW_CHATGPT_HEALTH_READ"
        self.version = Self.version
        self.metrics = metrics.map(\.rawValue).sorted()
        self.from = formatter.string(from: from)
        self.to = formatter.string(from: to)
        self.expiresAt = formatter.string(from: expiresAt)
    }
}


// Local consent rehearsal. Scope changes synchronously invalidate approval, so the UI
// cannot submit a newly edited scope using an earlier checkbox value.
struct PrivateReadConsentDraft {
    static let dayOptions = [1, 7, 14, 30]

    private(set) var metrics: Set<PrivateReadMetric> = []
    private(set) var rangeDays = 7
    private(set) var expiryDays = 7
    private(set) var accepted = false
    private(set) var confirmedRequest: PrivateReadConsentRequest?

    var hasValidScope: Bool {
        !metrics.isEmpty && Self.dayOptions.contains(rangeDays) && Self.dayOptions.contains(expiryDays)
    }

    var canConfirm: Bool {
        hasValidScope && accepted && confirmedRequest == nil
    }

    mutating func setMetric(_ metric: PrivateReadMetric, enabled: Bool) {
        guard metrics.contains(metric) != enabled else { return }
        if enabled { metrics.insert(metric) } else { metrics.remove(metric) }
        invalidateApproval()
    }

    mutating func setRangeDays(_ days: Int) {
        guard rangeDays != days else { return }
        rangeDays = days
        invalidateApproval()
    }

    mutating func setExpiryDays(_ days: Int) {
        guard expiryDays != days else { return }
        expiryDays = days
        invalidateApproval()
    }

    mutating func setAccepted(_ value: Bool) {
        guard confirmedRequest == nil else { return }
        accepted = value && hasValidScope
    }

    // Freeze a fixed UTC interval and expiry at explicit local confirmation.
    // This request remains a rehearsal only and is not sent to any service.
    mutating func confirm(now: Date = Date()) throws {
        guard canConfirm else { throw PrivateReadConsentError.missingConsent }
        let request = try PrivateReadConsentRequest(metrics: metrics,
            from: now.addingTimeInterval(-Double(rangeDays) * 86400), to: now,
            expiresAt: now.addingTimeInterval(Double(expiryDays) * 86400),
            accepted: accepted, now: now)
        confirmedRequest = request
        accepted = false
    }

    private mutating func invalidateApproval() {
        accepted = false
        confirmedRequest = nil
    }
}

import Foundation
import HealthKit
import SwiftUI

enum SummaryPeriod: Int, CaseIterable, Identifiable {
    case today = 1, week = 7, month = 30
    var id: Int { rawValue }
    var title: String {
        switch self {
        case .today: return String(localized: "Today")
        case .week: return String(localized: "Last 7 days")
        case .month: return String(localized: "Last 30 days")
        }
    }

    func window(now: Date = Date(), calendar: Calendar = .current) -> DateInterval {
        let midnight = calendar.startOfDay(for: now)
        let start = calendar.date(byAdding: .day, value: 1 - rawValue, to: midnight) ?? midnight
        return DateInterval(start: start, end: now)
    }
}

enum SummaryAggregation: Equatable {
    case total, average, latest, sleepDuration
}

struct SummaryMetric: Identifiable {
    let metric: HealthMetric
    let aggregation: SummaryAggregation
    var id: String { metric.rawValue }
    var title: String {
        // Full phrases for the supported catalog prevent language-specific
        // adjective order and case rules from leaking into other locales.
        switch (metric, aggregation) {
        case (.steps, .total): return String(localized: "Total steps")
        case (.walkingRunningDistance, .total): return String(localized: "Total walking and running distance")
        case (.activeEnergy, .total): return String(localized: "Total active energy")
        case (.exerciseTime, .total): return String(localized: "Total exercise time")
        case (.heartRate, .average): return String(localized: "Average heart rate")
        case (.restingHeartRate, .average): return String(localized: "Average resting heart rate")
        case (.hrv, .average): return String(localized: "Average heart rate variability (HRV)")
        case (.sleep, .sleepDuration): return String(localized: "Recorded sleep duration")
        case (.weight, .latest): return String(localized: "Latest weight")
        case (.bodyFat, .latest): return String(localized: "Latest body fat percentage")
        default: return metric.title
        }
    }
    static let catalog: [Self] = [
        .init(metric: .steps, aggregation: .total),
        .init(metric: .walkingRunningDistance, aggregation: .total),
        .init(metric: .activeEnergy, aggregation: .total),
        .init(metric: .exerciseTime, aggregation: .total),
        .init(metric: .heartRate, aggregation: .average),
        .init(metric: .restingHeartRate, aggregation: .average),
        .init(metric: .hrv, aggregation: .average),
        .init(metric: .sleep, aggregation: .sleepDuration),
        .init(metric: .weight, aggregation: .latest),
        .init(metric: .bodyFat, aggregation: .latest)
    ]
}

struct SummaryEntry: Identifiable {
    let definition: SummaryMetric
    let value: Double?
    let unit: String
    let readFailed: Bool
    var id: String { definition.id }
}

/// Presentation only. Never use these formatted strings in JSON, CSV, upload
/// bodies or permission transcripts. Values remain in the recorded source unit.
enum SummaryDisplayFormatter {
    static func value(_ value: Double, unit: String, locale: Locale = .current) -> String {
        guard value.isFinite else { return "—" }
        let number = NumberFormatter()
        number.locale = locale
        number.numberStyle = .decimal
        number.minimumFractionDigits = 0
        number.maximumFractionDigits = 2
        number.usesGroupingSeparator = true

        if unit == "%" {
            number.numberStyle = .percent
            number.minimumFractionDigits = 0
            number.maximumFractionDigits = 2
            // HealthKit export values already use 0...100 for percentages.
            return number.string(from: NSNumber(value: value / 100)) ?? "—"
        }

        let dimension: Dimension?
        switch unit {
        case "km": dimension = UnitLength.kilometers
        case "kg": dimension = UnitMass.kilograms
        case "kcal": dimension = UnitEnergy.kilocalories
        case "min": dimension = UnitDuration.minutes
        // Milliseconds remain an unconverted SI symbol, with locale-formatted value.
        default: dimension = nil
        }
        if let dimension {
            let measurement = MeasurementFormatter()
            measurement.locale = locale
            measurement.unitOptions = .providedUnit
            measurement.unitStyle = .short
            measurement.numberFormatter = number
            return measurement.string(from: Measurement(value: value, unit: dimension))
        }
        let formatted = number.string(from: NSNumber(value: value)) ?? "—"
        if unit == "count" { return formatted }
        if unit == "bpm" { return formatted + " " + String(localized: "beats/min") }
        return formatted + " " + unit
    }

    static func interval(_ window: DateInterval, locale: Locale = .current) -> String {
        let formatter = DateIntervalFormatter()
        formatter.locale = locale
        formatter.timeZone = .current
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: window.start, to: window.end)
    }
}

enum SleepSummary {
    /// A union of recorded asleep intervals, clipped to the requested range.
    /// Does not infer missing sleep or try to reconstruct Apple's source priority.
    static func minutes(records: [HealthRecord], window: DateInterval) -> Double? {
        let asleep = Set(["asleepUnspecified", "asleepCore", "asleepDeep", "asleepREM"])
        let intervals = records.compactMap { row -> DateInterval? in
            guard row.metric == HealthMetric.sleep.rawValue, let category = row.category,
                  asleep.contains(category) else { return nil }
            let start = max(row.startDate, window.start)
            let end = min(row.endDate, window.end)
            guard start < end else { return nil }
            return DateInterval(start: start, end: end)
        }.sorted { $0.start < $1.start }
        guard let first = intervals.first else { return nil }
        var start = first.start
        var end = first.end
        var seconds = 0.0
        for interval in intervals.dropFirst() {
            if interval.start <= end {
                end = max(end, interval.end)
            } else {
                seconds += end.timeIntervalSince(start)
                start = interval.start
                end = interval.end
            }
        }
        return (seconds + end.timeIntervalSince(start)) / 60
    }
}

final class HealthSummaryService {
    private let store = HKHealthStore()
    private let rawService = HealthKitService()

    func summarize(_ definitions: [SummaryMetric], window: DateInterval) async throws -> [SummaryEntry] {
        guard window.start < window.end else { throw HealthBridgeError.invalidRange }
        try await rawService.requestReadAccess(to: Set(definitions.map(\.metric)))
        var entries: [SummaryEntry] = []
        for definition in definitions {
            try Task.checkCancellation()
            let label = definition.metric.measurement?.label ?? "min"
            do {
                let value: Double?
                if definition.aggregation == .sleepDuration {
                    let rows = try await rawService.read(metrics: [.sleep], start: window.start, endExclusive: window.end) { _, _ in }
                    if !(rows.readIssues?.isEmpty ?? true) {
                        entries.append(SummaryEntry(definition: definition, value: nil, unit: label, readFailed: true))
                        continue
                    }
                    value = SleepSummary.minutes(records: rows.records, window: window)
                } else {
                    value = try await statistic(definition, window: window)
                }
                entries.append(SummaryEntry(definition: definition, value: value, unit: label, readFailed: false))
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                entries.append(SummaryEntry(definition: definition, value: nil, unit: label, readFailed: true))
            }
        }
        return entries
    }

    private func statistic(_ definition: SummaryMetric, window: DateInterval) async throws -> Double? {
        guard let type = definition.metric.sampleType as? HKQuantityType,
              let measurement = definition.metric.measurement else {
            throw HealthBridgeError.unsupportedMetric(definition.metric.displayTitle)
        }
        let options: HKStatisticsOptions
        switch definition.aggregation {
        case .total: options = .cumulativeSum
        case .average: options = .discreteAverage
        case .latest: options = .mostRecent
        case .sleepDuration: return nil
        }
        let predicate = HKQuery.predicateForSamples(withStart: window.start, end: window.end, options: .strictStartDate)
        return try await withCheckedThrowingContinuation { continuation in
            let query = HKStatisticsQuery(quantityType: type, quantitySamplePredicate: predicate, options: options) {
                _, statistics, error in
                if let error { continuation.resume(throwing: error); return }
                let quantity: HKQuantity?
                switch definition.aggregation {
                case .total: quantity = statistics?.sumQuantity()
                case .average: quantity = statistics?.averageQuantity()
                case .latest: quantity = statistics?.mostRecentQuantity()
                case .sleepDuration: quantity = nil
                }
                guard let quantity, quantity.is(compatibleWith: measurement.unit) else {
                    continuation.resume(returning: nil); return
                }
                let value = quantity.doubleValue(for: measurement.unit) * measurement.multiplier
                continuation.resume(returning: value.isFinite ? value : nil)
            }
            store.execute(query)
        }
    }
}

@MainActor
final class SummaryViewModel: ObservableObject {
    @Published var period: SummaryPeriod = .today { didSet { clear() } }
    @Published var selection: Set<HealthMetric> = Set(SummaryMetric.catalog.map(\.metric)) { didSet { clear() } }
    @Published private(set) var entries: [SummaryEntry] = []
    @Published private(set) var window: DateInterval?
    @Published private(set) var resultID: UUID?
    @Published private(set) var busy = false
    @Published private(set) var error: String?
    private let service = HealthSummaryService()
    private var generation = UUID()

    func clear() {
        generation = UUID()
        resultID = nil
        entries = []
        window = nil
        error = nil
    }

    func refresh() async {
        guard !busy, !selection.isEmpty else { return }
        clear()
        let requestedGeneration = generation
        let range = period.window()
        let definitions = SummaryMetric.catalog.filter { selection.contains($0.metric) }
        busy = true
        defer { busy = false }
        do {
            let results = try await service.summarize(definitions, window: range)
            guard generation == requestedGeneration, !Task.isCancelled else { return }
            window = range
            entries = results
            resultID = requestedGeneration
        } catch {
            guard generation == requestedGeneration else { return }
            self.error = error.localizedDescription
        }
    }
}


/// Explicit, user-initiated sharing of an already computed on-device summary.
/// No HealthKit queries, networking, record identifiers, device names or credentials.
enum LocalSummaryShare {
    private struct Row: Encodable {
        let metric: String
        let value: Double?
        let unit: String
        let status: String
        let aggregation: String
        enum CodingKeys: String, CodingKey { case metric, value, unit, status, aggregation }
        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(metric, forKey: .metric)
            try c.encode(value, forKey: .value)
            try c.encode(unit, forKey: .unit)
            try c.encode(status, forKey: .status)
            try c.encode(aggregation, forKey: .aggregation)
        }
    }
    private struct Payload: Encodable {
        let schemaVersion = 1
        let rangeStart: String
        let rangeEnd: String
        let summaries: [Row]
        let note = "On-device HealthKit summaries of available readings, not a complete medical record. Missing or unreadable values are null. Sleep is the union of recorded asleep intervals; totals may differ from Apple Health."
    }

    static func text(entries: [SummaryEntry], window: DateInterval, selected: Set<PrivateReadMetric>,
                     accepted: Bool) throws -> String {
        guard accepted else { throw HealthBridgeError.missingConsent }
        guard window.start < window.end, !selected.isEmpty else { throw HealthBridgeError.invalidRange }
        let allowed = Set(selected.map(\.rawValue))
        let chosen = entries.filter { allowed.contains($0.id) }
        guard Set(chosen.map(\.id)) == allowed, chosen.count == allowed.count else {
            throw HealthBridgeError.invalidResponse
        }
        let rows = chosen.map { entry -> Row in
            let value = entry.readFailed ? nil : entry.value.flatMap { $0.isFinite ? $0 : nil }
            let aggregation: String
            switch entry.definition.aggregation {
            case .total: aggregation = "HealthKit cumulative sum"
            case .average: aggregation = "HealthKit discrete average"
            case .latest: aggregation = "HealthKit most recent"
            case .sleepDuration: aggregation = "union of recorded asleep intervals"
            }
            return Row(metric: entry.id, value: value, unit: entry.unit,
                       status: entry.readFailed ? "read_failed" : value == nil ? "missing" : "recorded",
                       aggregation: aggregation)
        }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        let payload = Payload(rangeStart: formatter.string(from: window.start),
                              rangeEnd: formatter.string(from: window.end), summaries: rows)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return String(decoding: try encoder.encode(payload), as: UTF8.self)
    }
}


/// A local share approval is bound to one computed result and is consumed on
/// every share attempt, including failed validation. It is never persisted.
struct LocalSummaryShareDraft {
    private(set) var selected: Set<PrivateReadMetric> = []
    private var approvedResultID: UUID?

    mutating func setMetric(_ metric: PrivateReadMetric, enabled: Bool) {
        guard selected.contains(metric) != enabled else { return }
        if enabled { selected.insert(metric) } else { selected.remove(metric) }
        approvedResultID = nil
    }

    mutating func setAccepted(_ accepted: Bool, resultID: UUID?) {
        approvedResultID = accepted && !selected.isEmpty ? resultID : nil
    }

    func canShare(resultID: UUID?) -> Bool {
        guard let resultID else { return false }
        return !selected.isEmpty && approvedResultID == resultID
    }

    mutating func consume(entries: [SummaryEntry], window: DateInterval, resultID: UUID) throws -> String {
        defer { reset() }
        return try LocalSummaryShare.text(entries: entries, window: window,
            selected: selected, accepted: canShare(resultID: resultID))
    }

    mutating func reset() {
        selected = []
        approvedResultID = nil
    }
}

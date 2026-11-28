import Foundation
import HealthKit
import SwiftUI

enum SummaryPeriod: Int, CaseIterable, Identifiable {
    case today = 1, week = 7, month = 30
    var id: Int { rawValue }
    var title: String {
        switch self {
        case .today: return "Bugün"
        case .week: return "7 gün"
        case .month: return "30 gün"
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
        switch aggregation {
        case .total: return "Toplam " + metric.title.lowercased(with: Locale(identifier: "tr"))
        case .average: return "Ortalama " + metric.title.lowercased(with: Locale(identifier: "tr"))
        case .latest: return "Son " + metric.title.lowercased(with: Locale(identifier: "tr"))
        case .sleepDuration: return "Kaydedilen uyku süresi"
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
            throw HealthBridgeError.unsupportedMetric(definition.metric.title)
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
    @Published private(set) var busy = false
    @Published private(set) var error: String?
    private let service = HealthSummaryService()
    private var generation = UUID()

    func clear() {
        generation = UUID()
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
        } catch {
            guard generation == requestedGeneration else { return }
            self.error = error.localizedDescription
        }
    }
}

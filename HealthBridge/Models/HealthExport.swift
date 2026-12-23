import Foundation

struct HealthRecord: Codable, Identifiable, Equatable {
    let id: UUID
    let metric: String
    let startDate: Date
    let endDate: Date
    let value: Double?
    let unit: String?
    let category: String?
    let categoryCode: UInt?
    let sourceName: String
    let sourceBundleIdentifier: String
    let workoutDurationSeconds: Double?
    var details: RecordDetails? = nil
}

// Optional extended fields in schema v2. Measurements use the units in their keys.
struct RecordDetails: Codable, Equatable {
    var measurements: [String: Double]? = nil
    var codes: [String: Int]? = nil
    var codeLists: [String: [Int]]? = nil
    var text: [String: String]? = nil
    var points: [SeriesPoint]? = nil
}

struct SeriesPoint: Codable, Equatable {
    var offsetSeconds: Double
    var latitude: Double? = nil
    var longitude: Double? = nil
    var altitudeMeters: Double? = nil
    var horizontalAccuracyMeters: Double? = nil
    var verticalAccuracyMeters: Double? = nil
    var speedMetersPerSecond: Double? = nil
    var courseDegrees: Double? = nil
    var precededByGap: Bool? = nil
    var microvolts: Double? = nil
    var frequencyHz: Double? = nil
    var leftEarDecibelsHL: Double? = nil
    var rightEarDecibelsHL: Double? = nil
}

struct HealthExport: Codable, Equatable {
    let schemaVersion: Int
    let exportedAt: Date
    let rangeStart: Date
    let rangeEndExclusive: Date
    let selectedMetrics: [String]
    let timeZone: String
    let records: [HealthRecord]
    var readIssues: [String: String]? = nil

    var counts: [String: Int] {
        records.reduce(into: [:]) { $0[$1.metric, default: 0] += 1 }
    }
}

enum ExportFormat: String, CaseIterable, Identifiable {
    case json = "JSON"
    case csv = "CSV"

    var id: String { rawValue }
    var fileExtension: String { rawValue.lowercased() }
    var detail: String {
        switch self {
        case .json: return String(localized: "APIs and structured data")
        case .csv: return String(localized: "Excel, Numbers and spreadsheets")
        }
    }
}

enum HealthBridgeError: LocalizedError {
    case unavailable
    case invalidRange
    case emptySelection
    case noRecords
    case tooManyRecords
    case tooManySeriesPoints
    case incompatibleUnit(String)
    case unsupportedMetric(String)
    case invalidEndpoint
    case syntheticPreviewOnly
    case invalidToken
    case missingConsent
    case invalidResponse
    case httpError(Int)
    case keychainFailure(Int32)

    var errorDescription: String? {
        switch self {
        case .unavailable: return String(localized: "Apple Health is unavailable on this device.")
        case .invalidRange: return String(localized: "The start date cannot be after the end date.")
        case .emptySelection: return String(localized: "Select at least one data type.")
        case .noRecords: return String(localized: "No transferable records were found. Check the date range and Health permissions.")
        case .tooManyRecords: return String(localized: "The 100,000-record limit was exceeded. Reduce the date range or data types and try again; no records were silently omitted.")
        case .tooManySeriesPoints: return String(localized: "The 200,000 series-point limit was exceeded (ECG, GPS or heartbeats). Choose a shorter date range; no series was silently truncated.")
        case .incompatibleUnit(let name): return String(localized: "The measurement unit could not be converted.") + " (" + name + ")"
        case .unsupportedMetric(let name): return String(localized: "This measurement cannot be read on this device.") + " (" + name + ")"
        case .invalidEndpoint: return String(localized: "Enter a valid HTTPS API address. It must not contain a username, password, query or fragment (#).")
        case .syntheticPreviewOnly: return String(localized: "This cloud address is for synthetic test data only. Real health data cannot be sent; use Cloud Preview.")
        case .invalidToken: return String(localized: "The access token contains invalid characters.")
        case .missingConsent: return String(localized: "Confirm the destination service and sharing permission before sending.")
        case .invalidResponse: return String(localized: "No valid HTTP response was received from the server.")
        case .httpError(let code): return String(localized: "Transfer could not be completed. Server response") + ": HTTP " + String(code)
        case .keychainFailure(let code): return String(localized: "The access token could not be processed securely.") + " (" + String(code) + ")"
        }
    }
}

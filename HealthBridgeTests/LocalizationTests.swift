import Foundation
import XCTest
@testable import HealthBridge

final class LocalizationTests: XCTestCase {
    func testMetricSearchMatchesLocalizedLabelsWithoutChangingIdentifiers() {
        let en = Locale(identifier: "en_US")
        let tr = Locale(identifier: "tr_TR")
        XCTAssertTrue(MetricSearch.matches("  HEART  rate ", title: "Resting heart rate", locale: en))
        XCTAssertTrue(MetricSearch.matches("rate heart", title: "Resting heart rate", locale: en))
        XCTAssertFalse(MetricSearch.matches("heart sleep", title: "Resting heart rate", locale: en))
        XCTAssertTrue(MetricSearch.matches("NABIZ", title: "Nabız", locale: tr))
        XCTAssertTrue(MetricSearch.matches("Frequence", title: "Fréquence cardiaque", locale: Locale(identifier: "fr_FR")))
        XCTAssertTrue(MetricSearch.matches("心拍", title: "安静時心拍数", locale: Locale(identifier: "ja_JP")))
        XCTAssertTrue(MetricSearch.matches("   ", title: "Steps", locale: en))
        XCTAssertEqual(HealthMetric.steps.rawValue, "steps")
    }

    func testAutomaticTransferStatusRoundTripsWithoutDisplayText() throws {
        let statuses: [AutomaticSyncDisplayStatus] = [
            .deviceLocked, .grantRequired, .configurationUnreadable, .partialRead,
            .noRecords, .deferredLocked, .acceptedByServer, .interrupted,
            .httpRejected(403), .failed, .historyUnavailable
        ]
        for status in statuses {
            let encoded = try JSONEncoder().encode(status)
            XCTAssertEqual(AutomaticSyncDisplayStatus.restore(encoded), status)
            let serialized = try XCTUnwrap(String(data: encoded, encoding: .utf8))
            XCTAssertFalse(serialized.contains(status.message))
        }
        XCTAssertTrue(AutomaticSyncDisplayStatus.httpRejected(403).message.contains("HTTP 403"))
    }

    func testLegacyOrInvalidStatusCannotBeInterpretedAsNewSuccess() {
        XCTAssertNil(AutomaticSyncDisplayStatus.restore(nil))
        XCTAssertEqual(
            AutomaticSyncDisplayStatus.restore("Sunucu aktarımı kabul etti. Kayıtların işlenmesi alıcıya bağlıdır."),
            .historyUnavailable
        )
        XCTAssertEqual(AutomaticSyncDisplayStatus.restore(Data("invalid".utf8)), .historyUnavailable)
        XCTAssertEqual(AutomaticSyncDisplayStatus.restore(42), .historyUnavailable)
    }

    func testCompiledCatalogIncludesTurkishAndArabicTransferStatus() throws {
        let key = "The server accepted the transfer. Processing the records depends on the recipient."
        let expected = [
            "tr": "Sunucu aktarımı kabul etti. Kayıtların işlenmesi alıcıya bağlıdır.",
            "ar": "قبل الخادم النقل. تعتمد معالجة السجلات على المستلم."
        ]
        for (locale, translation) in expected {
            let path = try XCTUnwrap(Bundle.main.path(forResource: locale, ofType: "lproj"))
            let bundle = try XCTUnwrap(Bundle(path: path))
            XCTAssertEqual(bundle.localizedString(forKey: key, value: nil, table: nil), translation)
        }
    }

    func testSummaryNumbersPreserveRecordedUnitsAndPercentScale() {
        let en = Locale(identifier: "en_US")
        let de = Locale(identifier: "de_DE")
        let englishWeight = SummaryDisplayFormatter.value(83.5, unit: "kg", locale: en)
        XCTAssertTrue(englishWeight.contains("83.5"))
        XCTAssertTrue(englishWeight.contains("kg"))
        XCTAssertFalse(englishWeight.contains("lb"))
        XCTAssertTrue(SummaryDisplayFormatter.value(12.5, unit: "kg", locale: de).contains("12,5"))
        let percentage = SummaryDisplayFormatter.value(25.5, unit: "%", locale: en)
        XCTAssertTrue(percentage.contains("25.5"))
        XCTAssertTrue(percentage.contains("%"))
        XCTAssertEqual(SummaryDisplayFormatter.value(.nan, unit: "kg", locale: en), "—")
    }

    func testCompiledEnglishMeasurementPlural() throws {
        let path = try XCTUnwrap(Bundle.main.path(forResource: "en", ofType: "lproj"))
        let bundle = try XCTUnwrap(Bundle(path: path))
        let locale = Locale(identifier: "en_US")
        let one = 1
        let many = 5
        XCTAssertEqual(String(localized: "\(one) measurements", bundle: bundle, locale: locale), "1 measurement")
        XCTAssertEqual(String(localized: "\(many) measurements", bundle: bundle, locale: locale), "5 measurements")
    }

    func testLocalizedSummaryPresentationDoesNotChangeSharedMachineValues() throws {
        let definition = try XCTUnwrap(SummaryMetric.catalog.first(where: { $0.metric == .weight }))
        let value = 83.5
        let entry = SummaryEntry(definition: definition, value: value, unit: "kg", readFailed: false)
        _ = SummaryDisplayFormatter.value(value, unit: entry.unit, locale: Locale(identifier: "ar"))
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let range = DateInterval(start: start, duration: 3600)
        let payload = try LocalSummaryShare.text(entries: [entry], window: range, selected: [.weight], accepted: true)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any])
        let summaries = try XCTUnwrap(object["summaries"] as? [[String: Any]])
        let first = try XCTUnwrap(summaries.first)
        XCTAssertEqual(first["metric"] as? String, "weight")
        XCTAssertEqual(first["unit"] as? String, "kg")
        XCTAssertEqual(first["value"] as? Double, value)
        XCTAssertEqual(first["status"] as? String, "recorded")
    }

    func testLocalizedDisplayLabelsDoNotChangeExportIdentifiers() {
        XCTAssertEqual(MetricGroup.activity.rawValue, "Aktivite")
        XCTAssertEqual(HealthMetric.steps.rawValue, "steps")
        XCTAssertEqual(HealthMetric.weight.rawValue, "weight")
        XCTAssertEqual(HealthMetric.bodyFat.rawValue, "bodyFat")
        XCTAssertEqual(HealthMetric.steps.measurement?.label, "count")
        XCTAssertEqual(HealthMetric.weight.measurement?.label, "kg")
        XCTAssertEqual(ExportFormat.json.rawValue, "JSON")
        XCTAssertEqual(ExportFormat.csv.fileExtension, "csv")
        for group in MetricGroup.allCases {
            XCTAssertFalse(group.displayTitle.isEmpty)
        }
        XCTAssertFalse(HealthMetric.steps.displayTitle.isEmpty)
    }

    func testCompiledGermanAndArabicMetricLabels() throws {
        let expected = ["de": "Herzfrequenz", "ar": "معدل نبض القلب"]
        for (language, translation) in expected {
            let path = try XCTUnwrap(Bundle.main.path(forResource: language, ofType: "lproj"))
            let bundle = try XCTUnwrap(Bundle(path: path))
            XCTAssertEqual(bundle.localizedString(forKey: "Heart rate", value: nil, table: nil), translation)
        }
    }

    func testCompiledEnglishExportRecordAndSelectionPlurals() throws {
        let path = try XCTUnwrap(Bundle.main.path(forResource: "en", ofType: "lproj"))
        let bundle = try XCTUnwrap(Bundle(path: path))
        let locale = Locale(identifier: "en_US")
        let one = 1
        let three = 3
        XCTAssertEqual(String(localized: "\(one) records", bundle: bundle, locale: locale), "1 record")
        XCTAssertEqual(String(localized: "\(three) records", bundle: bundle, locale: locale), "3 records")
        XCTAssertEqual(String(localized: "\(one) data types selected", bundle: bundle, locale: locale), "1 data type selected")
        XCTAssertEqual(String(localized: "\(three) data types selected", bundle: bundle, locale: locale), "3 data types selected")
    }

    func testLocalizedApplicationErrorsPreserveDiagnosticCodes() throws {
        let http = try XCTUnwrap(HealthBridgeError.httpError(403).errorDescription)
        XCTAssertTrue(http.contains("HTTP 403"))
        let keychain = try XCTUnwrap(HealthBridgeError.keychainFailure(-25300).errorDescription)
        XCTAssertTrue(keychain.contains("-25300"))
        let metric = try XCTUnwrap(HealthBridgeError.unsupportedMetric("fixture").errorDescription)
        XCTAssertTrue(metric.contains("fixture"))
    }

    func testCompiledGermanAndArabicConnectionLabels() throws {
        let expected = ["de": "Verbindung speichern", "ar": "حفظ الاتصال"]
        for (language, translation) in expected {
            let path = try XCTUnwrap(Bundle.main.path(forResource: language, ofType: "lproj"))
            let bundle = try XCTUnwrap(Bundle(path: path))
            XCTAssertEqual(bundle.localizedString(forKey: "Save connection", value: nil, table: nil), translation)
        }
    }
    func testCompiledPrivacyAndSyntheticPreviewLabels() throws {
        for language in ["en", "tr", "de", "fr", "es", "it", "pt-BR", "ar", "ja", "zh-Hans"] {
            let path = try XCTUnwrap(Bundle.main.path(forResource: language, ofType: "lproj"))
            let bundle = try XCTUnwrap(Bundle(path: path))
            for key in ["Privacy policy", "Not available yet", "Send synthetic records"] {
                XCTAssertNotEqual(bundle.localizedString(forKey: key, value: "__missing__", table: nil), "__missing__")
            }
        }
    }
    func testAllMetricDisplayLabelsAndPrivateIdentifiers() throws {
        for metric in HealthMetric.allCases { XCTAssertFalse(metric.displayTitle.isEmpty) }
        XCTAssertEqual(PrivateReadMetric.allCases.map(\.rawValue), ["steps", "weight", "sleep"])
        for metric in PrivateReadMetric.allCases { XCTAssertFalse(metric.displayTitle.isEmpty) }
        let path = try XCTUnwrap(Bundle.main.path(forResource: "en", ofType: "lproj"))
        let bundle = try XCTUnwrap(Bundle(path: path))
        let locale = Locale(identifier: "en_US")
        let one = 1
        let seven = 7
        XCTAssertEqual(String(localized: "\(one) days", bundle: bundle, locale: locale), "1 day")
        XCTAssertEqual(String(localized: "\(seven) days", bundle: bundle, locale: locale), "7 days")
    }

    func testCompiledAdvancedMetricAndRehearsalLabels() throws {
        let expected = [("de", "Vorhofflimmerlast", "Beispielberechtigung bestätigen"), ("ar", "عبء الرجفان الأذيني", "الموافقة على الإذن النموذجي")]
        for (language, metric, approval) in expected {
            let path = try XCTUnwrap(Bundle.main.path(forResource: language, ofType: "lproj"))
            let bundle = try XCTUnwrap(Bundle(path: path))
            XCTAssertEqual(bundle.localizedString(forKey: "Atrial fibrillation burden", value: nil, table: nil), metric)
            XCTAssertEqual(bundle.localizedString(forKey: "Approve sample permission", value: nil, table: nil), approval)
        }
    }

    func testBlankEndpointDoesNotRequireKeychain() throws {
        // No Keychain operation/data is required by this regression test.
        XCTAssertEqual(try TokenVault.load(endpoint: ""), "")
        XCTAssertEqual(try TokenVault.load(endpoint: " \n\t "), "")
    }

    func testPrimaryActionNominalContrast() {
        // The native borderedProminent style uses white text; compare the
        // design token to white and the dark grouped-card background.
        func luminance(_ channels: [Double]) -> Double {
            let values = channels.map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
            return 0.2126 * values[0] + 0.7152 * values[1] + 0.0722 * values[2]
        }
        let rgb = HBDesign.primaryActionRGB
        let fill = luminance([rgb.red, rgb.green, rgb.blue])
        let darkCard = luminance([28.0 / 255, 28.0 / 255, 30.0 / 255])
        XCTAssertGreaterThanOrEqual(1.05 / (fill + 0.05), 4.5)
        XCTAssertGreaterThanOrEqual((fill + 0.05) / (darkCard + 0.05), 3.0)
        let lightCopy = HBDesign.secondaryTextRGB(dark: false)
        let darkCopy = HBDesign.secondaryTextRGB(dark: true)
        let lightCopyLuminance = luminance([lightCopy.red, lightCopy.green, lightCopy.blue])
        let darkCopyLuminance = luminance([darkCopy.red, darkCopy.green, darkCopy.blue])
        let lightGrouped = luminance([242.0 / 255, 242.0 / 255, 247.0 / 255])
        XCTAssertGreaterThanOrEqual(1.05 / (lightCopyLuminance + 0.05), 4.5)
        XCTAssertGreaterThanOrEqual((lightGrouped + 0.05) / (lightCopyLuminance + 0.05), 4.5)
        XCTAssertGreaterThanOrEqual((darkCopyLuminance + 0.05) / (darkCard + 0.05), 4.5)

    }

    // Verify packaged resources, not only the source catalog. This does not
    // establish the accuracy of medical or privacy translations.
    func testCompiledConsentAndPermissionPurposeResourcesAcrossAllLocales() throws {
        let languages = ["en", "tr", "de", "fr", "es", "it", "pt-BR", "ar", "ja", "zh-Hans"]
        let consentKeys = [
            "I confirm that this destination is a health or fitness service and consent to its processing of my selected health data.",
            "I confirm that this destination is a health or fitness service and consent to sending the listed data regularly.",
            "I want to share the selected summary.",
            "I consent to sending these three synthetic records to the test server.",
            "Do not share invitation codes or access tokens in chat."
        ]
        let englishPurposes = [
            "NSHealthShareUsageDescription": "Read access is required to preview your selected Apple Health records, export them as CSV/JSON, or send them only to a health service you approve.",
            "NSHealthUpdateUsageDescription": "HealthBridge uses Health access to preview and export the health records you select. It does not modify health records or write new ones."
        ]
        for language in languages {
            let path = try XCTUnwrap(Bundle.main.path(forResource: language, ofType: "lproj"))
            let bundle = try XCTUnwrap(Bundle(path: path))
            for key in consentKeys {
                let localized = bundle.localizedString(forKey: key, value: "__missing__", table: nil)
                XCTAssertNotEqual(localized, "__missing__", "\(language): \(key)")
                XCTAssertFalse(localized.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if language == "en" {
                    XCTAssertEqual(localized, key)
                } else {
                    XCTAssertNotEqual(localized, key, "\(language): unexpected English fallback")
                }
            }
            for (key, english) in englishPurposes {
                let localized = bundle.localizedString(forKey: key, value: "__missing__", table: "InfoPlist")
                XCTAssertNotEqual(localized, "__missing__", "\(language): \(key)")
                XCTAssertNotEqual(localized, key)
                XCTAssertFalse(localized.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if language == "en" {
                    XCTAssertEqual(localized, english)
                } else {
                    XCTAssertNotEqual(localized, english, "\(language): unexpected English permission fallback")
                }
            }
            XCTAssertNotEqual(
                bundle.localizedString(forKey: "NSHealthShareUsageDescription", value: "__missing__", table: "InfoPlist"),
                bundle.localizedString(forKey: "NSHealthUpdateUsageDescription", value: "__missing__", table: "InfoPlist")
            )
        }
    }
}

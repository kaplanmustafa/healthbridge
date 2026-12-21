import Foundation
import XCTest
@testable import HealthBridge

final class LocalizationTests: XCTestCase {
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
}

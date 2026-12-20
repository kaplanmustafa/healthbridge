import XCTest
import HealthKit
@testable import HealthBridge

final class ExportTests: XCTestCase {
    private func fixture(source: String = "Kaynak, \"A\"") -> HealthExport {
        let start = Date(timeIntervalSince1970: 1_700_000_000.125)
        let record = HealthRecord(id: UUID(), metric: "steps", startDate: start,
                                  endDate: start.addingTimeInterval(60), value: 123, unit: "count",
                                  category: nil, categoryCode: nil, sourceName: source,
                                  sourceBundleIdentifier: "example.device", workoutDurationSeconds: nil)
        return HealthExport(schemaVersion: 1, exportedAt: start, rangeStart: start,
                            rangeEndExclusive: start.addingTimeInterval(86400),
                            selectedMetrics: ["steps"], timeZone: "Europe/Istanbul", records: [record])
    }

    func testPrivateReadConsentMatchesBackendContract() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let start = now.addingTimeInterval(-7 * 86400)
        let expires = now.addingTimeInterval(7 * 86400)
        let consent = try PrivateReadConsentRequest(metrics: [.sleep, .steps], from: start, to: now,
            expiresAt: expires, accepted: true, now: now)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(consent)) as? [String: Any])
        XCTAssertEqual(Set(json.keys), Set(["confirm", "version", "metrics", "from", "to", "expiresAt"]))
        XCTAssertEqual(json["confirm"] as? String, "ALLOW_CHATGPT_HEALTH_READ")
        XCTAssertEqual(json["version"] as? String, "chatgpt-health-read-v1")
        XCTAssertEqual(json["metrics"] as? [String], ["sleep", "steps"])
        XCTAssertTrue((json["to"] as? String)?.hasSuffix("Z") == true)
        for (metrics, from, to, expiry, accepted) in [
            (Set<PrivateReadMetric>(), start, now, expires, true),
            (Set([PrivateReadMetric.steps]), start, now, expires, false),
            (Set([PrivateReadMetric.steps]), now, start, expires, true),
            (Set([PrivateReadMetric.steps]), now.addingTimeInterval(-31 * 86400), now, expires, true),
            (Set([PrivateReadMetric.steps]), start, now.addingTimeInterval(1), expires, true),
            (Set([PrivateReadMetric.steps]), start, now, now, true),
            (Set([PrivateReadMetric.steps]), start, now, now.addingTimeInterval(31 * 86400), true)
        ] {
            XCTAssertThrowsError(try PrivateReadConsentRequest(metrics: metrics, from: from, to: to,
                expiresAt: expiry, accepted: accepted, now: now))
        }
    }

    func testPrivateConsentExactMaximumAndNonFiniteDates() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let maximum = PrivateReadConsentRequest.maximumDuration
        let start = now.addingTimeInterval(-maximum)
        let expiry = now.addingTimeInterval(maximum)
        XCTAssertNoThrow(try PrivateReadConsentRequest(metrics: [.steps], from: start,
            to: now, expiresAt: expiry, accepted: true, now: now))
        XCTAssertThrowsError(try PrivateReadConsentRequest(metrics: [.steps],
            from: start.addingTimeInterval(-1), to: now, expiresAt: expiry, accepted: true, now: now))
        XCTAssertThrowsError(try PrivateReadConsentRequest(metrics: [.steps],
            from: start, to: now, expiresAt: expiry.addingTimeInterval(1), accepted: true, now: now))
        for invalid in [Date(timeIntervalSince1970: .infinity), Date(timeIntervalSince1970: -.infinity)] {
            XCTAssertThrowsError(try PrivateReadConsentRequest(metrics: [.steps],
                from: invalid, to: now, expiresAt: expiry, accepted: true, now: now))
            XCTAssertThrowsError(try PrivateReadConsentRequest(metrics: [.steps],
                from: start, to: invalid, expiresAt: expiry, accepted: true, now: now))
            XCTAssertThrowsError(try PrivateReadConsentRequest(metrics: [.steps],
                from: start, to: now, expiresAt: invalid, accepted: true, now: now))
        }
    }

    func testPrivateConsentDraftRequiresFreshApprovalForScopeChanges() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        var draft = PrivateReadConsentDraft()
        draft.setAccepted(true)
        XCTAssertFalse(draft.canConfirm)
        draft.setMetric(.steps, enabled: true)
        XCTAssertFalse(draft.canConfirm)
        draft.setAccepted(true)
        XCTAssertTrue(draft.canConfirm)

        draft.setMetric(.weight, enabled: true)
        XCTAssertFalse(draft.accepted)
        XCTAssertThrowsError(try draft.confirm(now: now))
        draft.setAccepted(true)
        draft.setRangeDays(14)
        XCTAssertFalse(draft.canConfirm)
        draft.setAccepted(true)
        draft.setExpiryDays(30)
        XCTAssertFalse(draft.canConfirm)
        draft.setAccepted(true)
        draft.setMetric(.steps, enabled: false)
        XCTAssertFalse(draft.canConfirm)
        draft.setAccepted(true)
        try draft.confirm(now: now)
        XCTAssertEqual(draft.confirmedRequest?.metrics, ["weight"])
        XCTAssertFalse(draft.canConfirm)
        draft.setAccepted(true)
        XCTAssertThrowsError(try draft.confirm(now: now.addingTimeInterval(60)))

        draft.setRangeDays(7)
        XCTAssertNil(draft.confirmedRequest)
        XCTAssertFalse(draft.canConfirm)
        draft.setAccepted(true)
        draft.setRangeDays(31)
        draft.setAccepted(true)
        XCTAssertFalse(draft.canConfirm)
        XCTAssertThrowsError(try draft.confirm(now: now))
    }

    func testPrivateConsentDraftFreezesRequestedWindowAndExpiry() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        var draft = PrivateReadConsentDraft()
        draft.setMetric(.sleep, enabled: true)
        draft.setRangeDays(1)
        draft.setExpiryDays(30)
        draft.setAccepted(true)
        try draft.confirm(now: now)
        let request = try XCTUnwrap(draft.confirmedRequest)
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        XCTAssertEqual(formatter.date(from: request.from), now.addingTimeInterval(-86400))
        XCTAssertEqual(formatter.date(from: request.to), now)
        XCTAssertEqual(formatter.date(from: request.expiresAt), now.addingTimeInterval(30 * 86400))
        XCTAssertThrowsError(try draft.confirm(now: now.addingTimeInterval(1)))
        XCTAssertEqual(draft.confirmedRequest?.to, request.to)
        draft.setMetric(.sleep, enabled: false)
        XCTAssertNil(draft.confirmedRequest)
        XCTAssertFalse(draft.hasValidScope)
        draft.setAccepted(true)
        XCTAssertFalse(draft.accepted)
        draft = PrivateReadConsentDraft()
        XCTAssertTrue(draft.metrics.isEmpty)
        XCTAssertNil(draft.confirmedRequest)
        XCTAssertEqual(draft.rangeDays, 7)
        XCTAssertEqual(draft.expiryDays, 7)
    }

    func testEnrollmentRehearsalConsumesInvitationAndRequiresFreshConsent() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        var flow = PrivateEnrollmentRehearsal()
        flow.redeem(now: now)
        XCTAssertEqual(flow.stage, .idle)
        flow.issue(now: now)
        flow.claim(now: now)
        XCTAssertEqual(flow.stage, .invited)
        flow.redeem(now: now.addingTimeInterval(599))
        XCTAssertEqual(flow.stage, .enrolled)
        flow.redeem(now: now.addingTimeInterval(600))
        XCTAssertEqual(flow.stage, .enrolled)
        flow.claim(now: now.addingTimeInterval(601))
        XCTAssertEqual(flow.stage, .consenting)
        XCTAssertThrowsError(try flow.approve(now: now.addingTimeInterval(602)))
        flow.setMetric(.steps, enabled: true)
        flow.setAccepted(true)
        XCTAssertTrue(flow.draft.canConfirm)
        flow.setRangeDays(14)
        XCTAssertFalse(flow.draft.canConfirm)
        flow.setAccepted(true)
        try flow.approve(now: now.addingTimeInterval(603))
        XCTAssertEqual(flow.stage, .approved)
        XCTAssertThrowsError(try flow.approve(now: now.addingTimeInterval(604)))
        flow.reset()
        XCTAssertEqual(flow.stage, .idle)
        XCTAssertTrue(flow.draft.metrics.isEmpty)
        XCTAssertNil(flow.draft.confirmedRequest)
    }

    func testEnrollmentRehearsalExpiresAtInvitationSessionAndPairingBoundaries() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        var flow = PrivateEnrollmentRehearsal()
        flow.issue(now: now)
        flow.redeem(now: now.addingTimeInterval(600))
        XCTAssertEqual(flow.stage, .expired)
        flow.issue(now: now)
        flow.redeem(now: now)
        flow.refresh(now: now.addingTimeInterval(900))
        XCTAssertEqual(flow.stage, .expired)
        flow.issue(now: now)
        flow.redeem(now: now)
        flow.claim(now: now)
        flow.setMetric(.weight, enabled: true)
        flow.setAccepted(true)
        XCTAssertThrowsError(try flow.approve(now: now.addingTimeInterval(600)))
        XCTAssertEqual(flow.stage, .expired)
        XCTAssertTrue(flow.draft.metrics.isEmpty)
        XCTAssertFalse(flow.draft.accepted)
        flow.issue(now: now)
        flow.redeem(now: now)
        flow.claim(now: now.addingTimeInterval(899))
        flow.setMetric(.sleep, enabled: true)
        flow.setAccepted(true)
        XCTAssertThrowsError(try flow.approve(now: now.addingTimeInterval(900)))
        XCTAssertEqual(flow.stage, .expired)
        flow.issue(now: now)
        flow.redeem(now: now)
        flow.claim(now: now)
        flow.setMetric(.sleep, enabled: true)
        flow.setAccepted(true)
        flow.reset()
        XCTAssertThrowsError(try flow.approve(now: now))
        XCTAssertEqual(flow.stage, .idle)
    }

    func testPrivatePairingTransportUsesOnlyApprovedOrigin() throws {
        XCTAssertThrowsError(try PrivatePairingClient())
        for origin in ["http://private.example.org", CloudPreviewClient.origin,
                       "https://private.example.org/path", "https://private.example.org:443",
                       "https://private.example.org?x=1", "https://a:b@private.example.org",
                       "https://private.example.org.", "https://private.example.org#x",
                       "https://ep-super-math-bgo408yd.neonauth.c-9.eu-central-1.aws.neon.tech"] {
            XCTAssertThrowsError(try PrivatePairingClient.validOrigin(origin), origin)
        }
        let origin = try PrivatePairingClient.validOrigin("https://private.example.org")
        let token = "hbp_" + String(repeating: "a", count: 43)
        let request = try PrivatePairingClient.request(origin: origin, action: .begin,
            token: token, body: PrivatePairingClient.EmptyBody())
        XCTAssertEqual(request.url?.absoluteString, "https://private.example.org/v1/private/pairing/begin")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer " + token)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(request.httpBody)) as? [String: Any])
        XCTAssertTrue(json.isEmpty)
        for invalid in ["", token + "\n", token + " ", "hbp_short", "hb_" + String(repeating: "a", count: 43), "Bearer " + token] {
            XCTAssertThrowsError(try PrivatePairingClient.request(origin: origin, action: .begin,
                token: invalid, body: PrivatePairingClient.EmptyBody()))
        }
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let consent = try PrivateReadConsentRequest(metrics: [.weight], from: now.addingTimeInterval(-86400),
            to: now, expiresAt: now.addingTimeInterval(86400), accepted: true, now: now)
        let id = UUID().uuidString.lowercased()
        let proof = String(repeating: "b", count: 43)
        let confirm = try PrivatePairingClient.request(origin: origin, action: .confirm, token: token,
            body: PrivatePairingClient.Confirmation(id: id, proof: proof, consent: consent))
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(confirm.httpBody)) as? [String: Any])
        XCTAssertEqual(Set(body.keys), Set(["id", "proof", "consent"]))
        XCTAssertEqual(body["proof"] as? String, proof)
        XCTAssertFalse(String(decoding: try XCTUnwrap(confirm.httpBody), as: UTF8.self).contains(token))
        XCTAssertFalse(PrivatePairingClient.validSecret(proof + "\n"))
    }

    func testPrivateEnrollmentSecretFormatBoundaries() {
        for valid in [String(repeating: "a", count: 43), String(repeating: "Z", count: 43),
                      String(repeating: "0", count: 41) + "-_"] {
            XCTAssertTrue(PrivatePairingClient.validSecret(valid))
        }
        for invalid in ["", String(repeating: "a", count: 42), String(repeating: "a", count: 44),
                        String(repeating: "a", count: 42) + "=",
                        String(repeating: "a", count: 42) + "/",
                        String(repeating: "a", count: 42) + " ",
                        String(repeating: "a", count: 41) + "é"] {
            XCTAssertFalse(PrivatePairingClient.validSecret(invalid))
        }
    }

    func testPrivatePairingLifecycleRejectsStaleResponsesAndExpires() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let data = try JSONSerialization.data(withJSONObject: [
            "token": "hbp_" + String(repeating: "a", count: 43),
            "scope": "pairing-only",
            "expiresAt": formatter.string(from: now.addingTimeInterval(900))
        ])
        let receipt = try PrivatePairingClient.validateSession(data, now: now)
        var state = PrivatePairingSessionState()
        XCTAssertEqual(state.phase, .idle)
        XCTAssertNil(state.usableToken(now: now))
        let first = state.start()
        state.cancel()
        state.complete(first, receipt: receipt, now: now)
        XCTAssertEqual(state.phase, .cancelled)
        XCTAssertNil(state.usableToken(now: now))
        let second = state.start()
        let third = state.start()
        state.complete(second, receipt: receipt, now: now)
        state.fail(second)
        XCTAssertEqual(state.phase, .redeeming)
        state.complete(third, receipt: receipt, now: now)
        XCTAssertEqual(state.phase, .active)
        XCTAssertEqual(state.usableToken(now: now), receipt.token)
        XCTAssertNil(state.usableToken(now: now.addingTimeInterval(900)))
        XCTAssertEqual(state.phase, .expired)
        let fourth = state.start()
        state.complete(fourth, receipt: receipt, now: now.addingTimeInterval(900))
        XCTAssertEqual(state.phase, .failed)
        XCTAssertNil(state.usableToken(now: now))
        let fifth = state.start()
        state.fail(fifth)
        state.complete(fifth, receipt: receipt, now: now)
        XCTAssertEqual(state.phase, .failed)
    }

    func testPrivatePairingStateRejectsStaleResponsesAndExpires() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let token = "hbp_" + String(repeating: "a", count: 43)
        let data = try JSONSerialization.data(withJSONObject: [
            "token": token, "scope": "pairing-only",
            "expiresAt": formatter.string(from: now.addingTimeInterval(900))
        ])
        let receipt = try PrivatePairingClient.validateSession(data, now: now)
        var state = PrivatePairingSessionState()
        XCTAssertEqual(state.phase, .idle)
        let first = state.start()
        state.cancel()
        state.complete(first, receipt: receipt, now: now)
        XCTAssertEqual(state.phase, .cancelled)
        XCTAssertNil(state.usableToken(now: now))
        let second = state.start()
        let third = state.start()
        state.complete(second, receipt: receipt, now: now)
        state.fail(second)
        XCTAssertEqual(state.phase, .redeeming)
        state.complete(third, receipt: receipt, now: now)
        XCTAssertEqual(state.phase, .active)
        XCTAssertEqual(state.usableToken(now: now.addingTimeInterval(899)), token)
        XCTAssertNil(state.usableToken(now: now.addingTimeInterval(900)))
        XCTAssertEqual(state.phase, .expired)
        XCTAssertNil(state.usableToken(now: now))
        let fourth = state.start()
        state.fail(fourth)
        XCTAssertEqual(state.phase, .failed)
        state.complete(fourth, receipt: receipt, now: now)
        XCTAssertNil(state.usableToken(now: now))
        let fifth = state.start()
        state.complete(fifth, receipt: receipt, now: now.addingTimeInterval(900))
        XCTAssertEqual(state.phase, .failed)
    }

    func testPrivateSessionReceiptBecomesUnusableWithoutRedemption() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let data = try JSONSerialization.data(withJSONObject: [
            "token": "hbp_" + String(repeating: "a", count: 43),
            "scope": "pairing-only",
            "expiresAt": formatter.string(from: now.addingTimeInterval(900))
        ])
        let session = try PrivatePairingClient.validateSession(data, now: now)
        XCTAssertTrue(session.isUsable(at: now))
        XCTAssertTrue(session.isUsable(at: now.addingTimeInterval(899)))
        XCTAssertFalse(session.isUsable(at: now.addingTimeInterval(900)))
        XCTAssertFalse(session.isUsable(at: now.addingTimeInterval(901)))
    }

    func testPrivateEnrollmentSessionExpiryBoundaries() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let token = "hbp_" + String(repeating: "a", count: 43)
        func receipt(_ seconds: Double) throws -> Data {
            try JSONSerialization.data(withJSONObject: ["token": token, "scope": "pairing-only",
                "expiresAt": formatter.string(from: now.addingTimeInterval(seconds))])
        }
        XCTAssertNoThrow(try PrivatePairingClient.validateSession(receipt(1), now: now))
        XCTAssertNoThrow(try PrivatePairingClient.validateSession(receipt(910), now: now))
        XCTAssertThrowsError(try PrivatePairingClient.validateSession(receipt(911), now: now))
        XCTAssertThrowsError(try PrivatePairingClient.validateSession(receipt(-1), now: now))
        XCTAssertThrowsError(try PrivatePairingClient.validateSession(receipt(1), now: now.addingTimeInterval(1)))
    }

    func testPrivateEnrollmentRequestAndSessionValidation() throws {
        let origin = try PrivatePairingClient.validOrigin("https://private.example.org")
        let code = String(repeating: "a", count: 43)
        let token = "hbp_" + String(repeating: "b", count: 43)
        let request = try PrivatePairingClient.request(origin: origin, action: .redeem,
            token: nil, body: PrivatePairingClient.EnrollmentBody(code: code))
        XCTAssertEqual(request.url?.absoluteString, "https://private.example.org/v1/private/pairing/enrollment/redeem")
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(request.httpBody)) as? [String: Any])
        XCTAssertEqual(Set(body.keys), Set(["code"]))
        XCTAssertEqual(body["code"] as? String, code)
        XCTAssertThrowsError(try PrivatePairingClient.request(origin: origin, action: .redeem,
            token: token, body: PrivatePairingClient.EnrollmentBody(code: code)))
        XCTAssertThrowsError(try PrivatePairingClient.request(origin: origin, action: .begin,
            token: nil, body: PrivatePairingClient.EmptyBody()))
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        func data(_ credential: String, _ scope: String, _ seconds: Double) throws -> Data {
            try JSONSerialization.data(withJSONObject: ["token": credential, "scope": scope,
                "expiresAt": formatter.string(from: now.addingTimeInterval(seconds))])
        }
        XCTAssertEqual(try PrivatePairingClient.validateSession(data(token, "pairing-only", 900), now: now).token, token)
        XCTAssertThrowsError(try PrivatePairingClient.validateSession(data(token, "manage", 900), now: now))
        XCTAssertThrowsError(try PrivatePairingClient.validateSession(data("hb_" + code, "pairing-only", 900), now: now))
        XCTAssertThrowsError(try PrivatePairingClient.validateSession(data(token, "pairing-only", 0), now: now))
        XCTAssertThrowsError(try PrivatePairingClient.validateSession(data(token, "pairing-only", 3600), now: now))
    }

    func testPrivatePairingReceiptRejectsExpiredOrInvalidSecret() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let code = String(repeating: "a", count: 43)
        let id = UUID()
        func receipt(_ secret: String, _ seconds: Double) throws -> Data {
            try JSONSerialization.data(withJSONObject: ["id": id.uuidString, "code": secret,
                "expiresAt": formatter.string(from: now.addingTimeInterval(seconds))])
        }
        XCTAssertEqual(try PrivatePairingClient.validateBegin(receipt(code, 600), now: now).id, id)
        XCTAssertThrowsError(try PrivatePairingClient.validateBegin(receipt(code, 0), now: now))
        XCTAssertThrowsError(try PrivatePairingClient.validateBegin(receipt(code, 3600), now: now))
        XCTAssertThrowsError(try PrivatePairingClient.validateBegin(receipt("invalid", 600), now: now))
    }

    func testLocalSummaryShareRequiresConsentAndOnlySelectedMetrics() throws {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let range = DateInterval(start: start, duration: 86400)
        let entries = [
            SummaryEntry(definition: .init(metric: .steps, aggregation: .total), value: 350, unit: "count", readFailed: false),
            SummaryEntry(definition: .init(metric: .weight, aggregation: .latest), value: nil, unit: "kg", readFailed: false),
            SummaryEntry(definition: .init(metric: .sleep, aggregation: .sleepDuration), value: 60, unit: "min", readFailed: true),
            SummaryEntry(definition: .init(metric: .heartRate, aggregation: .average), value: 80, unit: "bpm", readFailed: false)
        ]
        XCTAssertThrowsError(try LocalSummaryShare.text(entries: entries, window: range, selected: [.steps], accepted: false))
        XCTAssertThrowsError(try LocalSummaryShare.text(entries: entries, window: range, selected: [], accepted: true))
        XCTAssertThrowsError(try LocalSummaryShare.text(entries: [entries[0]], window: range, selected: [.weight], accepted: true))
        let text = try LocalSummaryShare.text(entries: entries, window: range, selected: [.steps, .weight, .sleep], accepted: true)
        let data = try XCTUnwrap(text.data(using: .utf8))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let rows = try XCTUnwrap(object["summaries"] as? [[String: Any]])
        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(rows[0]["value"] as? Double, 350)
        XCTAssertTrue(rows[1]["value"] is NSNull)
        XCTAssertTrue(rows[2]["value"] is NSNull)
        XCTAssertEqual(rows[2]["status"] as? String, "read_failed")
        XCTAssertFalse(text.contains("heartRate"))
        XCTAssertFalse(text.contains("sourceBundleIdentifier"))
        XCTAssertFalse(text.contains("record_id"))
        let onlySteps = try LocalSummaryShare.text(entries: entries, window: range, selected: [.steps], accepted: true)
        XCTAssertFalse(onlySteps.contains("\"weight\""))
        XCTAssertFalse(onlySteps.contains("\"sleep\""))
    }

    func testLocalSummaryShareApprovalIsSingleUseAndBoundToResult() throws {
        let range = DateInterval(start: Date(timeIntervalSince1970: 1_700_000_000), duration: 86400)
        let resultID = UUID()
        let otherResultID = UUID()
        let entry = SummaryEntry(definition: .init(metric: .steps, aggregation: .total),
            value: 350, unit: "count", readFailed: false)
        var draft = LocalSummaryShareDraft()
        draft.setAccepted(true, resultID: resultID)
        XCTAssertFalse(draft.canShare(resultID: resultID))
        draft.setMetric(.steps, enabled: true)
        draft.setAccepted(true, resultID: resultID)
        XCTAssertTrue(draft.canShare(resultID: resultID))
        XCTAssertFalse(draft.canShare(resultID: otherResultID))
        XCTAssertFalse(draft.canShare(resultID: nil))
        XCTAssertThrowsError(try draft.consume(entries: [entry], window: range, resultID: otherResultID))
        XCTAssertTrue(draft.selected.isEmpty)
        XCTAssertFalse(draft.canShare(resultID: resultID))

        draft.setMetric(.steps, enabled: true)
        draft.setAccepted(true, resultID: resultID)
        XCTAssertNoThrow(try draft.consume(entries: [entry], window: range, resultID: resultID))
        XCTAssertTrue(draft.selected.isEmpty)
        XCTAssertFalse(draft.canShare(resultID: resultID))
        XCTAssertThrowsError(try draft.consume(entries: [entry], window: range, resultID: resultID))
    }

    func testLocalSummaryShareScopeChangeAndFailedValidationRequireNewApproval() throws {
        let range = DateInterval(start: Date(timeIntervalSince1970: 1_700_000_000), duration: 86400)
        let resultID = UUID()
        var draft = LocalSummaryShareDraft()
        draft.setMetric(.steps, enabled: true)
        draft.setAccepted(true, resultID: resultID)
        draft.setMetric(.weight, enabled: true)
        XCTAssertFalse(draft.canShare(resultID: resultID))
        draft.setAccepted(true, resultID: resultID)
        XCTAssertThrowsError(try draft.consume(entries: [], window: range, resultID: resultID))
        XCTAssertFalse(draft.canShare(resultID: resultID))
        XCTAssertTrue(draft.selected.isEmpty)

        draft.setMetric(.sleep, enabled: true)
        draft.setAccepted(true, resultID: resultID)
        draft.reset()
        XCTAssertFalse(draft.canShare(resultID: resultID))
        XCTAssertTrue(draft.selected.isEmpty)
    }

    func testJSONSchemaAndRecords() throws {
        let export = fixture()
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: ExportService.json(export)) as? [String: Any])
        XCTAssertEqual(json["schemaVersion"] as? Int, 1)
        XCTAssertEqual(json["timeZone"] as? String, "Europe/Istanbul")
        let records = try XCTUnwrap(json["records"] as? [[String: Any]])
        XCTAssertEqual(records.count, 1)
        XCTAssertEqual(records.first?["value"] as? Double, 123)
        XCTAssertTrue((records.first?["startDate"] as? String)?.contains(".125Z") == true)
        XCTAssertEqual(export.counts["steps"], 1)
    }

    func testCSVQuotingAndBOM() throws {
        let csv = try ExportService.csv(fixture())
        XCTAssertEqual(Array(csv.prefix(3)), [0xEF, 0xBB, 0xBF])
        let text = try XCTUnwrap(String(data: csv, encoding: .utf8))
        XCTAssertTrue(text.contains("\"Kaynak, \"\"A\"\"\""))
        XCTAssertTrue(text.contains("\"123.0\",\"count\""))
    }

    func testSpreadsheetSourceFormulaProtection() throws {
        let csv = try ExportService.csv(fixture(source: "=HYPERLINK(1)"))
        let text = try XCTUnwrap(String(data: csv, encoding: .utf8))
        XCTAssertTrue(text.contains("\"'=HYPERLINK(1)\""))
        XCTAssertEqual(ExportService.safeSpreadsheetText("  +1"), "'  +1")
    }

    func testEndpointsMustBeHTTPSWithoutEmbeddedCredentialsOrQueries() {
        XCTAssertNoThrow(try EndpointValidator.url(from: "https://example.org/health"))
        for address in ["http://example.org/health", "ftp://example.org", "https://", "https://a:b@example.org", "https://example.org/path?secret=1", "https://example.org/path#part"] {
            XCTAssertThrowsError(try EndpointValidator.url(from: address), address)
        }
    }

    func testConsentRequiredBeforeNetworking() async throws {
        do {
            _ = try await APIClient().send(fixture(), endpoint: "https://example.org", token: "", consent: false)
            XCTFail("Missing consent must prevent sending")
        } catch HealthBridgeError.missingConsent {}
        catch { XCTFail("Unexpected error: \(error)") }
    }

    func testPreviewHostRejectsRealHealthUploads() async throws {
        for suffix in ["", "/v1/health/sync", ":443/api/health", "./api/health"] {
            let url = CloudPreviewClient.origin + suffix
            XCTAssertThrowsError(try EndpointValidator.healthUploadURL(from: url))
            XCTAssertThrowsError(try AutomaticSyncProfile(id: UUID(), endpoint: url, token: "test-only", metricIDs: ["steps"]).validate())
        }
        XCTAssertThrowsError(try EndpointValidator.healthUploadURL(from: "https://HEALTHBRIDGE-NEON-PREVIEW.ONRENDER.COM/api/health"))
        XCTAssertNoThrow(try EndpointValidator.healthUploadURL(from: "https://example.org/api/health"))
        do {
            _ = try await APIClient().send(fixture(), endpoint: CloudPreviewClient.origin + "/v1/health/sync", token: "test-only", consent: true)
            XCTFail("Real export must never reach preview networking")
        } catch HealthBridgeError.syntheticPreviewOnly {
            // The request is rejected before a URLSession or payload is created.
        }
    }

    func testCloudPreviewRequestsAreIsolated() throws {
        let token = "hb_" + String(repeating: "a", count: 43)
        let health = CloudPreviewClient.healthRequest()
        XCTAssertEqual(health.url?.absoluteString, CloudPreviewClient.origin + "/healthz")
        XCTAssertEqual(health.httpMethod, "GET")
        XCTAssertNil(health.value(forHTTPHeaderField: "Authorization"))
        XCTAssertNil(health.httpBody)
        XCTAssertThrowsError(try CloudPreviewClient.syntheticRequest(token: token, consent: false))
        XCTAssertThrowsError(try CloudPreviewClient.syntheticRequest(token: "invalid", consent: true))
        let request = try CloudPreviewClient.syntheticRequest(token: token, consent: true)
        XCTAssertEqual(request.url?.absoluteString, CloudPreviewClient.origin + "/v1/health/sync")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer " + token)
        let resource = try XCTUnwrap(Bundle.main.url(forResource: "example-export-v2", withExtension: "json"))
        XCTAssertEqual(request.httpBody, try Data(contentsOf: resource))
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(request.httpBody)) as? [String: Any])
        let records = try XCTUnwrap(body["records"] as? [[String: Any]])
        XCTAssertEqual(records.count, 3)
        XCTAssertTrue(records.allSatisfy { $0["sourceBundleIdentifier"] as? String == "example.synthetic" })
    }

    func testCloudPreviewRequiresExpectedModeAndReceipt() throws {
        XCTAssertNoThrow(try CloudPreviewClient.verifyHealth(Data(#"{"status":"ok","mode":"synthetic-preview"}"#.utf8)))
        XCTAssertThrowsError(try CloudPreviewClient.verifyHealth(Data(#"{"status":"ok","mode":"self-hosted"}"#.utf8)))
        XCTAssertThrowsError(try CloudPreviewClient.verifyHealth(Data(#"{"status":"down","mode":"synthetic-preview"}"#.utf8)))
        XCTAssertEqual(try CloudPreviewClient.verifyReceipt(Data(#"{"schemaVersion":2,"accepted":3,"readIssueCount":0}"#.utf8)), 3)
        XCTAssertThrowsError(try CloudPreviewClient.verifyReceipt(Data(#"{"schemaVersion":2,"accepted":1,"readIssueCount":0}"#.utf8)))
        XCTAssertThrowsError(try CloudPreviewClient.verifyReceipt(Data(#"{"schemaVersion":2,"accepted":3,"readIssueCount":1}"#.utf8)))
    }

    func testPercentConversion() throws {
        let measurement = try XCTUnwrap(HealthMetric.bodyFat.measurement)
        let quantity = HKQuantity(unit: .percent(), doubleValue: 0.246)
        XCTAssertEqual(quantity.doubleValue(for: measurement.unit) * measurement.multiplier, 24.6, accuracy: 0.00001)
    }

    func testMetricIdentifiersAreUnique() {
        XCTAssertEqual(Set(HealthMetric.allCases.map(\.rawValue)).count, HealthMetric.allCases.count)
    }
    func testExpandedCatalog() throws {
        XCTAssertEqual(HealthMetric.allCases.count, 192)
        XCTAssertTrue(Set(HealthMetric.available).isSuperset(of: HealthMetric.suggested))
        XCTAssertTrue(HealthMetric.available.contains(.runningSpeed))
        XCTAssertTrue(HealthMetric.available.contains(.dietaryVitaminD))
        XCTAssertTrue(HealthMetric.available.contains(.headache))
        XCTAssertTrue(HealthMetric.available.contains(.electrocardiograms))
        XCTAssertTrue(HealthMetric.available.contains(.workoutRoutes))
        XCTAssertTrue(HealthMetric.available.contains(.audiograms))
        var identifiers: Set<String> = []
        for metric in HealthMetric.available {
            let type = try XCTUnwrap(metric.sampleType)
            XCTAssertTrue(identifiers.insert(type.identifier).inserted, metric.rawValue)
            if let quantity = type as? HKQuantityType {
                let measurement = try XCTUnwrap(metric.measurement, metric.rawValue)
                if metric == .appleSleepingBreathingDisturbances {
                    XCTAssertTrue(quantity.is(compatibleWith: measurement.unit) ||
                                  quantity.is(compatibleWith: .count().unitDivided(by: .hour())), metric.rawValue)
                } else {
                    XCTAssertTrue(quantity.is(compatibleWith: measurement.unit), metric.rawValue)
                }
            }
        }
    }

    func testV2StructuredSeriesAndReadIssues() throws {
        let original = fixture()
        var record = original.records[0]
        record.details = RecordDetails(codes: ["classification": 1],
                                       points: [SeriesPoint(offsetSeconds: 0.25, microvolts: 12.5)])
        let export = HealthExport(schemaVersion: 2, exportedAt: original.exportedAt,
                                  rangeStart: original.rangeStart, rangeEndExclusive: original.rangeEndExclusive,
                                  selectedMetrics: ["steps", "electrocardiograms"], timeZone: original.timeZone,
                                  records: [record], readIssues: ["electrocardiograms": "Okunamadı"])
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: ExportService.json(export)) as? [String: Any])
        XCTAssertEqual(json["schemaVersion"] as? Int, 2)
        XCTAssertNotNil(json["readIssues"])
        let rows = try XCTUnwrap(json["records"] as? [[String: Any]])
        let details = try XCTUnwrap(rows[0]["details"] as? [String: Any])
        let points = try XCTUnwrap(details["points"] as? [[String: Any]])
        XCTAssertEqual(points[0]["microvolts"] as? Double, 12.5)
        let csv = String(decoding: try ExportService.csv(export), as: UTF8.self)
        XCTAssertTrue(csv.contains("detailsJSON"))
        XCTAssertTrue(csv.contains("microvolts"))
    }

    func testCSVDoesNotSilentlyLoseUnencodableDetails() throws {
        let original = fixture()
        var record = original.records[0]
        record.details = RecordDetails(points: [SeriesPoint(offsetSeconds: .nan)])
        let export = HealthExport(schemaVersion: 2, exportedAt: original.exportedAt,
                                  rangeStart: original.rangeStart, rangeEndExclusive: original.rangeEndExclusive,
                                  selectedMetrics: ["steps"], timeZone: original.timeZone, records: [record])
        XCTAssertThrowsError(try ExportService.csv(export))
        XCTAssertThrowsError(try ExportService.json(export))
    }

    func testAutomaticSyncGrantValidationAndReplayWindow() throws {
        let endpoint = "https://example.org/api/health"
        let valid = AutomaticSyncProfile(id: UUID(), endpoint: endpoint, token: "test-only",
                                         metricIDs: ["steps", "sleep"])
        XCTAssertNoThrow(try valid.validate())
        XCTAssertEqual(valid.metrics, Set([HealthMetric.steps, .sleep]))
        for grant in [
            AutomaticSyncProfile(id: UUID(), endpoint: "http://example.org", token: "test-only", metricIDs: ["steps"]),
            AutomaticSyncProfile(id: UUID(), endpoint: endpoint, token: "", metricIDs: ["steps"]),
            AutomaticSyncProfile(id: UUID(), endpoint: endpoint, token: "bad\nkey", metricIDs: ["steps"]),
            AutomaticSyncProfile(id: UUID(), endpoint: endpoint, token: "test-only", metricIDs: []),
            AutomaticSyncProfile(id: UUID(), endpoint: endpoint, token: "test-only", metricIDs: ["steps", "steps"]),
            AutomaticSyncProfile(id: UUID(), endpoint: endpoint, token: "test-only", metricIDs: ["not-a-metric"])
        ] {
            XCTAssertThrowsError(try grant.validate())
        }
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let window = AutomaticSyncProfile.window(endingAt: now)
        XCTAssertEqual(window.duration, 48 * 3600, accuracy: 0.01)
        XCTAssertEqual(window.end, now)
        XCTAssertEqual(AutomaticSyncProfile.delay(afterSuccess: true), 6 * 3600)
        XCTAssertEqual(AutomaticSyncProfile.delay(afterSuccess: false), 3600)
    }

    func testSummaryPeriodsUseLocalCalendarDaysThroughNow() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/Istanbul"))
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 11, day: 28, hour: 15)))
        for period in SummaryPeriod.allCases {
            let window = period.window(now: now, calendar: calendar)
            XCTAssertEqual(window.end, now)
            XCTAssertEqual(window.start, calendar.date(byAdding: .day, value: 1 - period.rawValue, to: calendar.startOfDay(for: now)))
        }
    }

    func testSleepSummaryClipsAndUnionsOverlappingAsleepRows() throws {
        let origin = Date(timeIntervalSince1970: 1_700_000_000)
        func row(_ start: Double, _ end: Double, _ category: String, source: String = "watch") -> HealthRecord {
            HealthRecord(id: UUID(), metric: "sleep", startDate: origin.addingTimeInterval(start * 60),
                         endDate: origin.addingTimeInterval(end * 60), value: end - start, unit: "min",
                         category: category, categoryCode: nil, sourceName: source,
                         sourceBundleIdentifier: source, workoutDurationSeconds: nil)
        }
        let window = DateInterval(start: origin, end: origin.addingTimeInterval(3600))
        let rows = [
            row(-30, 20, "asleepCore"),
            row(10, 40, "asleepREM", source: "phone"),
            row(30, 45, "inBed"),
            row(40, 50, "awake"),
            row(50, 90, "asleepDeep")
        ]
        XCTAssertEqual(try XCTUnwrap(SleepSummary.minutes(records: rows, window: window)), 50, accuracy: 0.001)
        XCTAssertNil(SleepSummary.minutes(records: [row(0, 60, "inBed")], window: window))
        XCTAssertNil(SleepSummary.minutes(records: [], window: window))
    }
}

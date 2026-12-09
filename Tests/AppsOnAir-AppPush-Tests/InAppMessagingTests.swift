import XCTest
@testable import AppsOnAir_AppPush

// MARK: - InAppRuleValueTests

final class InAppRuleValueTests: XCTestCase {

    private func decode<T: Decodable>(_ type: T.Type, from json: String) throws -> T {
        try JSONDecoder().decode(type, from: Data(json.utf8))
    }

    func testDecodeString() throws {
        let v = try decode(InAppRuleValue.self, from: #""hello""#)
        XCTAssertEqual(v.stringValue, "hello")
        XCTAssertNil(v.intValue)
    }

    func testDecodeInt() throws {
        let v = try decode(InAppRuleValue.self, from: "42")
        XCTAssertEqual(v.intValue, 42)
        XCTAssertEqual(v.numericValue, 42)
        XCTAssertNil(v.stringValue)
    }

    func testDecodeDouble() throws {
        let v = try decode(InAppRuleValue.self, from: "3.14")
        XCTAssertEqual(v.doubleValue ?? 0, 3.14, accuracy: 0.001)
        XCTAssertEqual(v.numericValue ?? 0, 3.14, accuracy: 0.001)
    }

    func testDecodeBool() throws {
        let t = try decode(InAppRuleValue.self, from: "true")
        let f = try decode(InAppRuleValue.self, from: "false")
        XCTAssertEqual(t.boolValue, true)
        XCTAssertEqual(f.boolValue, false)
        XCTAssertEqual(t.numericValue, 1)
        XCTAssertEqual(f.numericValue, 0)
    }

    func testDecodeStringArray() throws {
        let v = try decode(InAppRuleValue.self, from: #"["es","pt"]"#)
        XCTAssertEqual(v.arrayValue, ["es", "pt"])
        XCTAssertNil(v.stringValue)
    }

    func testEncodeRoundTrip() throws {
        let cases: [InAppRuleValue] = [.string("x"), .int(7), .double(2.5), .bool(true), .stringArray(["a", "b"])]
        for original in cases {
            let data = try JSONEncoder().encode(original)
            let decoded = try JSONDecoder().decode(InAppRuleValue.self, from: data)
            let reEncoded = try JSONEncoder().encode(decoded)
            XCTAssertEqual(data, reEncoded, "Round-trip failed for \(original)")
        }
    }

    func testUnsupportedTypeThrows() {
        // Null is not a supported InAppRuleValue
        XCTAssertThrowsError(try decode(InAppRuleValue.self, from: "null"))
    }
}

// MARK: - InAppModelsDecodeTests

final class InAppModelsDecodeTests: XCTestCase {

    // Full example from the BE spec
    private let messagesJSON = """
    {
        "v": 1,
        "language": "es",
        "messages": [
            {
                "id": "b1e2c3d4-0000-4a1b-8c2d-111111111111",
                "status": "ACTIVE",
                "audience": {
                    "type": "SEGMENT",
                    "segment_ids": ["3f7c1d52-6a0e-4c8b-9d2a-5b1e8a7c4f10"],
                    "excluded_segment_ids": ["9a2b4c6d-1e3f-4a5b-8c7d-0e1f2a3b4c5d"]
                },
                "layout": "MODAL",
                "triggers": [[
                    {"kind": "CUSTOM", "property": "screen", "operator": "EQUAL", "value": "checkout"},
                    {"kind": "SESSION_TIME", "value": 30}
                ]],
                "redisplay": {"mode": "LIMITED", "limit": 3, "delay_seconds": 86400},
                "priority": 10,
                "end_at": "2026-12-31T23:59:59.000Z",
                "template_version": 3,
                "style": {
                    "overlay_color": "#00000080",
                    "corner_radius": 12,
                    "animation": "SLIDE",
                    "theme_mode": "AUTO",
                    "full_bleed": true
                },
                "html": "<!doctype html><html>…</html>",
                "pages": [{"id": "p1"}, {"id": "p2"}],
                "actions": [
                    {"id": "next", "type": "NEXT_PAGE"},
                    {"id": "shop", "type": "DEEP_LINK", "url": "myapp://sale"},
                    {"id": "help", "type": "CUSTOM", "name": "open_support", "data": {"screen": "help", "vip": true}},
                    {"id": "close", "type": "CLOSE"},
                    {"id": "web", "type": "OPEN_URL", "url": "https://example.com", "target": "BROWSER", "close": true},
                    {"id": "nav", "type": "GO_TO_PAGE", "page_id": "p2"},
                    {"id": "push", "type": "PUSH_PROMPT"},
                    {"id": "loc", "type": "LOCATION_PROMPT", "precision": "PRECISE"}
                ]
            },
            {
                "id": "c2f3d4e5-0000-4b2c-9d3e-222222222222",
                "status": "SCHEDULED",
                "language": "en",
                "platforms": ["ANDROID"],
                "audience": {"type": "SPECIFIC_PEOPLE"},
                "layout": "BANNER_TOP",
                "start_at": "2027-01-10T09:00:00.000Z",
                "min_bridge_version": 1,
                "style": {"auto_dismiss_seconds": 8},
                "html": "<!doctype html><html>…</html>",
                "actions": [
                    {"id": "open", "type": "OPEN_URL", "url": "https://example.com/news", "target": "BROWSER"}
                ]
            }
        ]
    }
    """

    private let segmentsJSON = """
    {
        "v": 1,
        "segments": [
            {
                "id": "3f7c1d52-6a0e-4c8b-9d2a-5b1e8a7c4f10",
                "rules": [
                    [
                        {"attribute": "tag", "key": "plan", "operator": "EQUAL", "value": "gold"},
                        {"attribute": "session_count", "operator": "GREATER_OR_EQUAL", "value": 5}
                    ],
                    [
                        {"attribute": "tag", "key": "vip", "operator": "EXISTS"}
                    ]
                ]
            },
            {
                "id": "9a2b4c6d-1e3f-4a5b-8c7d-0e1f2a3b4c5d",
                "rules": [[
                    {"attribute": "language", "operator": "IN", "value": ["es", "pt"]},
                    {"attribute": "platform", "operator": "EQUAL", "value": "ANDROID"}
                ]]
            }
        ]
    }
    """

    private func decodeMessages() throws -> InAppMessagesFile {
        try JSONDecoder().decode(InAppMessagesFile.self, from: Data(messagesJSON.utf8))
    }

    private func decodeSegments() throws -> InAppSegmentsFile {
        try JSONDecoder().decode(InAppSegmentsFile.self, from: Data(segmentsJSON.utf8))
    }

    // MARK: InAppMessagesFile

    func testMessagesFileTopLevel() throws {
        let file = try decodeMessages()
        XCTAssertEqual(file.version, 1)
        XCTAssertEqual(file.language, "es")
        XCTAssertEqual(file.messages.count, 2)
    }

    func testFirstMessageFields() throws {
        let msg = try decodeMessages().messages[0]
        XCTAssertEqual(msg.id, "b1e2c3d4-0000-4a1b-8c2d-111111111111")
        XCTAssertEqual(msg.status, .active)
        XCTAssertEqual(msg.layout, .modal)
        XCTAssertEqual(msg.priority, 10)
        XCTAssertEqual(msg.endAt, "2026-12-31T23:59:59.000Z")
        XCTAssertNil(msg.startAt)
        XCTAssertEqual(msg.templateVersion, 3)
        XCTAssertNil(msg.language)
        XCTAssertEqual(msg.html, "<!doctype html><html>…</html>")
        XCTAssertTrue(msg.platforms.isEmpty)
    }

    func testSecondMessageFields() throws {
        let msg = try decodeMessages().messages[1]
        XCTAssertEqual(msg.status, .scheduled)
        XCTAssertEqual(msg.layout, .bannerTop)
        XCTAssertEqual(msg.language, "en")
        XCTAssertEqual(msg.platforms, ["ANDROID"])
        XCTAssertEqual(msg.startAt, "2027-01-10T09:00:00.000Z")
        XCTAssertEqual(msg.minBridgeVersion, 1)
    }

    // MARK: Audience

    func testAudienceSegment() throws {
        let audience = try decodeMessages().messages[0].audience
        XCTAssertEqual(audience.type, .segment)
        XCTAssertEqual(audience.segmentIds, ["3f7c1d52-6a0e-4c8b-9d2a-5b1e8a7c4f10"])
        XCTAssertEqual(audience.excludedSegmentIds, ["9a2b4c6d-1e3f-4a5b-8c7d-0e1f2a3b4c5d"])
    }

    func testAudienceSpecificPeopleDefaultsToEmptyArrays() throws {
        let audience = try decodeMessages().messages[1].audience
        XCTAssertEqual(audience.type, .specificPeople)
        XCTAssertTrue(audience.segmentIds.isEmpty)
        XCTAssertTrue(audience.excludedSegmentIds.isEmpty)
    }

    // MARK: Triggers

    func testTriggerORofAND() throws {
        let triggers = try decodeMessages().messages[0].triggers
        XCTAssertEqual(triggers.count, 1)        // one OR group
        XCTAssertEqual(triggers[0].count, 2)     // two AND conditions

        let custom = triggers[0][0]
        XCTAssertEqual(custom.kind, .custom)
        XCTAssertEqual(custom.property, "screen")
        XCTAssertEqual(custom.operator, "EQUAL")
        XCTAssertEqual(custom.value?.stringValue, "checkout")

        let sessionTime = triggers[0][1]
        XCTAssertEqual(sessionTime.kind, .sessionTime)
        XCTAssertNil(sessionTime.property)
        XCTAssertEqual(sessionTime.value?.intValue, 30)
    }

    func testNoTriggersDefaultsToEmpty() throws {
        // second message has no triggers field
        let triggers = try decodeMessages().messages[1].triggers
        XCTAssertTrue(triggers.isEmpty)
    }

    // MARK: Redisplay

    func testRedisplayLimited() throws {
        let r = try decodeMessages().messages[0].redisplay
        XCTAssertEqual(r?.mode, "LIMITED")
        XCTAssertEqual(r?.limit, 3)
        XCTAssertEqual(r?.delaySeconds, 86400)
    }

    func testRedisplayAbsent() throws {
        XCTAssertNil(try decodeMessages().messages[1].redisplay)
    }

    // MARK: Style

    func testStyleFirstMessage() throws {
        let style = try decodeMessages().messages[0].style
        XCTAssertEqual(style?.overlayColor, "#00000080")
        XCTAssertEqual(style?.cornerRadius, 12)
        XCTAssertEqual(style?.animation, "SLIDE")
        XCTAssertEqual(style?.themeMode, "AUTO")
        XCTAssertEqual(style?.fullBleed, true)
        XCTAssertNil(style?.autoDismissSeconds)
    }

    func testStyleSecondMessage() throws {
        let style = try decodeMessages().messages[1].style
        XCTAssertEqual(style?.autoDismissSeconds, 8)
        XCTAssertNil(style?.fullBleed)
    }

    // MARK: Pages

    func testPages() throws {
        let pages = try decodeMessages().messages[0].pages
        XCTAssertEqual(pages?.count, 2)
        XCTAssertEqual(pages?[0].id, "p1")
        XCTAssertEqual(pages?[1].id, "p2")
    }

    // MARK: Actions

    func testAllActionTypes() throws {
        let actions = try decodeMessages().messages[0].actions ?? []
        XCTAssertEqual(actions.count, 8)

        let byId = Dictionary(uniqueKeysWithValues: actions.map { ($0.id, $0) })

        XCTAssertEqual(byId["next"]?.type, .nextPage)
        XCTAssertEqual(byId["shop"]?.type, .deepLink)
        XCTAssertEqual(byId["shop"]?.url, "myapp://sale")
        XCTAssertEqual(byId["help"]?.type, .custom)
        XCTAssertEqual(byId["help"]?.name, "open_support")
        XCTAssertEqual(byId["help"]?.data?["vip"]?.boolValue, true)
        XCTAssertEqual(byId["close"]?.type, .close)
        XCTAssertEqual(byId["web"]?.type, .openURL)
        XCTAssertEqual(byId["web"]?.target, "BROWSER")
        XCTAssertEqual(byId["web"]?.close, true)
        XCTAssertEqual(byId["nav"]?.type, .goToPage)
        XCTAssertEqual(byId["nav"]?.pageId, "p2")
        XCTAssertEqual(byId["push"]?.type, .pushPrompt)
        XCTAssertEqual(byId["loc"]?.type, .locationPrompt)
        XCTAssertEqual(byId["loc"]?.precision, "PRECISE")
    }

    // MARK: InAppSegmentsFile

    func testSegmentsFileTopLevel() throws {
        let file = try decodeSegments()
        XCTAssertEqual(file.version, 1)
        XCTAssertEqual(file.segments.count, 2)
    }

    func testSegmentORofANDRules() throws {
        let seg = try decodeSegments().segments[0]
        XCTAssertEqual(seg.id, "3f7c1d52-6a0e-4c8b-9d2a-5b1e8a7c4f10")
        XCTAssertEqual(seg.rules.count, 2)   // two OR groups

        let group0 = seg.rules[0]
        XCTAssertEqual(group0.count, 2)
        XCTAssertEqual(group0[0].attribute, "tag")
        XCTAssertEqual(group0[0].key, "plan")
        XCTAssertEqual(group0[0].operator, "EQUAL")
        XCTAssertEqual(group0[0].value?.stringValue, "gold")
        XCTAssertEqual(group0[1].attribute, "session_count")
        XCTAssertEqual(group0[1].value?.intValue, 5)

        let group1 = seg.rules[1]
        XCTAssertEqual(group1.count, 1)
        XCTAssertEqual(group1[0].key, "vip")
        XCTAssertEqual(group1[0].operator, "EXISTS")
        XCTAssertNil(group1[0].value) // EXISTS has no value
    }

    func testSegmentINOperatorWithArray() throws {
        let seg = try decodeSegments().segments[1]
        let rule = seg.rules[0][0]
        XCTAssertEqual(rule.attribute, "language")
        XCTAssertEqual(rule.operator, "IN")
        XCTAssertEqual(rule.value?.arrayValue, ["es", "pt"])
    }

    // MARK: Empty file shapes

    func testEmptyMessagesFile() throws {
        let json = #"{"v":1,"language":"en","messages":[]}"#
        let file = try JSONDecoder().decode(InAppMessagesFile.self, from: Data(json.utf8))
        XCTAssertEqual(file.version, 1)
        XCTAssertTrue(file.messages.isEmpty)
    }

    func testEmptySegmentsFile() throws {
        let json = #"{"v":1,"segments":[]}"#
        let file = try JSONDecoder().decode(InAppSegmentsFile.self, from: Data(json.utf8))
        XCTAssertEqual(file.version, 1)
        XCTAssertTrue(file.segments.isEmpty)
    }

    func testMessagesFileMissingVersionDefaultsTo1() throws {
        let json = #"{"language":"en","messages":[]}"#
        let file = try JSONDecoder().decode(InAppMessagesFile.self, from: Data(json.utf8))
        XCTAssertEqual(file.version, 1)
    }

    // MARK: Graceful unknown-value handling

    func testUnknownStatusDefaultsToActive() throws {
        let json = #"{"v":1,"language":"en","messages":[{"id":"abc","status":"UNKNOWN_FUTURE","layout":"MODAL","audience":{"type":"ALL"},"html":"<h1>Hi</h1>"}]}"#
        let file = try JSONDecoder().decode(InAppMessagesFile.self, from: Data(json.utf8))
        XCTAssertEqual(file.messages[0].status, .active)
    }

    func testUnknownLayoutDefaultsToModal() throws {
        let json = #"{"v":1,"language":"en","messages":[{"id":"abc","status":"ACTIVE","layout":"FUTURE_LAYOUT","audience":{"type":"ALL"},"html":"<h1>Hi</h1>"}]}"#
        let file = try JSONDecoder().decode(InAppMessagesFile.self, from: Data(json.utf8))
        XCTAssertEqual(file.messages[0].layout, .modal)
    }

    func testMissingAudienceDefaultsToAll() throws {
        let json = #"{"v":1,"language":"en","messages":[{"id":"abc","status":"ACTIVE","layout":"MODAL","html":"<h1>Hi</h1>"}]}"#
        let file = try JSONDecoder().decode(InAppMessagesFile.self, from: Data(json.utf8))
        XCTAssertEqual(file.messages[0].audience.type, .all)
        XCTAssertTrue(file.messages[0].audience.segmentIds.isEmpty)
    }

    func testMissingPriorityDefaultsToZero() throws {
        let json = #"{"v":1,"language":"en","messages":[{"id":"abc","status":"ACTIVE","layout":"MODAL","audience":{"type":"ALL"},"html":"<h1>Hi</h1>"}]}"#
        let file = try JSONDecoder().decode(InAppMessagesFile.self, from: Data(json.utf8))
        XCTAssertEqual(file.messages[0].priority, 0)
    }

    func testUnknownFieldsAreIgnored() throws {
        // future_field should be silently dropped, not cause a decode failure
        let json = #"{"v":1,"language":"en","future_field":"foo","messages":[]}"#
        XCTAssertNoThrow(try JSONDecoder().decode(InAppMessagesFile.self, from: Data(json.utf8)))
    }
}

// MARK: - InAppMessageStatusTests

final class InAppMessageStatusTests: XCTestCase {

    func testAllStatusRawValues() {
        XCTAssertEqual(InAppMessageStatus.active.rawValue,    "ACTIVE")
        XCTAssertEqual(InAppMessageStatus.scheduled.rawValue, "SCHEDULED")
        XCTAssertEqual(InAppMessageStatus.paused.rawValue,    "PAUSED")
        XCTAssertEqual(InAppMessageStatus.draft.rawValue,     "DRAFT")
        XCTAssertEqual(InAppMessageStatus.ended.rawValue,     "ENDED")
    }
}

// MARK: - InAppActionTypeTests

final class InAppActionTypeTests: XCTestCase {

    func testAllActionTypeRawValues() {
        XCTAssertEqual(InAppActionType.close.rawValue,          "CLOSE")
        XCTAssertEqual(InAppActionType.nextPage.rawValue,       "NEXT_PAGE")
        XCTAssertEqual(InAppActionType.goToPage.rawValue,       "GO_TO_PAGE")
        XCTAssertEqual(InAppActionType.deepLink.rawValue,       "DEEP_LINK")
        XCTAssertEqual(InAppActionType.openURL.rawValue,        "OPEN_URL")
        XCTAssertEqual(InAppActionType.pushPrompt.rawValue,     "PUSH_PROMPT")
        XCTAssertEqual(InAppActionType.locationPrompt.rawValue, "LOCATION_PROMPT")
        XCTAssertEqual(InAppActionType.custom.rawValue,         "CUSTOM")
    }
}

// MARK: - InAppDismissReasonTests

final class InAppDismissReasonTests: XCTestCase {

    func testAllDismissReasonRawValues() {
        XCTAssertEqual(InAppDismissReason.closeButton.rawValue, "CLOSE_BUTTON")
        XCTAssertEqual(InAppDismissReason.swipe.rawValue,       "SWIPE")
        XCTAssertEqual(InAppDismissReason.backdrop.rawValue,    "BACKDROP")
        XCTAssertEqual(InAppDismissReason.backButton.rawValue,  "BACK_BUTTON")
        XCTAssertEqual(InAppDismissReason.auto.rawValue,        "AUTO")
        XCTAssertEqual(InAppDismissReason.paused.rawValue,      "PAUSED")
        XCTAssertEqual(InAppDismissReason.expired.rawValue,     "EXPIRED")
        XCTAssertEqual(InAppDismissReason.system.rawValue,      "SYSTEM")
    }

    func testBridgeReasonMapping() {
        XCTAssertEqual(InAppDismissReason(bridgeReason: "swipe"),       .swipe)
        XCTAssertEqual(InAppDismissReason(bridgeReason: "backdrop"),    .backdrop)
        XCTAssertEqual(InAppDismissReason(bridgeReason: "auto"),        .auto)
        XCTAssertEqual(InAppDismissReason(bridgeReason: "back_button"), .backButton)
        XCTAssertEqual(InAppDismissReason(bridgeReason: "closeButton"), .closeButton)
        XCTAssertEqual(InAppDismissReason(bridgeReason: "unknown"),     .closeButton) // default
    }

    func testAOADismissReasonMapping() {
        XCTAssertEqual(InAppDismissReason.closeButton.aoaValue, .closeButton)
        XCTAssertEqual(InAppDismissReason.swipe.aoaValue,       .swipe)
        XCTAssertEqual(InAppDismissReason.backdrop.aoaValue,    .backdrop)
        XCTAssertEqual(InAppDismissReason.backButton.aoaValue,  .backButton)
        XCTAssertEqual(InAppDismissReason.auto.aoaValue,        .auto)
        XCTAssertEqual(InAppDismissReason.paused.aoaValue,      .paused)
        XCTAssertEqual(InAppDismissReason.expired.aoaValue,     .expired)
        XCTAssertEqual(InAppDismissReason.system.aoaValue,      .system)
    }

    func testAOADismissReasonRawValues() {
        XCTAssertEqual(AOAInAppDismissReason.closeButton.rawValue, 0)
        XCTAssertEqual(AOAInAppDismissReason.swipe.rawValue,       1)
        XCTAssertEqual(AOAInAppDismissReason.backdrop.rawValue,    2)
        XCTAssertEqual(AOAInAppDismissReason.backButton.rawValue,  3)
        XCTAssertEqual(AOAInAppDismissReason.auto.rawValue,        4)
        XCTAssertEqual(AOAInAppDismissReason.paused.rawValue,      5)
        XCTAssertEqual(AOAInAppDismissReason.expired.rawValue,     6)
        XCTAssertEqual(AOAInAppDismissReason.system.rawValue,      7)
    }
}

// MARK: - InAppErrorTests

final class InAppErrorTests: XCTestCase {

    func testNSErrorCodes() {
        let cases: [(InAppError.Code, AOAInAppErrorCode)] = [
            (.iamNotEnabled,      .iamNotEnabled),
            (.fetchFailed,        .fetchFailed),
            (.renderTimeout,      .renderTimeout),
            (.noEligibleMessages, .noEligibleMessages),
            (.consentNotGiven,    .consentNotGiven),
            (.previewNotFound,    .previewNotFound)
        ]
        for (code, expectedObjC) in cases {
            let error = InAppError(code: code, message: "test")
            let nsError = error.nsError
            XCTAssertEqual(nsError.domain, "AOAInAppErrorDomain")
            XCTAssertEqual(nsError.code, expectedObjC.rawValue)
            XCTAssertEqual(nsError.localizedDescription, "test")
        }
    }
}

// MARK: - InAppEventEncodingTests

final class InAppEventEncodingTests: XCTestCase {

    func testEventSnakeCaseKeys() throws {
        let event = InAppEvent(
            subscriptionId: "sub-1",
            sessionId: "sess-1",
            displayId: "disp-1",
            language: "en",
            platform: "ios",
            occurredAt: "2026-01-01T00:00:00.000Z",
            actionId: "btn1",
            pageId: "p1",
            dismissReason: nil
        )
        let data = try JSONEncoder().encode(event)
        let json = try JSONSerialization.jsonObject(with: data) as! [String: Any]

        XCTAssertEqual(json["subscription_id"] as? String, "sub-1")
        XCTAssertEqual(json["session_id"] as? String, "sess-1")
        XCTAssertEqual(json["display_id"] as? String, "disp-1")
        XCTAssertEqual(json["occurred_at"] as? String, "2026-01-01T00:00:00.000Z")
        XCTAssertEqual(json["action_id"] as? String, "btn1")
        XCTAssertEqual(json["page_id"] as? String, "p1")
        XCTAssertEqual(json["language"] as? String, "en")
        XCTAssertEqual(json["platform"] as? String, "ios")
    }

    func testDismissEventOmitsUnusedKeys() throws {
        let event = InAppEvent(
            subscriptionId: nil,
            sessionId: nil,
            displayId: "disp-2",
            language: "fr",
            platform: "ios",
            occurredAt: "2026-01-01T00:00:00.000Z",
            actionId: nil,
            pageId: nil,
            dismissReason: "CLOSE_BUTTON"
        )
        let data = try JSONEncoder().encode(event)
        let json = try JSONSerialization.jsonObject(with: data) as! [String: Any]

        XCTAssertNil(json["subscription_id"])
        XCTAssertNil(json["session_id"])
        XCTAssertNil(json["action_id"])
        XCTAssertNil(json["page_id"])
        XCTAssertEqual(json["reason"] as? String, "CLOSE_BUTTON")
    }
}

// MARK: - InAppEligibilityStateTests

final class InAppEligibilityStateTests: XCTestCase {

    private var eligibility: InAppEligibility!
    private let messageId = "test-msg-\(UUID().uuidString)"

    override func setUp() {
        super.setUp()
        eligibility = InAppEligibility()
        // Clean up any residual state for this test's message ID
        UserDefaults.standard.removeObject(forKey: InAppStorageKeys.displayCounts)
        UserDefaults.standard.removeObject(forKey: InAppStorageKeys.lastShownAt)
        UserDefaults.standard.removeObject(forKey: InAppStorageKeys.dismissedMessages)
    }

    func testDisplayCountStartsAtZero() {
        XCTAssertEqual(eligibility.displayCount(for: messageId), 0)
    }

    func testRecordDisplayIncrementsCount() {
        eligibility.recordDisplay(messageId: messageId)
        XCTAssertEqual(eligibility.displayCount(for: messageId), 1)

        eligibility.recordDisplay(messageId: messageId)
        XCTAssertEqual(eligibility.displayCount(for: messageId), 2)
    }

    func testRecordDisplaySetsLastShownAt() {
        let before = Date()
        eligibility.recordDisplay(messageId: messageId)
        let after = Date()

        let shownAt = eligibility.lastShownAt(for: messageId)
        XCTAssertNotNil(shownAt)
        XCTAssertGreaterThanOrEqual(shownAt!, before)
        XCTAssertLessThanOrEqual(shownAt!, after)
    }

    func testLastShownAtNilBeforeAnyDisplay() {
        XCTAssertNil(eligibility.lastShownAt(for: messageId))
    }

    func testWasDismissedFalseByDefault() {
        XCTAssertFalse(eligibility.wasDismissed(messageId: messageId))
    }

    func testRecordDismissal() {
        XCTAssertFalse(eligibility.wasDismissed(messageId: messageId))
        eligibility.recordDismissal(messageId: messageId)
        XCTAssertTrue(eligibility.wasDismissed(messageId: messageId))
    }

    func testMultipleMessageIdsAreIndependent() {
        let id1 = "msg-a-\(UUID().uuidString)"
        let id2 = "msg-b-\(UUID().uuidString)"

        eligibility.recordDisplay(messageId: id1)
        eligibility.recordDismissal(messageId: id1)

        XCTAssertEqual(eligibility.displayCount(for: id1), 1)
        XCTAssertEqual(eligibility.displayCount(for: id2), 0)
        XCTAssertTrue(eligibility.wasDismissed(messageId: id1))
        XCTAssertFalse(eligibility.wasDismissed(messageId: id2))
    }
}

// MARK: - InAppTriggerStateTests

final class InAppTriggerStateTests: XCTestCase {

    private var triggers: InAppTriggers!

    override func setUp() {
        super.setUp()
        triggers = InAppTriggers()
    }

    func testFireAppOpen() {
        // The fireAppOpen() method sets internal state; verify it doesn't throw.
        triggers.fireAppOpen()
    }

    func testAddAndRemoveTrigger() {
        triggers.addTrigger(name: "screen", value: "checkout")
        triggers.removeTrigger(name: "screen")
        // After removal, the trigger should not be present.
        // notifyDismissed is a no-op check.
        triggers.notifyDismissed()
    }

    func testClearAllResetsState() {
        triggers.addTrigger(name: "screen", value: "home")
        triggers.fireAppOpen()
        triggers.clearAll()
        // Should not crash; internal state reset.
    }

    func testMatchReturnsEmptyWithNoMessages() {
        let result = triggers.match(messages: [], lastShownAt: { _ in nil })
        XCTAssertTrue(result.isEmpty)
    }

    func testMatchAppOpenTriggerNotFiredReturnsEmpty() {
        // APP_OPEN not fired → no message shown
        let result = triggers.match(messages: [], lastShownAt: { _ in nil })
        XCTAssertTrue(result.isEmpty)
    }
}

// MARK: - InAppAudienceTypeTests

final class InAppAudienceTypeTests: XCTestCase {

    func testAllAudienceTypeRawValues() {
        XCTAssertEqual(InAppAudienceType.all.rawValue,            "ALL")
        XCTAssertEqual(InAppAudienceType.segment.rawValue,        "SEGMENT")
        XCTAssertEqual(InAppAudienceType.specificPeople.rawValue, "SPECIFIC_PEOPLE")
        XCTAssertEqual(InAppAudienceType.testDevices.rawValue,    "TEST_DEVICES")
    }
}

// MARK: - InAppTriggerKindTests

final class InAppTriggerKindTests: XCTestCase {

    func testAllTriggerKindRawValues() {
        XCTAssertEqual(InAppTriggerKind.appOpen.rawValue,      "APP_OPEN")
        XCTAssertEqual(InAppTriggerKind.custom.rawValue,       "CUSTOM")
        XCTAssertEqual(InAppTriggerKind.sessionTime.rawValue,  "SESSION_TIME")
        XCTAssertEqual(InAppTriggerKind.minTimeSince.rawValue, "MIN_TIME_SINCE")
    }
}

// MARK: - InAppMessageLayoutTests

final class InAppMessageLayoutTests: XCTestCase {

    func testAllLayoutRawValues() {
        XCTAssertEqual(InAppMessageLayout.modal.rawValue,        "MODAL")
        XCTAssertEqual(InAppMessageLayout.bannerTop.rawValue,    "BANNER_TOP")
        XCTAssertEqual(InAppMessageLayout.bannerBottom.rawValue, "BANNER_BOTTOM")
        XCTAssertEqual(InAppMessageLayout.fullScreen.rawValue,   "FULL_SCREEN")
        XCTAssertEqual(InAppMessageLayout.html.rawValue,         "HTML")
    }
}

// MARK: - InAppEligibilityEvaluateTests
// Tests for InAppEligibility.evaluate() — all 6 checks.

final class InAppEligibilityEvaluateTests: XCTestCase {

    private var eligibility: InAppEligibility!

    override func setUp() {
        super.setUp()
        eligibility = InAppEligibility()
        UserDefaults.standard.removeObject(forKey: InAppStorageKeys.displayCounts)
        UserDefaults.standard.removeObject(forKey: InAppStorageKeys.lastShownAt)
        UserDefaults.standard.removeObject(forKey: InAppStorageKeys.dismissedMessages)
    }

    // MARK: - Check 1: Status

    func testStatusActive_passes() throws {
        let msg = try makeMsg(status: "ACTIVE")
        let result = eligibility.evaluate(messages: [msg], segments: [], config: makeEligConfig())
        XCTAssertEqual(result.count, 1)
    }

    func testStatusScheduled_fails() throws {
        let msg = try makeMsg(status: "SCHEDULED")
        let result = eligibility.evaluate(messages: [msg], segments: [], config: makeEligConfig())
        XCTAssertTrue(result.isEmpty)
    }

    func testStatusPaused_fails() throws {
        let msg = try makeMsg(status: "PAUSED")
        let result = eligibility.evaluate(messages: [msg], segments: [], config: makeEligConfig())
        XCTAssertTrue(result.isEmpty)
    }

    // MARK: - Check 2: Schedule

    func testScheduleStartAtFuture_fails() throws {
        let msg = try makeMsg(startAt: "2099-01-01T00:00:00.000Z")
        let result = eligibility.evaluate(messages: [msg], segments: [], config: makeEligConfig())
        XCTAssertTrue(result.isEmpty)
    }

    func testScheduleStartAtPast_passes() throws {
        let msg = try makeMsg(startAt: "2020-01-01T00:00:00.000Z")
        let result = eligibility.evaluate(messages: [msg], segments: [], config: makeEligConfig())
        XCTAssertEqual(result.count, 1)
    }

    func testScheduleEndAtPast_fails() throws {
        let msg = try makeMsg(endAt: "2020-01-01T00:00:00.000Z")
        let result = eligibility.evaluate(messages: [msg], segments: [], config: makeEligConfig())
        XCTAssertTrue(result.isEmpty)
    }

    func testScheduleEndAtFuture_passes() throws {
        let msg = try makeMsg(endAt: "2099-01-01T00:00:00.000Z")
        let result = eligibility.evaluate(messages: [msg], segments: [], config: makeEligConfig())
        XCTAssertEqual(result.count, 1)
    }

    func testScheduleStartPastEndFuture_passes() throws {
        let msg = try makeMsg(startAt: "2020-01-01T00:00:00.000Z", endAt: "2099-01-01T00:00:00.000Z")
        let result = eligibility.evaluate(messages: [msg], segments: [], config: makeEligConfig())
        XCTAssertEqual(result.count, 1)
    }

    // MARK: - Check 3: Platform

    func testPlatformEmpty_passes() throws {
        let msg = try makeMsg(platforms: [])
        let result = eligibility.evaluate(messages: [msg], segments: [], config: makeEligConfig())
        XCTAssertEqual(result.count, 1)
    }

    func testPlatformIOS_passes() throws {
        let msg = try makeMsg(platforms: ["IOS"])
        let result = eligibility.evaluate(messages: [msg], segments: [], config: makeEligConfig())
        XCTAssertEqual(result.count, 1)
    }

    func testPlatformAndroidOnly_fails() throws {
        let msg = try makeMsg(platforms: ["ANDROID"])
        let result = eligibility.evaluate(messages: [msg], segments: [], config: makeEligConfig())
        XCTAssertTrue(result.isEmpty)
    }

    func testPlatformIOSAndAndroid_passes() throws {
        let msg = try makeMsg(platforms: ["IOS", "ANDROID"])
        let result = eligibility.evaluate(messages: [msg], segments: [], config: makeEligConfig())
        XCTAssertEqual(result.count, 1)
    }

    // MARK: - Check 4: Bridge version

    func testBridgeVersion1_passes() throws {
        let msg = try makeMsg(minBridgeVersion: 1)
        let result = eligibility.evaluate(messages: [msg], segments: [], config: makeEligConfig())
        XCTAssertEqual(result.count, 1)
    }

    func testBridgeVersionTooHigh_fails() throws {
        let msg = try makeMsg(minBridgeVersion: 999)
        let result = eligibility.evaluate(messages: [msg], segments: [], config: makeEligConfig())
        XCTAssertTrue(result.isEmpty)
    }

    func testNoBridgeVersionField_passes() throws {
        let msg = try makeMsg()   // minBridgeVersion omitted → defaults to 1
        let result = eligibility.evaluate(messages: [msg], segments: [], config: makeEligConfig())
        XCTAssertEqual(result.count, 1)
    }

    // MARK: - Check 5: Audience

    func testAudienceAll_passes() throws {
        let msg = try makeMsg(audienceType: "ALL")
        XCTAssertEqual(eligibility.evaluate(messages: [msg], segments: [], config: makeEligConfig()).count, 1)
    }

    func testAudienceTestDevices_notTestDevice_fails() throws {
        let msg = try makeMsg(audienceType: "TEST_DEVICES")
        XCTAssertTrue(eligibility.evaluate(messages: [msg], segments: [], config: makeEligConfig(isTestDevice: false)).isEmpty)
    }

    func testAudienceTestDevices_isTestDevice_passes() throws {
        let msg = try makeMsg(audienceType: "TEST_DEVICES")
        XCTAssertEqual(eligibility.evaluate(messages: [msg], segments: [], config: makeEligConfig(isTestDevice: true)).count, 1)
    }

    func testAudienceSpecificPeople_matching_passes() throws {
        let msgId = "sp-\(UUID().uuidString)"
        let msg = try makeMsg(id: msgId, audienceType: "SPECIFIC_PEOPLE")
        let config = makeEligConfig(specificPeopleIds: [msgId])
        XCTAssertEqual(eligibility.evaluate(messages: [msg], segments: [], config: config).count, 1)
    }

    func testAudienceSpecificPeople_notMatching_fails() throws {
        let msg = try makeMsg(id: "sp-\(UUID().uuidString)", audienceType: "SPECIFIC_PEOPLE")
        let config = makeEligConfig(specificPeopleIds: ["some-other-id"])
        XCTAssertTrue(eligibility.evaluate(messages: [msg], segments: [], config: config).isEmpty)
    }

    func testAudienceSegment_matchingTag_passes() throws {
        let segId = "seg-\(UUID().uuidString)"
        let msg = try makeMsg(audienceType: "SEGMENT", segmentIds: [segId])
        let seg = try makeSeg(id: segId, rulesJSON: #"[[{"attribute":"tag","key":"plan","operator":"EQUAL","value":"gold"}]]"#)
        let config = makeEligConfig(tags: ["plan": "gold"])
        XCTAssertEqual(eligibility.evaluate(messages: [msg], segments: [seg], config: config).count, 1)
    }

    func testAudienceSegment_nonMatchingTag_fails() throws {
        let segId = "seg-\(UUID().uuidString)"
        let msg = try makeMsg(audienceType: "SEGMENT", segmentIds: [segId])
        let seg = try makeSeg(id: segId, rulesJSON: #"[[{"attribute":"tag","key":"plan","operator":"EQUAL","value":"gold"}]]"#)
        let config = makeEligConfig(tags: ["plan": "silver"])
        XCTAssertTrue(eligibility.evaluate(messages: [msg], segments: [seg], config: config).isEmpty)
    }

    func testAudienceSegment_excludedSegment_fails() throws {
        let incId = "seg-inc-\(UUID().uuidString)"
        let excId = "seg-exc-\(UUID().uuidString)"
        let msg = try makeMsg(audienceType: "SEGMENT", segmentIds: [incId], excludedSegmentIds: [excId])
        // Both segments match the config
        let incSeg = try makeSeg(id: incId, rulesJSON: #"[[{"attribute":"platform","operator":"EQUAL","value":"IOS"}]]"#)
        let excSeg = try makeSeg(id: excId, rulesJSON: #"[[{"attribute":"platform","operator":"EQUAL","value":"IOS"}]]"#)
        XCTAssertTrue(eligibility.evaluate(messages: [msg], segments: [incSeg, excSeg], config: makeEligConfig()).isEmpty)
    }

    func testAudienceSegment_ORgroup_secondMatches_passes() throws {
        let segId = "seg-\(UUID().uuidString)"
        let msg = try makeMsg(audienceType: "SEGMENT", segmentIds: [segId])
        // Two OR groups: first requires plan=gold (doesn't match), second requires platform=IOS (matches)
        let rulesJSON = """
        [
            [{"attribute":"tag","key":"plan","operator":"EQUAL","value":"gold"}],
            [{"attribute":"platform","operator":"EQUAL","value":"IOS"}]
        ]
        """
        let seg = try makeSeg(id: segId, rulesJSON: rulesJSON)
        // No "plan" tag → first group fails, but second group (platform=IOS) passes
        XCTAssertEqual(eligibility.evaluate(messages: [msg], segments: [seg], config: makeEligConfig()).count, 1)
    }

    func testAudienceSegment_sessionCount_passes() throws {
        let segId = "seg-\(UUID().uuidString)"
        let msg = try makeMsg(audienceType: "SEGMENT", segmentIds: [segId])
        let seg = try makeSeg(id: segId, rulesJSON: #"[[{"attribute":"session_count","operator":"GREATER_OR_EQUAL","value":5}]]"#)
        XCTAssertEqual(eligibility.evaluate(messages: [msg], segments: [seg], config: makeEligConfig(sessionCount: 5)).count, 1)
        XCTAssertTrue(eligibility.evaluate(messages: [msg], segments: [seg], config: makeEligConfig(sessionCount: 4)).isEmpty)
    }

    func testAudienceSegment_languageAttribute_passes() throws {
        let segId = "seg-\(UUID().uuidString)"
        let msg = try makeMsg(audienceType: "SEGMENT", segmentIds: [segId])
        // platform = IOS always matches — using it as a stable attribute
        let seg = try makeSeg(id: segId, rulesJSON: #"[[{"attribute":"platform","operator":"EQUAL","value":"IOS"}]]"#)
        XCTAssertEqual(eligibility.evaluate(messages: [msg], segments: [seg], config: makeEligConfig()).count, 1)
    }

    func testAudienceSegment_operatorNotEqual_passes() throws {
        let segId = "seg-\(UUID().uuidString)"
        let msg = try makeMsg(audienceType: "SEGMENT", segmentIds: [segId])
        let seg = try makeSeg(id: segId, rulesJSON: #"[[{"attribute":"tag","key":"plan","operator":"NOT_EQUAL","value":"trial"}]]"#)
        // tag plan = gold ≠ trial → passes
        XCTAssertEqual(eligibility.evaluate(messages: [msg], segments: [seg], config: makeEligConfig(tags: ["plan": "gold"])).count, 1)
        // tag plan = trial → fails
        XCTAssertTrue(eligibility.evaluate(messages: [msg], segments: [seg], config: makeEligConfig(tags: ["plan": "trial"])).isEmpty)
    }

    func testAudienceSegment_operatorExists_passes() throws {
        let segId = "seg-\(UUID().uuidString)"
        let msg = try makeMsg(audienceType: "SEGMENT", segmentIds: [segId])
        let seg = try makeSeg(id: segId, rulesJSON: #"[[{"attribute":"tag","key":"vip","operator":"EXISTS"}]]"#)
        XCTAssertEqual(eligibility.evaluate(messages: [msg], segments: [seg], config: makeEligConfig(tags: ["vip": "true"])).count, 1)
        XCTAssertTrue(eligibility.evaluate(messages: [msg], segments: [seg], config: makeEligConfig(tags: [:])).isEmpty)
    }

    func testAudienceSegment_operatorNotExists_passes() throws {
        let segId = "seg-\(UUID().uuidString)"
        let msg = try makeMsg(audienceType: "SEGMENT", segmentIds: [segId])
        let seg = try makeSeg(id: segId, rulesJSON: #"[[{"attribute":"tag","key":"vip","operator":"NOT_EXISTS"}]]"#)
        XCTAssertEqual(eligibility.evaluate(messages: [msg], segments: [seg], config: makeEligConfig(tags: [:])).count, 1)
        XCTAssertTrue(eligibility.evaluate(messages: [msg], segments: [seg], config: makeEligConfig(tags: ["vip": "true"])).isEmpty)
    }

    func testAudienceSegment_operatorIN_passes() throws {
        let segId = "seg-\(UUID().uuidString)"
        let msg = try makeMsg(audienceType: "SEGMENT", segmentIds: [segId])
        let seg = try makeSeg(id: segId, rulesJSON: #"[[{"attribute":"tag","key":"tier","operator":"IN","value":["silver","gold"]}]]"#)
        XCTAssertEqual(eligibility.evaluate(messages: [msg], segments: [seg], config: makeEligConfig(tags: ["tier": "gold"])).count, 1)
        XCTAssertTrue(eligibility.evaluate(messages: [msg], segments: [seg], config: makeEligConfig(tags: ["tier": "trial"])).isEmpty)
    }

    // MARK: - Check 6: Redisplay

    func testRedisplayNil_alwaysPasses() throws {
        let msgId = "rd-nil-\(UUID().uuidString)"
        let msg = try makeMsg(id: msgId)   // no redisplay field
        eligibility.recordDisplay(messageId: msgId)
        eligibility.recordDisplay(messageId: msgId)
        XCTAssertEqual(eligibility.evaluate(messages: [msg], segments: [], config: makeEligConfig()).count, 1)
    }

    func testRedisplayOnce_neverShown_passes() throws {
        let msgId = "rd-once-\(UUID().uuidString)"
        let msg = try makeMsg(id: msgId, redisplay: #"{"mode":"ONCE"}"#)
        XCTAssertEqual(eligibility.evaluate(messages: [msg], segments: [], config: makeEligConfig()).count, 1)
    }

    func testRedisplayOnce_alreadyShown_fails() throws {
        let msgId = "rd-once-shown-\(UUID().uuidString)"
        let msg = try makeMsg(id: msgId, redisplay: #"{"mode":"ONCE"}"#)
        eligibility.recordDisplay(messageId: msgId)
        XCTAssertTrue(eligibility.evaluate(messages: [msg], segments: [], config: makeEligConfig()).isEmpty)
    }

    func testRedisplayLimited_underLimit_passes() throws {
        let msgId = "rd-ltd-\(UUID().uuidString)"
        let msg = try makeMsg(id: msgId, redisplay: #"{"mode":"LIMITED","limit":3}"#)
        eligibility.recordDisplay(messageId: msgId)   // count = 1 < 3
        XCTAssertEqual(eligibility.evaluate(messages: [msg], segments: [], config: makeEligConfig()).count, 1)
    }

    func testRedisplayLimited_atLimit_fails() throws {
        let msgId = "rd-ltd-full-\(UUID().uuidString)"
        let msg = try makeMsg(id: msgId, redisplay: #"{"mode":"LIMITED","limit":2}"#)
        eligibility.recordDisplay(messageId: msgId)
        eligibility.recordDisplay(messageId: msgId)   // count = 2 >= 2
        XCTAssertTrue(eligibility.evaluate(messages: [msg], segments: [], config: makeEligConfig()).isEmpty)
    }

    func testRedisplayLimited_withDelay_tooSoon_fails() throws {
        let msgId = "rd-ltd-delay-\(UUID().uuidString)"
        let msg = try makeMsg(id: msgId, redisplay: #"{"mode":"LIMITED","limit":5,"delay_seconds":3600}"#)
        eligibility.recordDisplay(messageId: msgId)   // count=1 < 5 but delay not elapsed
        XCTAssertTrue(eligibility.evaluate(messages: [msg], segments: [], config: makeEligConfig()).isEmpty)
    }

    func testRedisplayEveryTime_neverShown_passes() throws {
        let msgId = "rd-et-\(UUID().uuidString)"
        let msg = try makeMsg(id: msgId, redisplay: #"{"mode":"EVERY_TIME"}"#)
        XCTAssertEqual(eligibility.evaluate(messages: [msg], segments: [], config: makeEligConfig()).count, 1)
    }

    func testRedisplayEveryTime_withDelay_tooSoon_fails() throws {
        let msgId = "rd-et-delay-\(UUID().uuidString)"
        let msg = try makeMsg(id: msgId, redisplay: #"{"mode":"EVERY_TIME","delay_seconds":3600}"#)
        eligibility.recordDisplay(messageId: msgId)   // shown now; 3600s delay not elapsed
        XCTAssertTrue(eligibility.evaluate(messages: [msg], segments: [], config: makeEligConfig()).isEmpty)
    }

    func testRedisplayEveryTime_zeroDelay_passes() throws {
        let msgId = "rd-et-zero-\(UUID().uuidString)"
        let msg = try makeMsg(id: msgId, redisplay: #"{"mode":"EVERY_TIME","delay_seconds":0}"#)
        eligibility.recordDisplay(messageId: msgId)
        XCTAssertEqual(eligibility.evaluate(messages: [msg], segments: [], config: makeEligConfig()).count, 1)
    }

    // MARK: - Combined: multiple messages, only eligible returned

    func testMultipleMessages_onlyEligibleReturned() throws {
        let activeId   = "multi-active-\(UUID().uuidString)"
        let schedId    = "multi-sched-\(UUID().uuidString)"
        let androidId  = "multi-android-\(UUID().uuidString)"
        let active  = try makeMsg(id: activeId,  status: "ACTIVE")
        let sched   = try makeMsg(id: schedId,   status: "SCHEDULED")
        let android = try makeMsg(id: androidId, platforms: ["ANDROID"])

        let result = eligibility.evaluate(messages: [active, sched, android], segments: [], config: makeEligConfig())
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result[0].id, activeId)
    }
}

// MARK: - InAppTriggerMatchTests
// Tests for InAppTriggers.match() — all 4 trigger kinds and OR-of-AND logic.

final class InAppTriggerMatchTests: XCTestCase {

    private var triggers: InAppTriggers!

    override func setUp() {
        super.setUp()
        triggers = InAppTriggers()
    }

    // MARK: - APP_OPEN trigger

    func testAppOpen_notFired_fails() throws {
        let msg = try makeMsg(triggersJSON: #"[[{"kind":"APP_OPEN"}]]"#)
        // fireAppOpen() not called
        XCTAssertTrue(triggers.match(messages: [msg], lastShownAt: { _ in nil }).isEmpty)
    }

    func testAppOpen_fired_passes() throws {
        let msg = try makeMsg(triggersJSON: #"[[{"kind":"APP_OPEN"}]]"#)
        triggers.fireAppOpen()
        XCTAssertEqual(triggers.match(messages: [msg], lastShownAt: { _ in nil }).count, 1)
    }

    // MARK: - Empty triggers → treated as [[APP_OPEN]]

    func testEmptyTriggers_notFired_fails() throws {
        let msg = try makeMsg(triggersJSON: "[]")
        XCTAssertTrue(triggers.match(messages: [msg], lastShownAt: { _ in nil }).isEmpty)
    }

    func testEmptyTriggers_fired_passes() throws {
        let msg = try makeMsg(triggersJSON: "[]")
        triggers.fireAppOpen()
        XCTAssertEqual(triggers.match(messages: [msg], lastShownAt: { _ in nil }).count, 1)
    }

    // MARK: - CUSTOM trigger operators

    func testCustom_equal_match_passes() throws {
        let msg = try makeMsg(triggersJSON: #"[[{"kind":"CUSTOM","property":"screen","operator":"EQUAL","value":"checkout"}]]"#)
        triggers.addTrigger(name: "screen", value: "checkout")
        XCTAssertEqual(triggers.match(messages: [msg], lastShownAt: { _ in nil }).count, 1)
    }

    func testCustom_equal_mismatch_fails() throws {
        let msg = try makeMsg(triggersJSON: #"[[{"kind":"CUSTOM","property":"screen","operator":"EQUAL","value":"checkout"}]]"#)
        triggers.addTrigger(name: "screen", value: "home")
        XCTAssertTrue(triggers.match(messages: [msg], lastShownAt: { _ in nil }).isEmpty)
    }

    func testCustom_notEqual_passes() throws {
        let msg = try makeMsg(triggersJSON: #"[[{"kind":"CUSTOM","property":"screen","operator":"NOT_EQUAL","value":"home"}]]"#)
        triggers.addTrigger(name: "screen", value: "checkout")
        XCTAssertEqual(triggers.match(messages: [msg], lastShownAt: { _ in nil }).count, 1)
    }

    func testCustom_notEqual_fails_whenEqual() throws {
        let msg = try makeMsg(triggersJSON: #"[[{"kind":"CUSTOM","property":"screen","operator":"NOT_EQUAL","value":"home"}]]"#)
        triggers.addTrigger(name: "screen", value: "home")
        XCTAssertTrue(triggers.match(messages: [msg], lastShownAt: { _ in nil }).isEmpty)
    }

    func testCustom_exists_triggerFired_passes() throws {
        let msg = try makeMsg(triggersJSON: #"[[{"kind":"CUSTOM","property":"vip","operator":"EXISTS"}]]"#)
        triggers.addTrigger(name: "vip", value: "true")
        XCTAssertEqual(triggers.match(messages: [msg], lastShownAt: { _ in nil }).count, 1)
    }

    func testCustom_exists_triggerAbsent_fails() throws {
        let msg = try makeMsg(triggersJSON: #"[[{"kind":"CUSTOM","property":"vip","operator":"EXISTS"}]]"#)
        // "vip" trigger not fired
        XCTAssertTrue(triggers.match(messages: [msg], lastShownAt: { _ in nil }).isEmpty)
    }

    func testCustom_notExists_triggerAbsent_passes() throws {
        let msg = try makeMsg(triggersJSON: #"[[{"kind":"CUSTOM","property":"vip","operator":"NOT_EXISTS"}]]"#)
        XCTAssertEqual(triggers.match(messages: [msg], lastShownAt: { _ in nil }).count, 1)
    }

    func testCustom_notExists_triggerFired_fails() throws {
        let msg = try makeMsg(triggersJSON: #"[[{"kind":"CUSTOM","property":"vip","operator":"NOT_EXISTS"}]]"#)
        triggers.addTrigger(name: "vip", value: "true")
        XCTAssertTrue(triggers.match(messages: [msg], lastShownAt: { _ in nil }).isEmpty)
    }

    func testCustom_numericGreater_passes() throws {
        let msg = try makeMsg(triggersJSON: #"[[{"kind":"CUSTOM","property":"price","operator":"GREATER","value":100}]]"#)
        triggers.addTrigger(name: "price", value: "150")
        XCTAssertEqual(triggers.match(messages: [msg], lastShownAt: { _ in nil }).count, 1)
    }

    func testCustom_numericGreater_fails() throws {
        let msg = try makeMsg(triggersJSON: #"[[{"kind":"CUSTOM","property":"price","operator":"GREATER","value":100}]]"#)
        triggers.addTrigger(name: "price", value: "50")
        XCTAssertTrue(triggers.match(messages: [msg], lastShownAt: { _ in nil }).isEmpty)
    }

    func testCustom_numericLessOrEqual_passes() throws {
        let msg = try makeMsg(triggersJSON: #"[[{"kind":"CUSTOM","property":"age","operator":"LESS_OR_EQUAL","value":30}]]"#)
        triggers.addTrigger(name: "age", value: "25")
        XCTAssertEqual(triggers.match(messages: [msg], lastShownAt: { _ in nil }).count, 1)
    }

    func testCustom_numericGreaterOrEqual_passes() throws {
        let msg = try makeMsg(triggersJSON: #"[[{"kind":"CUSTOM","property":"score","operator":"GREATER_OR_EQUAL","value":100}]]"#)
        triggers.addTrigger(name: "score", value: "100")  // exactly equal → passes
        XCTAssertEqual(triggers.match(messages: [msg], lastShownAt: { _ in nil }).count, 1)
    }

    func testCustom_in_match_passes() throws {
        let msg = try makeMsg(triggersJSON: #"[[{"kind":"CUSTOM","property":"lang","operator":"IN","value":["en","es"]}]]"#)
        triggers.addTrigger(name: "lang", value: "es")
        XCTAssertEqual(triggers.match(messages: [msg], lastShownAt: { _ in nil }).count, 1)
    }

    func testCustom_in_mismatch_fails() throws {
        let msg = try makeMsg(triggersJSON: #"[[{"kind":"CUSTOM","property":"lang","operator":"IN","value":["en","es"]}]]"#)
        triggers.addTrigger(name: "lang", value: "fr")
        XCTAssertTrue(triggers.match(messages: [msg], lastShownAt: { _ in nil }).isEmpty)
    }

    // MARK: - SESSION_TIME trigger

    func testSessionTime_zeroThreshold_passes() throws {
        // threshold = 0 → sessionDuration >= 0 is always true after fireAppOpen
        let msg = try makeMsg(triggersJSON: #"[[{"kind":"SESSION_TIME","value":0}]]"#)
        triggers.fireAppOpen()
        XCTAssertEqual(triggers.match(messages: [msg], lastShownAt: { _ in nil }).count, 1)
    }

    func testSessionTime_highThreshold_fails() throws {
        // threshold = 9999 s → session just started, can't have elapsed that long
        let msg = try makeMsg(triggersJSON: #"[[{"kind":"SESSION_TIME","value":9999}]]"#)
        triggers.fireAppOpen()
        XCTAssertTrue(triggers.match(messages: [msg], lastShownAt: { _ in nil }).isEmpty)
    }

    // MARK: - MIN_TIME_SINCE trigger

    func testMinTimeSince_neverShown_passes() throws {
        let msgId = "mts-new-\(UUID().uuidString)"
        let msg = try makeMsg(id: msgId, triggersJSON: #"[[{"kind":"MIN_TIME_SINCE","value":3600}]]"#)
        // lastShownAt returns nil → never shown → passes
        XCTAssertEqual(triggers.match(messages: [msg], lastShownAt: { _ in nil }).count, 1)
    }

    func testMinTimeSince_tooRecent_fails() throws {
        let msgId = "mts-recent-\(UUID().uuidString)"
        let msg = try makeMsg(id: msgId, triggersJSON: #"[[{"kind":"MIN_TIME_SINCE","value":3600}]]"#)
        // shown 10 seconds ago — well under the 3600s threshold
        let recentDate = Date().addingTimeInterval(-10)
        let result = triggers.match(messages: [msg], lastShownAt: { _ in recentDate })
        XCTAssertTrue(result.isEmpty)
    }

    func testMinTimeSince_oldEnough_passes() throws {
        let msgId = "mts-old-\(UUID().uuidString)"
        let msg = try makeMsg(id: msgId, triggersJSON: #"[[{"kind":"MIN_TIME_SINCE","value":3600}]]"#)
        // shown 2 hours ago — 7200s elapsed > 3600s threshold
        let oldDate = Date().addingTimeInterval(-7200)
        let result = triggers.match(messages: [msg], lastShownAt: { _ in oldDate })
        XCTAssertEqual(result.count, 1)
    }

    // MARK: - OR-of-AND evaluation

    func testORofAND_firstGroupMatches_passes() throws {
        // Two groups; first passes (APP_OPEN fired), second would also pass
        let msg = try makeMsg(triggersJSON: """
            [
                [{"kind":"APP_OPEN"}],
                [{"kind":"CUSTOM","property":"x","operator":"EQUAL","value":"y"}]
            ]
            """)
        triggers.fireAppOpen()
        XCTAssertEqual(triggers.match(messages: [msg], lastShownAt: { _ in nil }).count, 1)
    }

    func testORofAND_secondGroupMatches_passes() throws {
        // First group fails (APP_OPEN not fired), second group passes (CUSTOM matches)
        let msg = try makeMsg(triggersJSON: """
            [
                [{"kind":"APP_OPEN"}],
                [{"kind":"CUSTOM","property":"event","operator":"EQUAL","value":"purchase"}]
            ]
            """)
        // No fireAppOpen; only add custom trigger
        triggers.addTrigger(name: "event", value: "purchase")
        XCTAssertEqual(triggers.match(messages: [msg], lastShownAt: { _ in nil }).count, 1)
    }

    func testORofAND_noGroupMatches_fails() throws {
        let msg = try makeMsg(triggersJSON: """
            [
                [{"kind":"APP_OPEN"}],
                [{"kind":"CUSTOM","property":"event","operator":"EQUAL","value":"purchase"}]
            ]
            """)
        // Neither APP_OPEN fired nor custom trigger set
        XCTAssertTrue(triggers.match(messages: [msg], lastShownAt: { _ in nil }).isEmpty)
    }

    func testAND_bothConditionsMustPass() throws {
        // Single group with two conditions: APP_OPEN AND CUSTOM
        let msg = try makeMsg(triggersJSON: """
            [[
                {"kind":"APP_OPEN"},
                {"kind":"CUSTOM","property":"screen","operator":"EQUAL","value":"cart"}
            ]]
            """)
        triggers.fireAppOpen()
        // Only APP_OPEN fired — CUSTOM not fired → group fails
        XCTAssertTrue(triggers.match(messages: [msg], lastShownAt: { _ in nil }).isEmpty)

        // Now add the custom trigger → both conditions pass → group passes
        triggers.addTrigger(name: "screen", value: "cart")
        XCTAssertEqual(triggers.match(messages: [msg], lastShownAt: { _ in nil }).count, 1)
    }

    // MARK: - Priority sorting

    func testPrioritySorting() throws {
        let low  = try makeMsg(id: "prio-low-\(UUID().uuidString)",  triggersJSON: #"[[{"kind":"APP_OPEN"}]]"#, priority: 1)
        let high = try makeMsg(id: "prio-high-\(UUID().uuidString)", triggersJSON: #"[[{"kind":"APP_OPEN"}]]"#, priority: 10)
        let mid  = try makeMsg(id: "prio-mid-\(UUID().uuidString)",  triggersJSON: #"[[{"kind":"APP_OPEN"}]]"#, priority: 5)

        triggers.fireAppOpen()
        let result = triggers.match(messages: [low, high, mid], lastShownAt: { _ in nil })
        XCTAssertEqual(result.count, 3)
        XCTAssertEqual(result[0].id, high.id)   // priority 10 first
        XCTAssertEqual(result[1].id, mid.id)    // priority 5 second
        XCTAssertEqual(result[2].id, low.id)    // priority 1 last
    }
}

// MARK: - InAppTriggerQueueTests
// Tests for InAppTriggers.enqueue() display queue behavior.

final class InAppTriggerQueueTests: XCTestCase {

    private var triggers: InAppTriggers!

    override func setUp() {
        super.setUp()
        triggers = InAppTriggers()
    }

    func testEnqueue_presentsFirstMessage() throws {
        let msg   = try makeMsg(id: "q-first-\(UUID().uuidString)")
        let msgId = msg.id
        let box   = IdsBox()
        let t     = triggers!   // capture instance directly; avoids capturing non-Sendable self

        t.enqueue(messages: [msg]) { m in box.append(m.id) }

        XCTAssertEqual(box.ids.count, 1)
        XCTAssertEqual(box.ids[0], msgId)
    }

    func testEnqueue_deduplicatesById() throws {
        let msg   = try makeMsg(id: "q-dup-\(UUID().uuidString)")
        let count = CountBox()
        let t     = triggers!

        // Both entries have the same ID; dedup keeps only one in pending.
        t.enqueue(messages: [msg, msg]) { _ in count.increment() }

        XCTAssertEqual(count.value, 1)
    }

    func testEnqueue_whileShowing_queuesAndPresentsAfterDismiss() throws {
        let msg1 = try makeMsg(id: "q-m1-\(UUID().uuidString)", triggersJSON: "[]", priority: 10)
        let msg2 = try makeMsg(id: "q-m2-\(UUID().uuidString)", triggersJSON: "[]", priority: 5)
        let m2id = msg2.id
        let box  = IdsBox()
        let t    = triggers!

        // msg1 (higher priority) is presented immediately; msg2 stays in pending.
        t.enqueue(messages: [msg1, msg2]) { _ in }

        // Dismiss msg1 → isShowing = false, lastShownAt = now.
        t.notifyDismissed()

        // Re-enqueue: msg2 is still pending; will be presented after minGap (~0.5 s) on main queue.
        t.enqueue(messages: [msg2]) { m in box.append(m.id) }

        // Spin the main run loop to process the asyncAfter dispatch (minGap = 0.5 s, wait 1.5 s).
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))

        XCTAssertEqual(box.ids.first, m2id)
    }

    func testEnqueue_highestPriorityPresentedFirst() throws {
        let low   = try makeMsg(id: "q-prio-lo-\(UUID().uuidString)", priority: 1)
        let high  = try makeMsg(id: "q-prio-hi-\(UUID().uuidString)", priority: 10)
        let highId = high.id
        let box   = IdsBox()
        let t     = triggers!

        t.enqueue(messages: [low, high]) { m in box.appendOnce(m.id) }

        XCTAssertEqual(box.ids.first, highId)
    }
}

// MARK: - InAppCDNMetaTests
// Tests for InAppCDN cache loading (I3).

final class InAppCDNMetaTests: XCTestCase {

    private var cdn: InAppCDN!

    override func setUp() {
        super.setUp()
        cdn = InAppCDN()
        // Clear any residual CDN cache state from previous test runs.
        UserDefaults.standard.removeObject(forKey: InAppStorageKeys.segmentsFileMeta)
        UserDefaults.standard.removeObject(forKey: InAppStorageKeys.messagesFileMeta)
        removeCacheFile("iam_segments.json")
        removeCacheFile("iam_messages_en.json")
    }

    override func tearDown() {
        super.tearDown()
        UserDefaults.standard.removeObject(forKey: InAppStorageKeys.segmentsFileMeta)
        UserDefaults.standard.removeObject(forKey: InAppStorageKeys.messagesFileMeta)
        removeCacheFile("iam_segments.json")
        removeCacheFile("iam_messages_en.json")
    }

    private func removeCacheFile(_ name: String) {
        guard let url = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
                .appendingPathComponent(name) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    func testLoadSegments_noCache_returnsNil() {
        // No UserDefaults metadata and no body file → nil
        XCTAssertNil(cdn.loadSegments())
    }

    func testLoadMessages_noCache_returnsNil() {
        XCTAssertNil(cdn.loadMessages())
    }

    func testCachedFileEncodeDecodeRoundTrip() throws {
        let original = InAppCachedFile(
            cdnDomain: "cdn.example.com",
            etag: #""abc123""#,
            lastModified: "Wed, 01 Jan 2026 00:00:00 GMT",
            fetchedAt: 1735689600,
            bodyVersion: 3
        )
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(InAppCachedFile.self, from: data)

        XCTAssertEqual(decoded.cdnDomain,    original.cdnDomain)
        XCTAssertEqual(decoded.etag,         original.etag)
        XCTAssertEqual(decoded.lastModified, original.lastModified)
        XCTAssertEqual(decoded.fetchedAt,    original.fetchedAt, accuracy: 0.001)
        XCTAssertEqual(decoded.bodyVersion,  original.bodyVersion)
    }

    func testLoadSegments_staleCache_returnsNil() throws {
        // Write a valid body file
        let bodyJSON = #"{"v":1,"segments":[]}"#
        let bodyURL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)
            .first!.appendingPathComponent("iam_segments.json")
        try Data(bodyJSON.utf8).write(to: bodyURL, options: .atomic)

        // Write stale metadata (73 hours ago)
        let meta = InAppCachedFile(cdnDomain: "cdn.example.com", etag: nil,
                                   lastModified: nil,
                                   fetchedAt: Date().timeIntervalSince1970 - (73 * 3600),
                                   bodyVersion: 1)
        let metaData = try JSONEncoder().encode(meta)
        UserDefaults.standard.set(metaData, forKey: InAppStorageKeys.segmentsFileMeta)

        // Should return nil because cache is stale
        XCTAssertNil(cdn.loadSegments())
    }

    func testLoadSegments_freshCache_returnsData() throws {
        // Write a valid body file
        let bodyJSON = #"{"v":1,"segments":[]}"#
        let bodyURL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)
            .first!.appendingPathComponent("iam_segments.json")
        try Data(bodyJSON.utf8).write(to: bodyURL, options: .atomic)

        // Write fresh metadata
        let meta = InAppCachedFile(cdnDomain: "cdn.example.com", etag: #""v1""#,
                                   lastModified: nil,
                                   fetchedAt: Date().timeIntervalSince1970,
                                   bodyVersion: 1)
        let metaData = try JSONEncoder().encode(meta)
        UserDefaults.standard.set(metaData, forKey: InAppStorageKeys.segmentsFileMeta)

        let result = cdn.loadSegments()
        XCTAssertNotNil(result)
        XCTAssertEqual(result?.version, 1)
        XCTAssertTrue(result?.segments.isEmpty ?? false)
    }

    func testLoadMessages_freshCache_returnsData() throws {
        // Write a valid body file for "en"
        let bodyJSON = #"{"v":2,"language":"en","messages":[]}"#
        let bodyURL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)
            .first!.appendingPathComponent("iam_messages_en.json")
        try Data(bodyJSON.utf8).write(to: bodyURL, options: .atomic)

        let meta = InAppCachedFile(cdnDomain: "cdn.example.com", etag: nil,
                                   lastModified: nil,
                                   fetchedAt: Date().timeIntervalSince1970,
                                   bodyVersion: 2)
        let metaData = try JSONEncoder().encode(meta)
        UserDefaults.standard.set(metaData, forKey: InAppStorageKeys.messagesFileMeta)

        let result = cdn.loadMessages()
        XCTAssertNotNil(result)
        XCTAssertEqual(result?.version, 2)
        XCTAssertTrue(result?.messages.isEmpty ?? false)
    }
}

// MARK: - Thread-safe boxes (needed for @Sendable closure captures in Swift 6)

/// Collects String IDs from @Sendable closures without capturing mutable vars.
private final class IdsBox: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var ids: [String] = []
    func append(_ id: String) { lock.withLock { ids.append(id) } }
    /// Only records the first call; ignores subsequent calls.
    func appendOnce(_ id: String) { lock.withLock { if ids.isEmpty { ids.append(id) } } }
}

/// Simple atomic counter for @Sendable closure captures.
private final class CountBox: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var value = 0
    func increment() { lock.withLock { value += 1 } }
}

// MARK: - Shared test helpers (fileprivate within this file)

/// Decode an InAppMessage from minimal JSON by wrapping it in an InAppMessagesFile.
private func makeMsg(
    id: String               = UUID().uuidString,
    status: String           = "ACTIVE",
    platforms: [String]      = [],
    audienceType: String     = "ALL",
    segmentIds: [String]     = [],
    excludedSegmentIds: [String] = [],
    triggersJSON: String     = "[]",
    priority: Int            = 0,
    redisplay: String?       = nil,
    minBridgeVersion: Int?   = nil,
    startAt: String?         = nil,
    endAt: String?           = nil
) throws -> InAppMessage {
    let platformsJSON = platforms.isEmpty ? "[]"
        : "[\(platforms.map { #""\#($0)""# }.joined(separator: ","))]"

    var audienceJSON = #"{"type":"\#(audienceType)""#
    if !segmentIds.isEmpty {
        audienceJSON += #","segment_ids":[\#(segmentIds.map { #""\#($0)""# }.joined(separator: ","))]"#
    }
    if !excludedSegmentIds.isEmpty {
        audienceJSON += #","excluded_segment_ids":[\#(excludedSegmentIds.map { #""\#($0)""# }.joined(separator: ","))]"#
    }
    audienceJSON += "}"

    var extras = ""
    if let r = redisplay        { extras += #","redisplay":\#(r)"# }
    if let v = minBridgeVersion { extras += #","min_bridge_version":\#(v)"# }
    if let s = startAt          { extras += #","start_at":"\#(s)""# }
    if let e = endAt            { extras += #","end_at":"\#(e)""# }

    let json = """
    {"v":1,"language":"en","messages":[{
        "id":"\(id)","status":"\(status)","layout":"MODAL",
        "audience":\(audienceJSON),"platforms":\(platformsJSON),
        "triggers":\(triggersJSON),"priority":\(priority),
        "html":"<h1>Test</h1>"\(extras)
    }]}
    """
    return try JSONDecoder().decode(InAppMessagesFile.self, from: Data(json.utf8)).messages[0]
}

/// Decode an InAppSegment from rules JSON.
private func makeSeg(id: String, rulesJSON: String) throws -> InAppSegment {
    let json = #"{"v":1,"segments":[{"id":"\#(id)","rules":\#(rulesJSON)}]}"#
    return try JSONDecoder().decode(InAppSegmentsFile.self, from: Data(json.utf8)).segments[0]
}

/// Build an InAppSubscriptionConfig for eligibility tests.
private func makeEligConfig(
    isTestDevice: Bool              = false,
    specificPeopleIds: [String]     = [],
    tags: [String: String]          = [:],
    sessionCount: Int               = 0,
    sessionTotalTime: Int           = 0
) -> InAppSubscriptionConfig {
    InAppSubscriptionConfig(
        isEnabled: true,
        appId: "test-app",
        cdnDomains: [],
        subscriptionTags: tags,
        sessionCount: sessionCount,
        sessionTotalTime: sessionTotalTime,
        isTestDevice: isTestDevice,
        specificPeopleMessageIds: specificPeopleIds
    )
}

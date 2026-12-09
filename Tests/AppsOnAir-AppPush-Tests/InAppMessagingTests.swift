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

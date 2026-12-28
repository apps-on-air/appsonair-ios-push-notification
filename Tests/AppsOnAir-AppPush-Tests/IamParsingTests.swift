import XCTest
@testable import AppsOnAir_AppPush

/// Items 11, 13, 19, 22–24, 29, 32, 55: config, files, messages and rules fail closed.
final class IamMessageParserTests: XCTestCase {

    private func parse(_ extra: String, layout: String = "MODAL") -> IamMessageParser.Result {
        IamMessageParser.parse(IamFixtures.json(IamFixtures.messageJSON(layout: layout, extra: extra)))
    }

    func testBadTriggerDropsMessage_notAppOpen() {
        // item 32: an unreadable trigger used to turn the message into "on app open".
        XCTAssertNil(parse(#""triggers":[[{"kind":"APP_OPEN"}]]"#).message)
        XCTAssertNil(parse(#""triggers":"oops""#).message)
        XCTAssertNil(parse(#""triggers":[[{"kind":"CUSTOM","operator":"EQUAL"}]]"#).message, "no property")
        XCTAssertNil(parse(#""triggers":[[]]"#).message, "only empty groups")
    }

    func testNoTriggersIsAppOpen() {
        XCTAssertTrue(parse("").message!.delivery.isOnAppOpen)
    }

    func testTimerDefaultsToGreaterOrEqual() {
        let m = parse(#""triggers":[[{"kind":"SESSION_TIME","value":30}]]"#).message!
        XCTAssertEqual(m.delivery.triggers[0][0].op, .greaterOrEqual)
        XCTAssertEqual(m.delivery.triggers[0][0].timerSeconds, 30)
    }

    func testHtmlChecks() {
        // item 24
        let empty = IamMessageParser.parse(IamFixtures.json(#"{"id":"x","layout":"MODAL","html":"  "}"#))
        XCTAssertNil(empty.message)
        let big = String(repeating: "a", count: 64 * 1024 + 1)
        XCTAssertNil(IamMessageParser.parse(IamFixtures.json(#"{"id":"x","layout":"MODAL","html":"\#(big)"}"#)).message)
        let newer = parse(#""min_bridge_version":2"#)
        XCTAssertNil(newer.message)
        XCTAssertTrue(newer.problems.contains { $0.contains(IamMessageParser.needsNewerBridge) })
    }

    func testUnknownLayoutOrStatusOrAudienceDropsMessage() {
        // item 22: bad fields fail closed.
        XCTAssertNil(IamMessageParser.parse(IamFixtures.json(#"{"id":"x","layout":"POPUP","html":"<p>"}"#)).message)
        XCTAssertNil(parse(#""status":"PAUSED""#).message)
        XCTAssertNil(parse(#""audience":{"type":"EVERYONE"}"#).message)
        XCTAssertNil(parse(#""redisplay":{"mode":"LIMITED","limit":0}"#).message)
        XCTAssertNil(parse(#""start_at":"tomorrow""#).message)
    }

    func testScheduledStatusIsKept() {
        // item 25: SCHEDULED is gated by start_at only.
        let m = parse(#""status":"SCHEDULED","start_at":"2030-01-01T00:00:00Z""#).message!
        XCTAssertEqual(m.delivery.status, .scheduled)
        XCTAssertEqual(m.delivery.startAtMs, 1_893_456_000_000)
        XCTAssertEqual(parse(#""start_at":"2030-01-01T00:00:00.500Z""#).message!.delivery.startAtMs, 1_893_456_000_500)
    }

    func testActionDefaults() {
        // item 60: close defaults true; page actions never close; prompts always close.
        let m = parse(#"""
        "pages":[{"id":"p1"},{"id":"p2"}],
        "actions":[
          {"id":"a","type":"OPEN_URL","url":"https://x.test"},
          {"id":"b","type":"NEXT_PAGE","close":true},
          {"id":"c","type":"PUSH_PROMPT","close":false},
          {"id":"d","type":"OPEN_URL","url":"https://x.test","close":false,"target":"IN_APP"},
          {"id":"e","type":"GO_TO_PAGE"},
          {"id":"f","type":"WAVE"}
        ]
        """#).message!
        XCTAssertEqual(m.actions["a"]?.close, true)
        XCTAssertEqual(m.actions["a"]?.target, .browser)
        XCTAssertEqual(m.actions["b"]?.close, false)
        XCTAssertEqual(m.actions["c"]?.close, true)
        XCTAssertEqual(m.actions["d"]?.close, false)
        XCTAssertEqual(m.actions["d"]?.target, .inApp)
        XCTAssertNil(m.actions["e"], "GO_TO_PAGE without page_id dropped")
        XCTAssertNil(m.actions["f"], "unknown type dropped")
        XCTAssertEqual(m.pages, ["p1", "p2"])
    }

    func testCustomDataAllOrNothing() {
        let ok = parse(#""actions":[{"id":"c","type":"CUSTOM","name":"n","data":{"a":1,"b":"x","c":true,"d":1.5}}]"#).message!
        let data = ok.actions["c"]!.data.mapValues(InAppRuleValue.init)
        XCTAssertEqual(data["a"], .int(1))
        XCTAssertEqual(data["b"], .string("x"))
        XCTAssertEqual(data["c"], .bool(true))
        XCTAssertEqual(data["d"], .double(1.5))
        let reserved = parse(#""actions":[{"id":"c","type":"CUSTOM","name":"n","data":{"aoa_x":1,"b":2}}]"#).message!
        XCTAssertEqual(reserved.actions["c"]?.data, [:])
    }

    func testTapOutsideDefaultDependsOnPosition() {
        // open decision 6 / item 55
        XCTAssertTrue(parse("").message!.style.dismissOnOutsideClick)
        XCTAssertFalse(parse(#""style":{}"#, layout: "BANNER_TOP").message!.style.dismissOnOutsideClick)
        XCTAssertFalse(parse(#""style":{"display_position":"TOP"}"#, layout: "HTML").message!.style.dismissOnOutsideClick)
        XCTAssertTrue(parse(#""style":{"display_position":"CENTER"}"#, layout: "HTML").message!.style.dismissOnOutsideClick)
    }

    func testHtmlPositionMapsToLayout() {
        XCTAssertEqual(parse(#""style":{"display_position":"BOTTOM"}"#, layout: "HTML").message!.position, .bannerBottom)
        XCTAssertEqual(parse(#""style":{"display_position":"FULL"}"#, layout: "HTML").message!.position, .fullScreen)
        XCTAssertEqual(parse("", layout: "BANNER_TOP").message!.position, .bannerTop)
    }

    func testOverlayColor() {
        let c = IamMessageParser.parseCssColor("#00000080")!
        XCTAssertEqual(c.alpha, 128.0 / 255, accuracy: 0.001)
        XCTAssertNil(IamMessageParser.parseCssColor("red"))
    }
}

final class IamConfigParserTests: XCTestCase {

    private func body(_ text: String) -> [String: IamJSON] { IamFixtures.json(text).object! }

    func testMissingFlagSkipsWholeConfig() {
        XCTAssertFalse(SubscriptionConfigParser.hasConfig(body(#"{"cdnDomains":["a.test"]}"#)))
    }

    func testBadFieldsKeepPreviousValues() {
        // item 11: no cdnDomains used to save [] and stop refreshing forever.
        var previous = IamSubscriptionConfig()
        previous.cdnDomains = ["old.test"]
        previous.sessionCount = 7
        previous.isTestDevice = true
        let r = SubscriptionConfigParser.parse(body(#"{"isInAppMessagingEnabled":true,"sessionCount":"x","isTestDevice":1}"#),
                                               previous: previous, nowMs: 5)
        XCTAssertTrue(r.config.isIAMEnabled)
        XCTAssertEqual(r.config.cdnDomains, ["old.test"])
        XCTAssertEqual(r.config.sessionCount, 7)
        XCTAssertTrue(r.config.isTestDevice)
        XCTAssertEqual(r.config.receivedAtMs, 5)
        XCTAssertFalse(r.warnings.isEmpty)
    }

    func testDomainsCleaned() {
        let hosts = (0..<12).map { "\"h\($0).test\"" }.joined(separator: ",")
        let r = SubscriptionConfigParser.parse(
            body(#"{"isInAppMessagingEnabled":true,"cdnDomains":["CDN.Test","cdn.test","bad host","https://x.test",\#(hosts)]}"#),
            previous: IamSubscriptionConfig(), nowMs: 1)
        XCTAssertEqual(r.config.cdnDomains.first, "cdn.test")
        XCTAssertEqual(r.config.cdnDomains.count, 10)
        XCTAssertFalse(r.config.cdnDomains.contains("bad host"))
    }

    func testDomainsMayCarryAPathPrefixWhosePathCaseIsKept() {
        let r = SubscriptionConfigParser.parse(
            body(#"{"isInAppMessagingEnabled":true,"cdnDomains":["AppsOnAir-Local.b-cdn.net/App-Details/","cdn.test/a/../b","cdn.test/a?x=1"]}"#),
            previous: IamSubscriptionConfig(), nowMs: 1)
        XCTAssertEqual(r.config.cdnDomains, ["appsonair-local.b-cdn.net/App-Details"])
        XCTAssertEqual(r.warnings.filter { $0.hasPrefix("cdnDomains[") }.count, 2)
    }

    func testCdnDomainNormalize() {
        XCTAssertEqual(IamCdnDomain.normalize(" CDN.AppsOnAir.com "), "cdn.appsonair.com")
        XCTAssertEqual(IamCdnDomain.normalize("appsonair-local.b-cdn.net/app-details/"), "appsonair-local.b-cdn.net/app-details")
        XCTAssertEqual(IamCdnDomain.normalize("CDN.appsonair.com/A/b_c/d.e~f"), "cdn.appsonair.com/A/b_c/d.e~f")
        let bad: [String?] = [
            nil, "", "/", "https://cdn.appsonair.com", "cdn.appsonair.com:8443", "localhost", "10.0.0.1",
            "cdn.appsonair.com/a/../b", "cdn.appsonair.com/./a", "cdn.appsonair.com//a", "cdn.appsonair.com/a?x=1",
            "cdn.appsonair.com/a#f", "cdn.appsonair.com/a%2fb", "cdn.appsonair.com/a b", "user@cdn.appsonair.com",
            "cdn.appsonair.com/" + Array(repeating: "s", count: 9).joined(separator: "/"),
        ]
        for b in bad { XCTAssertNil(IamCdnDomain.normalize(b), "should reject \(b ?? "nil")") }
        XCTAssertEqual(IamCdnDomain.sanitize(["B.appsonair.com/x/", "bad", "a.appsonair.com", "b.appsonair.com/x"]),
                       ["b.appsonair.com/x", "a.appsonair.com"])
    }

    func testConfigStoreIsTiedToAppId() {
        // item 14
        let dir = IamFixtures.tempDir()
        var c = IamSubscriptionConfig()
        c.isIAMEnabled = true
        c.cdnDomains = ["cdn.test"]
        c.receivedAtMs = 9
        IamConfigStore(dir: dir, appId: "A").save(c)
        XCTAssertEqual(IamConfigStore(dir: dir, appId: "A").load(), c)
        XCTAssertNil(IamConfigStore(dir: dir, appId: "B").load())
        XCTAssertTrue(IamConfigStore(dir: dir, appId: "B").belongsToOtherApp())
        XCTAssertFalse(IamConfigStore(dir: dir, appId: "A").belongsToOtherApp())
    }
}

final class IamResourceTests: XCTestCase {

    func testFileValidation() {
        // item 19: `{}` must never replace a good cache.
        let r = IamCdnResource.messages(language: "en")
        XCTAssertNotNil(r.validate(IamFixtures.json("{}")))
        XCTAssertNotNil(r.validate(IamFixtures.json(#"{"v":1.5,"messages":[]}"#)))
        XCTAssertNotNil(r.validate(IamFixtures.json(#"{"v":2,"messages":[]}"#)))
        XCTAssertNotNil(r.validate(IamFixtures.json(#"{"v":1,"messages":{}}"#)))
        XCTAssertNil(r.validate(IamFixtures.json(#"{"v":1,"messages":[]}"#)))
        XCTAssertNotNil(IamCdnResource.segments.validate(IamFixtures.json(#"{"v":1,"messages":[]}"#)))
    }

    func testLanguageCandidates() {
        // item 17
        XCTAssertEqual(IamCdnResource.languageCandidates("pt_BR"), ["pt-br", "pt", "en"])
        XCTAssertEqual(IamCdnResource.languageCandidates("en"), ["en"])
        XCTAssertEqual(IamCdnResource.languageCandidates("??"), ["en"])
        XCTAssertNotEqual(IamCdnResource.messages(language: "fr").fileName, IamCdnResource.messages(language: "de").fileName)
    }
}

@MainActor
final class IamRuleTests: XCTestCase {

    func testCompareTypes() {
        // item 29: numbers compare as numbers, text as text, booleans as booleans.
        XCTAssertTrue(IamCompare.compare(.greater, expected: .scalar(.number(9)), actual: .string("10")))
        XCTAssertTrue(IamCompare.compare(.equal, expected: .scalar(.bool(true)), actual: .string("true")))
        XCTAssertTrue(IamCompare.compare(.in, expected: .list([.string("a"), .string("b")]), actual: .string("b")))
        XCTAssertFalse(IamCompare.compare(.equal, expected: .scalar(.string("a")), actual: nil))
        XCTAssertTrue(IamCompare.compare(.notExists, expected: nil, actual: nil))
    }

    func testVersionCompare() {
        XCTAssertLessThan(IamSegmentEvaluator.compareVersions("1.9", "1.10") ?? 0, 0)
        XCTAssertEqual(IamSegmentEvaluator.compareVersions("2.0", "2"), 0)
    }

    func testResponseTagsStringifyNumbersAndBools() {
        // item 13
        let tags = AppPushService.responseTags(["a": 1, "b": true, "c": "x", "d": 1.5, "e": ["no"]])
        XCTAssertEqual(tags, ["a": "1", "b": "true", "c": "x", "d": "1.5"])
        let list = AppPushService.responseTags([["key": "k", "value": 2]])
        XCTAssertEqual(list, ["k": "2"])
    }
}

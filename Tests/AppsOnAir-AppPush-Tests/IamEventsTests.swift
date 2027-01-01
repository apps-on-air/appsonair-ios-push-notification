import XCTest
@testable import AppsOnAir_AppPush

// MARK: - Event queue (items 1, 2, 6)

@MainActor
final class IamEventQueueTests: XCTestCase {

    var clock: FakeScheduler!
    var sent: [(path: String, body: IamJSON)] = []
    var replies: [IamApiResult] = []
    var pendingDone: [(IamApiResult) -> Void] = []
    var subscription: String? = "sub-1"
    var autoReply = true

    override func setUp() async throws {
        clock = FakeScheduler()
        sent = []
        replies = []
        pendingDone = []
        subscription = "sub-1"
        autoReply = true
    }

    private func makeQueue(dir: URL? = nil) -> IamEventQueue {
        IamEventQueue(dir: dir, subscriptionId: { [unowned self] in self.subscription }, sessionId: { "sess-now" },
                      schedule: clock.schedule, clock: { [unowned self] in self.clock.now },
                      send: { [unowned self] path, body, done in
                          self.sent.append((path, body))
                          if self.autoReply { done(self.replies.isEmpty ? .success(nil) : self.replies.removeFirst()) }
                          else { self.pendingDone.append(done) }
                      })
    }

    private func event(_ type: IamEventType = .impression, id: String = "m1", session: String? = "sess-1", at: Int? = nil) -> IamEvent {
        IamEvent(type: type, messageId: id, displayId: "disp-uuid-1", language: "en", timestampMs: at ?? clock.now,
                 extras: ["renderer": .string("html")], sessionId: session)
    }

    func testBodyShape() {
        let q = makeQueue()
        q.enqueue(event())
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(sent[0].path, "in-app-messages/m1/impression")
        let body = sent[0].body
        XCTAssertEqual(body["subscription_id"]?.string, "sub-1")
        XCTAssertEqual(body["session_id"]?.string, "sess-1")
        XCTAssertEqual(body["display_id"]?.string, "disp-uuid-1")
        XCTAssertEqual(body["language"]?.string, "en")
        XCTAssertEqual(body["platform"]?.string, "IOS")
        XCTAssertEqual(body["occurred_at"], .int(clock.now))
        XCTAssertEqual(body["renderer"]?.string, "html")
        XCTAssertTrue(q.pending.isEmpty)
    }

    func testSavedEventsAreHeldWithoutConsent() {
        var consent = true
        let q = IamEventQueue(dir: nil, subscriptionId: { "sub" }, sessionId: { "s" }, consent: { consent },
                              schedule: clock.schedule, clock: { [unowned self] in self.clock.now },
                              send: { [unowned self] path, body, done in self.sent.append((path, body)); self.pendingDone.append(done) })
        q.enqueue(event())
        q.enqueue(event(.dismiss))
        consent = false
        pendingDone[0](.success(nil))
        q.flush()
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(q.pending.count, 1)
        consent = true
        q.flush()
        XCTAssertEqual(sent.count, 2)
    }

    func testHeldWithoutSubscription() {
        // item 1: events were sent with a nil subscription id and lost.
        subscription = nil
        let q = makeQueue()
        q.enqueue(event(session: nil))
        XCTAssertTrue(sent.isEmpty)
        subscription = "sub-2"
        q.flush()
        XCTAssertEqual(sent.first?.body["subscription_id"]?.string, "sub-2")
        XCTAssertEqual(sent.first?.body["session_id"]?.string, "sess-now", "no stored session: the current one")
    }

    func testFinal4xxDropsAndRetryableBacksOff() {
        replies = [.failure(code: 400, retryable: false, retryAfterMs: nil, message: ""),
                   .failure(code: 503, retryable: true, retryAfterMs: nil, message: ""),
                   .failure(code: 503, retryable: true, retryAfterMs: nil, message: "")]
        let q = makeQueue()
        q.enqueue(event(id: "a"))
        XCTAssertTrue(q.pending.isEmpty, "400 removes the event")
        q.enqueue(event(id: "b"))
        XCTAssertEqual(q.pending.count, 1)
        clock.advance(1_999)
        XCTAssertEqual(sent.count, 2)
        clock.advance(1)
        XCTAssertEqual(sent.count, 3)
        clock.advance(3_999)
        XCTAssertEqual(sent.count, 3, "2 s × 2ⁿ")
        clock.advance(1)
        XCTAssertEqual(sent.count, 4)
        XCTAssertTrue(q.pending.isEmpty)
    }

    func testRetryAfter() {
        replies = [.failure(code: 429, retryable: true, retryAfterMs: 30_000, message: "")]
        let q = makeQueue()
        q.enqueue(event())
        clock.advance(29_999)
        XCTAssertEqual(sent.count, 1)
        clock.advance(1)
        XCTAssertEqual(sent.count, 2)
        XCTAssertTrue(q.pending.isEmpty)
    }

    func testOneAtATimeInOrder() {
        autoReply = false
        let q = makeQueue()
        q.enqueue(event(id: "a"))
        q.enqueue(event(id: "b"))
        XCTAssertEqual(sent.count, 1)
        pendingDone.removeFirst()(.success(nil))
        XCTAssertEqual(sent.map(\.path), ["in-app-messages/a/impression", "in-app-messages/b/impression"])
    }

    func testCapDropsPageViewsFirstAndOldEvents() {
        subscription = nil
        let q = makeQueue()
        q.enqueue(event(.pageView, id: "pv"))
        q.enqueue(event(id: "old", at: clock.now - IamEventQueue.maxAgeMs - 1))
        for i in 0..<500 { q.enqueue(event(id: "e\(i)")) }
        XCTAssertEqual(q.pending.count, 500)
        XCTAssertFalse(q.pending.contains { $0.messageId == "pv" || $0.messageId == "old" })
    }

    func testPersistedAcrossLaunches() {
        subscription = nil
        let dir = IamFixtures.tempDir()
        makeQueue(dir: dir).enqueue(event(.click, id: "x"))
        let reloaded = makeQueue(dir: dir)
        XCTAssertEqual(reloaded.pending.map(\.messageId), ["x"])
        XCTAssertEqual(reloaded.pending.first?.sessionId, "sess-1")
    }

    func testRetryAfterHeaderParsing() {
        let r = HTTPURLResponse(url: URL(string: "https://x.test")!, statusCode: 429, httpVersion: nil, headerFields: ["Retry-After": "12"])!
        guard case .failure(429, true, 12_000, _) = IamApi.interpret(data: Data(), response: r) else { return XCTFail() }
        let ok = HTTPURLResponse(url: URL(string: "https://x.test")!, statusCode: 409, httpVersion: nil, headerFields: nil)!
        guard case .success = IamApi.interpret(data: Data(), response: ok) else { return XCTFail("duplicate is a success") }
    }
}

// MARK: - Public events (items 3, 4, 7, 8)

@MainActor
final class IamPublicEventsTests: XCTestCase {

    final class Lifecycle: InAppLifecycleListener {
        var log: [String] = []
        var prevent = false
        func iamWillDisplay(event: InAppWillDisplayEvent) { log.append("will"); if prevent { event.preventDefault() } }
        func iamDidDisplay(event: InAppDisplayEvent) { log.append("did") }
        func iamWillDismiss(event: InAppWillDismissEvent) { log.append("willDismiss:\(event.reason.rawValue)") }
        func iamDidDismiss(event: InAppDidDismissEvent) { log.append("didDismiss:\(event.reason.rawValue)") }
    }
    final class Clicks: InAppClickListener {
        var events: [InAppClickEvent] = []
        func iamDidClick(event: InAppClickEvent) { events.append(event) }
    }

    var sent: [(String, IamJSON)] = []
    var consent = true
    var state: IamDisplayState!
    var lifecycle: Lifecycle!
    var clicks: Clicks!
    var errors: [PushError] = []

    private func make() -> IamPublicEvents {
        state = IamDisplayState(dir: nil)
        lifecycle = Lifecycle()
        clicks = Clicks()
        let queue = IamEventQueue(dir: nil, subscriptionId: { "sub" }, sessionId: { "s" },
                                  send: { [unowned self] p, b, done in self.sent.append((p, b)); done(.success(nil)) })
        return IamPublicEvents(lifecycle: { [unowned self] in [self.lifecycle] }, clicks: { [unowned self] in [self.clicks] },
                               state: state, queue: queue, language: { "fr" }, consent: { [unowned self] in self.consent },
                               sessionId: { "s" }, emitError: { [unowned self] in self.errors.append($0) })
    }

    private func click(_ type: InAppActionType, closing: Bool, page: String? = "p2") -> InAppClickResult {
        InAppClickResult(actionId: "a1", actionType: type, url: nil, urlTarget: nil, pageId: page,
                         customName: nil, customData: [:], closingMessage: closing)
    }

    func testClickThatClosesSendsNoDismiss() {
        let e = make()
        let m = IamFixtures.message()
        XCTAssertTrue(e.onWillDisplay(m))
        state.recordShown(m.id, nowMs: 1)
        e.onDisplayed(m, timeToVisibleMs: 42)
        e.onClickRecorded(m, click(.close, closing: true))
        e.onClick(m, click(.close, closing: true))
        e.onWillDismiss(m, reason: .action)
        e.onDismissed(m, reason: .action, wasDisplayed: true)
        XCTAssertEqual(sent.map(\.0), ["in-app-messages/m1/impression", "in-app-messages/m1/click"])
        XCTAssertEqual(sent[0].1["ttv_ms"], .int(42))
        XCTAssertEqual(sent[0].1["renderer"]?.string, "html")
        XCTAssertEqual(sent[0].1["language"]?.string, "fr")
        XCTAssertEqual(sent[1].1["action_type"]?.string, "CLOSE")
        XCTAssertEqual(sent[1].1["page_id"]?.string, "p2")
        XCTAssertEqual(lifecycle.log, ["will", "did", "willDismiss:ACTION", "didDismiss:ACTION"])
        XCTAssertEqual(clicks.events.first?.result.pageId, "p2")
        XCTAssertEqual(state["m1"]?.clicked, true)
    }

    func testOtherDismissIsSent() {
        let e = make()
        let m = IamFixtures.message()
        _ = e.onWillDisplay(m)
        state.recordShown(m.id, nowMs: 1)
        e.onDisplayed(m, timeToVisibleMs: nil)
        e.onDismissed(m, reason: .backdrop, wasDisplayed: true)
        XCTAssertEqual(sent.last?.0, "in-app-messages/m1/dismiss")
        XCTAssertEqual(sent.last?.1["reason"]?.string, "BACKDROP")
    }

    func testNoConsentOrPreviewSendsNothing() {
        let e = make()
        consent = false
        let m = IamFixtures.message()
        state.recordShown(m.id, nowMs: 1)
        e.onDisplayed(m, timeToVisibleMs: 1)
        consent = true
        var p = IamFixtures.message(id: "p")
        p.isPreview = true
        state.recordShown("p", nowMs: 1)
        e.onDisplayed(p, timeToVisibleMs: 1)
        e.onPageView(p, pageId: "x")
        XCTAssertTrue(sent.isEmpty)
    }

    func testPreventDefault() {
        let e = make()
        lifecycle.prevent = true
        XCTAssertFalse(e.onWillDisplay(IamFixtures.message()))
    }

    func testErrorsGoToPushListener() {
        let e = make()
        e.onError(IamFixtures.message(), code: .iamActionRejected, detail: "x")
        XCTAssertEqual(errors.first?.code, .iamActionRejected)
    }
}

// MARK: - Previews (item 10)

@MainActor
final class IamPreviewsTests: XCTestCase {

    func testPreviewIdInAdditionalData() {
        let key = IamPreviews.previewKey
        XCTAssertEqual(IamPreviews.previewId(in: ["additional_data": [key: "pv_1"]]), "pv_1") // APNs
        XCTAssertEqual(IamPreviews.previewId(in: ["additional_data": "{\"\(key)\":\"pv_2\"}"]), "pv_2")
        XCTAssertNil(IamPreviews.previewId(in: ["additional_data": ["screen": "home"]]))
        XCTAssertNil(IamPreviews.previewId(in: ["additional_data": "not json"]))
    }

    func testPreviewPushFetchesAndShowsOnce() {
        var gets: [String] = []
        var shown: [IamMessage] = []
        let item = IamFixtures.json(IamFixtures.messageJSON(id: "pm", extra: #""start_at":"2099-01-01T00:00:00Z""#))
        let previews = IamPreviews(show: { shown.append($0) }, isForeground: { true },
                                   get: { path, done in gets.append(path); done(.success(.object(["in_app_message": item]))) })
        XCTAssertFalse(previews.handlePush(["aps": [:]]))
        XCTAssertTrue(previews.handlePush([IamPreviews.previewKey: "bad id!"]))
        XCTAssertTrue(gets.isEmpty)
        XCTAssertTrue(previews.handlePush([IamPreviews.previewKey: "pv_1"]))
        XCTAssertTrue(previews.handlePush([IamPreviews.previewKey: "pv_1"]))
        XCTAssertEqual(gets, ["in-app-messages/previews/pv_1"])
        XCTAssertEqual(shown.count, 1)
        XCTAssertTrue(shown[0].isPreview)
        XCTAssertNil(shown[0].delivery.startAtMs, "schedule ignored")
    }

    func testHeldInBackgroundFor10Minutes() {
        var now = 0
        var foreground = false
        var shown = 0
        let item = IamFixtures.json(IamFixtures.messageJSON(id: "pm"))
        let previews = IamPreviews(show: { _ in shown += 1 }, isForeground: { foreground }, clock: { now },
                                   get: { _, done in done(.success(item)) })
        _ = previews.handlePush([IamPreviews.previewKey: "a"])
        now = IamPreviews.holdMs + 1
        foreground = true
        previews.onForeground()
        XCTAssertEqual(shown, 0, "expired")
        foreground = false
        _ = previews.handlePush([IamPreviews.previewKey: "b"])
        previews.onForeground()
        XCTAssertEqual(shown, 1)
    }

    private func item(_ id: String) -> IamJSON { IamFixtures.json(IamFixtures.messageJSON(id: id)) }

    private func pending(_ list: [(String, String)]) -> IamJSON {
        .object(["previews": .array(list.map { .object(["preview_id": .string($0.0), "expires_at": .string($0.1)]) })])
    }

    func testOnlyTheNewestPendingPreviewShows() {
        var gets: [String] = []
        var shown: [String] = []
        let list = pending([("new", "2030-01-01T00:09:00Z"), ("old", "2030-01-01T00:01:00Z")])
        let previews = IamPreviews(show: { shown.append($0.id) }, isForeground: { true }, get: { path, done in
            gets.append(path)
            done(.success(path.hasPrefix("subscriptions") ? list : self.item(path.hasSuffix("new") ? "m-new" : "m-old")))
        }, subscriptionId: { "sid" }, isTestDevice: { true })
        previews.checkPending()
        XCTAssertEqual(shown, ["m-new"])
        _ = previews.handlePush([IamPreviews.previewKey: "old"])
        XCTAssertEqual(shown, ["m-new"], "an older test never comes back")
        XCTAssertEqual(gets.count, 2)
    }

    func testAnOlderPendingPreviewShowsWhenTheNewestIsGone() {
        var shown: [String] = []
        let list = pending([("old", "2030-01-01T00:01:00Z"), ("new", "2030-01-01T00:09:00Z")])
        let previews = IamPreviews(show: { shown.append($0.id) }, isForeground: { true }, get: { path, done in
            if path.hasSuffix("new") { return done(.failure(code: 404, retryable: false, retryAfterMs: nil, message: "gone")) }
            done(.success(path.hasPrefix("subscriptions") ? list : self.item("m-old")))
        }, subscriptionId: { "sid" }, isTestDevice: { true })
        previews.checkPending()
        XCTAssertEqual(shown, ["m-old"])
    }

    func testAPreviewThatDownloadsLateDoesNotReplaceANewerOne() {
        var shown: [String] = []
        var answers: [String: @MainActor (IamApiResult) -> Void] = [:]
        let previews = IamPreviews(show: { shown.append($0.id) }, isForeground: { true },
                                   get: { path, done in answers[path] = done })
        _ = previews.handlePush([IamPreviews.previewKey: "one"])
        _ = previews.handlePush([IamPreviews.previewKey: "two"])
        answers["in-app-messages/previews/two"]?(.success(item("m2")))
        answers["in-app-messages/previews/one"]?(.success(item("m1")))
        XCTAssertEqual(shown, ["m2"])
    }

    func testPendingCheckOnlyOnTestDeviceEveryTwoMinutes() {
        var now = 1
        var gets: [String] = []
        var test = false
        let previews = IamPreviews(show: { _ in }, isForeground: { true }, clock: { now },
                                   get: { path, done in gets.append(path); done(.success(.object(["previews": .array([])]))) },
                                   subscriptionId: { "sid" }, isTestDevice: { test })
        previews.checkPending()
        XCTAssertTrue(gets.isEmpty)
        test = true
        previews.checkPending()
        previews.checkPending()
        XCTAssertEqual(gets, ["subscriptions/sid/in-app-messages/previews"])
        now += IamPreviews.pendingCheckIntervalMs
        previews.checkPending()
        XCTAssertEqual(gets.count, 2)
    }
}

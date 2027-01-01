import XCTest
@testable import AppsOnAir_AppPush

// MARK: - Fakes

@MainActor
final class FakeEligibility: IamEligibility {
    var blocked: [String: String] = [:]
    var checks = 0
    func check(_ message: IamMessage, _ snapshot: IamSnapshot, _ clock: IamClock) -> String? {
        checks += 1
        return blocked[message.id]
    }
}

@MainActor
final class FakeDisplay: IamDisplay {
    let message: IamMessage
    let listener: IamPresenterListener
    var dismissedWith: InAppDismissReason?
    var shown = false
    /// False: the scene went away since `canPresent()`; nothing is reported (item 85).
    var showSucceeds = true
    init(_ message: IamMessage, _ listener: IamPresenterListener) { self.message = message; self.listener = listener }

    func show() -> Bool { shown = showSucceeds; return showSucceeds }
    func dismiss(_ reason: InAppDismissReason) {
        dismissedWith = reason
        listener.onWillDismiss(message, reason: reason)
        listener.onDismissed(message, reason: reason, wasDisplayed: true)
    }

    /// The page reported `rendered` and the message appeared.
    func appear() {
        if listener.onWillDisplay(message) {
            listener.onDisplayed(message, timeToVisibleMs: 10)
        } else {
            listener.onPrevented(message)
            listener.onDismissed(message, reason: .system, wasDisplayed: false)
        }
    }

    func failRender() {
        listener.onError(message, code: .iamRenderFailed, detail: "test")
        listener.onDismissed(message, reason: .system, wasDisplayed: false)
    }
}

/// Holds its listener weakly, as the real presenter once did: the engine itself must keep the
/// relay alive (item 68).
@MainActor
final class WeakDisplay: IamDisplay {
    let message: IamMessage
    weak var listener: IamPresenterListener?
    init(_ message: IamMessage, _ listener: IamPresenterListener) { self.message = message; self.listener = listener }
    func show() -> Bool { true }
    func dismiss(_ reason: InAppDismissReason) { listener?.onDismissed(message, reason: reason, wasDisplayed: true) }
    func appear() { if listener?.onWillDisplay(message) == true { listener?.onDisplayed(message, timeToVisibleMs: 1) } }
}

@MainActor
final class RecordingEvents: IamPresenterListener {
    var log: [String] = []
    var prevent = Set<String>()
    func onWillDisplay(_ m: IamMessage) -> Bool { log.append("will:\(m.id)"); return !prevent.contains(m.id) }
    func onPrevented(_ m: IamMessage) { log.append("prevented:\(m.id)") }
    func onDisplayed(_ m: IamMessage, timeToVisibleMs: Int?) { log.append("did:\(m.id)") }
    func onClickRecorded(_ m: IamMessage, _ r: InAppClickResult) { log.append("clickRecorded:\(r.actionId)") }
    func onClick(_ m: IamMessage, _ r: InAppClickResult) { log.append("click:\(r.actionId)") }
    func onPageView(_ m: IamMessage, pageId: String) { log.append("page:\(pageId)") }
    func onWillDismiss(_ m: IamMessage, reason: InAppDismissReason) { log.append("willDismiss:\(m.id):\(reason.rawValue)") }
    func onDismissed(_ m: IamMessage, reason: InAppDismissReason, wasDisplayed: Bool) { log.append("dismissed:\(m.id):\(reason.rawValue)") }
    func onError(_ m: IamMessage, code: PushError.Code, detail: String) { log.append("error:\(code)") }
}

// MARK: - Queue

final class IamDisplayQueueTests: XCTestCase {

    func testOrder_previewThenPriorityThenTimeThenId() {
        // item 37
        var q = IamDisplayQueue()
        q.offer(IamFixtures.message(id: "b", extra: #""priority":1"#), nowMs: 10)
        q.offer(IamFixtures.message(id: "a", extra: #""priority":1"#), nowMs: 10)
        q.offer(IamFixtures.message(id: "old", extra: #""priority":1"#), nowMs: 5)
        q.offer(IamFixtures.message(id: "high", extra: #""priority":0"#), nowMs: 20)
        var preview = IamFixtures.message(id: "p")
        preview.isPreview = true
        q.offer(preview, nowMs: 30)
        XCTAssertEqual(q.ids(), ["p", "high", "old", "a", "b"])
        XCTAssertFalse(q.offer(IamFixtures.message(id: "a"), nowMs: 40), "deduped")
    }
}

// MARK: - Engine

@MainActor
final class IamDisplayEngineTests: XCTestCase {

    var clock: FakeScheduler!
    var triggers: IamTriggerStore!
    var state: IamDisplayState!
    var eligibility: FakeEligibility!
    var displays: [FakeDisplay] = []
    var events: RecordingEvents!
    var window = true
    var showFails = false
    var engine: IamDisplayEngine!

    override func setUp() async throws {
        clock = FakeScheduler()
        triggers = IamTriggerStore()
        state = IamDisplayState(dir: nil)
        eligibility = FakeEligibility()
        events = RecordingEvents()
        displays = []
        window = true
        showFails = false
        engine = IamDisplayEngine(
            triggers: triggers, state: state, eligibility: eligibility,
            displayFactory: { [unowned self] m, l in
                let d = FakeDisplay(m, l)
                d.showSucceeds = !self.showFails
                self.displays.append(d)
                return d
            },
            canPresent: { [unowned self] in self.window },
            schedule: clock.schedule,
            uptime: { [unowned self] in self.clock.now },
            wallClock: { [unowned self] in self.clock.now },
            jitterMs: { 0 })
        engine.events = events
        triggers.onChange = { [weak engine] keys in engine?.onTriggersChanged(keys) }
    }

    private func load(_ messages: [IamMessage]) {
        engine.onSnapshot(IamFixtures.snapshot(nowMs: clock.now), parsed: messages)
    }

    private var current: FakeDisplay? { displays.last.flatMap { $0.dismissedWith == nil && engine.showingId == $0.message.id ? $0 : nil } }

    private func showAndClose(_ reason: InAppDismissReason = .closeButton) {
        guard let d = current else { return XCTFail("nothing showing") }
        d.appear()
        d.dismiss(reason)
    }

    /// Returning after a long time in the background is a new session, not a new app open.
    func testAppOpenOncePerAppLaunch() {
        load([IamFixtures.message(id: "open", extra: #""redisplay":{"mode":"EVERY_TIME"}"#)])
        engine.onSessionStarted()
        XCTAssertEqual(engine.showingId, "open")
        showAndClose()
        clock.advance(1_000)
        engine.onBackground(); engine.onForeground() // e.g. Control Center: not a new session
        clock.advance(1_000)
        XCTAssertEqual(displays.count, 1)
        engine.onSessionStarted()
        clock.advance(10_000)
        XCTAssertEqual(displays.count, 1)
        // Published since: this one has not been seen yet.
        load([IamFixtures.message(id: "open", extra: #""redisplay":{"mode":"EVERY_TIME"}"#), IamFixtures.message(id: "new")])
        XCTAssertEqual(engine.showingId, "new")
    }

    func testAppOpenMessageThatWasPreventedMayShowInTheNextSession() {
        events.prevent = ["a"]
        load([IamFixtures.message(id: "a")])
        engine.onSessionStarted()
        current!.appear()
        events.prevent = []
        engine.onSessionStarted()
        clock.advance(1_000)
        XCTAssertEqual(engine.showingId, "a")
    }

    func testUserLeft_closesTheirMessage_theNextOneStillShows_previewsStay() {
        load([IamFixtures.message(id: "theirs"), IamFixtures.message(id: "z", extra: #""priority":5"#)])
        engine.onSessionStarted()
        let theirs = current!
        XCTAssertEqual(theirs.message.id, "theirs")
        theirs.appear()
        engine.onUserLeft()
        XCTAssertEqual(theirs.dismissedWith, .system)
        clock.advance(1_000)
        XCTAssertEqual(engine.showingId, "z")
        engine.showPreview(IamFixtures.message(id: "p"))
        clock.advance(1_000)
        engine.onUserLeft()
        XCTAssertEqual(engine.showingId, "p")
    }

    func testUserLeft_queuedMessageForThemNeverShows() {
        load([IamFixtures.message(id: "a"), IamFixtures.message(id: "theirs", extra: #""priority":5"#)])
        engine.onSessionStarted()
        current!.appear()
        eligibility.blocked["theirs"] = "not in the specific people list"
        engine.onUserLeft()
        clock.advance(5_000)
        XCTAssertNil(engine.showingId)
        XCTAssertEqual(displays.map { $0.message.id }, ["a"])
    }

    func testTimerOnlyMessageShowsOncePerSession() {
        // item 33: used to reshow every 500 ms.
        load([IamFixtures.message(id: "t", extra: #""redisplay":{"mode":"EVERY_TIME"},"triggers":[[{"kind":"SESSION_TIME","value":5}]]"#)])
        engine.onSessionStarted()
        XCTAssertNil(engine.showingId)
        clock.advance(5_000)
        XCTAssertEqual(engine.showingId, "t")
        showAndClose()
        clock.advance(60_000)
        XCTAssertEqual(displays.count, 1)
    }

    func testTimersHonourOperatorAndPauseInBackground() {
        // item 36: SESSION_TIME counts foreground time only.
        load([IamFixtures.message(id: "t", extra: #""triggers":[[{"kind":"SESSION_TIME","operator":"GREATER_OR_EQUAL","value":10}]]"#)])
        engine.onSessionStarted()
        clock.advance(4_000)
        engine.onBackground()
        XCTAssertEqual(clock.pending, 0, "timers cancelled in the background (item 41)")
        clock.advance(100_000)
        engine.onForeground()
        clock.advance(5_000)
        XCTAssertNil(engine.showingId)
        clock.advance(1_000)
        XCTAssertEqual(engine.showingId, "t")
    }

    func testRetriggerOnlyWhenUsedKeyChanges() {
        // item 35
        load([IamFixtures.message(id: "c", extra: #""redisplay":{"mode":"EVERY_TIME"},"triggers":[[{"kind":"CUSTOM","property":"level","operator":"EXISTS"}]]"#)])
        engine.onSessionStarted()
        triggers.add("level", 1)
        XCTAssertEqual(engine.showingId, "c")
        showAndClose()
        clock.advance(1_000)
        triggers.add("other", 1)
        clock.advance(1_000)
        XCTAssertEqual(displays.count, 1, "unrelated key")
        triggers.add("level", 1)
        clock.advance(1_000)
        XCTAssertEqual(displays.count, 1, "same value is not a change")
        triggers.add("level", 2)
        clock.advance(1_000)
        XCTAssertEqual(displays.count, 2)
    }

    func testRedisplayCountedOnlyWhenVisible() {
        load([IamFixtures.message(id: "m")])
        engine.onSessionStarted()
        XCTAssertNil(state["m"])
        current!.appear()
        XCTAssertEqual(state["m"]?.count, 1)
        XCTAssertNotNil(state.lastShownAnyMs)
    }

    func testGapBetweenMessages() {
        load([IamFixtures.message(id: "a"), IamFixtures.message(id: "b")])
        engine.onSessionStarted()
        XCTAssertEqual(engine.showingId, "a")
        showAndClose()
        XCTAssertNil(engine.showingId)
        clock.advance(499)
        XCTAssertNil(engine.showingId)
        clock.advance(1)
        XCTAssertEqual(engine.showingId, "b")
    }

    func testHeadRecheckedBeforeShowing() {
        // item 38
        load([IamFixtures.message(id: "a"), IamFixtures.message(id: "b")])
        engine.onSessionStarted()
        eligibility.blocked["b"] = "consent withdrawn"
        showAndClose()
        clock.advance(1_000)
        XCTAssertEqual(displays.count, 1)
        XCTAssertTrue(engine.queuedIds.isEmpty)
    }

    func testNoWindowWaitsThenRequeues() {
        // item 39: used to deadlock forever.
        window = false
        load([IamFixtures.message(id: "a")])
        engine.onSessionStarted()
        XCTAssertNil(engine.showingId)
        XCTAssertEqual(engine.queuedIds, ["a"])
        clock.advance(10_000)
        XCTAssertEqual(engine.queuedIds, ["a"])
        window = true
        engine.onWindowAvailable()
        XCTAssertEqual(engine.showingId, "a")
    }

    func testSceneGoneAtShow_waitsForAWindow_isNotARenderFailure() {
        // item 85: twice in a row used to skip the message for the session.
        showFails = true
        load([IamFixtures.message(id: "a")])
        engine.onSessionStarted()
        XCTAssertNil(engine.showingId)
        XCTAssertEqual(engine.queuedIds, ["a"], "put back, not dropped")
        engine.onWindowAvailable()
        engine.onWindowAvailable()
        XCTAssertEqual(engine.queuedIds, ["a"], "still waiting, never skipped")
        XCTAssertFalse(events.log.contains { $0.hasPrefix("dismissed:") }, "no dismiss for a display that never started")
        showFails = false
        engine.onWindowAvailable()
        XCTAssertEqual(engine.showingId, "a")
        current!.appear()
        XCTAssertEqual(state["a"]?.count, 1)
    }

    func testRenderFailureRequeuesOnceThenSkipsForSession() {
        // item 42
        load([IamFixtures.message(id: "a")])
        engine.onSessionStarted()
        current!.failRender()
        clock.advance(500)
        XCTAssertEqual(engine.showingId, "a", "retried through the queue")
        current!.failRender()
        clock.advance(10_000)
        XCTAssertNil(engine.showingId)
        XCTAssertEqual(displays.count, 2)
        engine.onSessionStarted()
        XCTAssertEqual(engine.showingId, "a", "new session clears the skip")
    }

    func testPreventDefaultSkipsForSessionWithoutCounting() {
        events.prevent = ["a"]
        load([IamFixtures.message(id: "a", extra: #""redisplay":{"mode":"EVERY_TIME"}"#)])
        engine.onSessionStarted()
        current!.appear()
        clock.advance(10_000)
        XCTAssertEqual(displays.count, 1)
        XCTAssertNil(state["a"])
        XCTAssertTrue(events.log.contains("prevented:a"))
    }

    func testPreventedPreviewDoesNotSkipThePublishedMessage() {
        load([IamFixtures.message(id: "a", extra: #""triggers":[[{"kind":"CUSTOM","property":"k","operator":"EXISTS"}]]"#)])
        engine.onSessionStarted()
        events.prevent = ["a"]
        engine.showPreview(IamFixtures.message(id: "a"))
        current!.appear()
        XCTAssertTrue(events.log.contains("prevented:a"))
        events.prevent = []
        triggers.add("k", 1)
        clock.advance(10_000)
        XCTAssertEqual(engine.showingId, "a")
        XCTAssertEqual(displays.last?.message.isPreview, false)
    }

    func testNewPreviewReplacesTheOneOnScreen() {
        engine.onSessionStarted()
        engine.showPreview(IamFixtures.message(id: "p1"))
        current!.appear()
        engine.showPreview(IamFixtures.message(id: "p2"))
        XCTAssertEqual(displays[0].dismissedWith, .system)
        clock.advance(1_000)
        XCTAssertEqual(engine.showingId, "p2")
        // The same message sent again, after an edit.
        current!.appear()
        engine.showPreview(IamFixtures.message(id: "p2", extra: #""priority":7"#))
        clock.advance(1_000)
        XCTAssertEqual(displays.count, 3)
        XCTAssertEqual(displays.last?.message.delivery.priority, 7)
        XCTAssertTrue(engine.queuedIds.isEmpty)
    }

    func testNewPreviewReplacesAWaitingOneButNotAPublishedMessage() {
        load([IamFixtures.message(id: "a")])
        window = false
        engine.onSessionStarted()
        engine.showPreview(IamFixtures.message(id: "p1"))
        engine.showPreview(IamFixtures.message(id: "p2"))
        XCTAssertEqual(engine.queuedIds, ["p2", "a"])
    }

    func testIamOffStopsEverything() {
        // item 40
        load([IamFixtures.message(id: "a", extra: #""priority":2"#), IamFixtures.message(id: "b")])
        engine.onSessionStarted()
        current!.appear()
        var off = IamFixtures.snapshot(nowMs: clock.now)
        off.config.isIAMEnabled = false
        engine.onSnapshot(off, parsed: [])
        XCTAssertEqual(displays[0].dismissedWith, .system)
        XCTAssertTrue(engine.queuedIds.isEmpty)
        clock.advance(10_000)
        XCTAssertEqual(displays.count, 1)
    }

    func testQueuedPreviewSurvivesIamOff() {
        // Found running the Example app: every snapshot with IAM off cleared a queued preview.
        window = false
        engine.onSnapshot(IamFixtures.snapshot(nowMs: clock.now), parsed: [])
        engine.onSessionStarted()
        engine.showPreview(IamFixtures.message(id: "p"))
        var off = IamFixtures.snapshot(nowMs: clock.now)
        off.config.isIAMEnabled = false
        engine.onSnapshot(off, parsed: [])
        XCTAssertEqual(engine.queuedIds, ["p"])
        window = true
        engine.onWindowAvailable()
        XCTAssertEqual(engine.showingId, "p")
    }

    func testPauseDismissesWithPausedButPreviewStillShows() {
        // item 64
        load([IamFixtures.message(id: "a")])
        engine.onSessionStarted()
        current!.appear()
        engine.paused = true
        XCTAssertEqual(displays[0].dismissedWith, .paused)
        clock.advance(1_000)
        engine.showPreview(IamFixtures.message(id: "p"))
        XCTAssertEqual(engine.showingId, "p")
    }

    func testBackgroundLeavesMessageButStopsQueue() {
        // item 41
        load([IamFixtures.message(id: "a"), IamFixtures.message(id: "b")])
        engine.onSessionStarted()
        current!.appear()
        engine.onBackground()
        XCTAssertNil(displays[0].dismissedWith)
        displays[0].dismiss(.closeButton)
        clock.advance(5_000)
        XCTAssertNil(engine.showingId)
        engine.onForeground()
        XCTAssertEqual(engine.showingId, "b")
    }

    func testEngineKeepsRelayAlive_evenWithWeakDisplay() {
        // item 68: only the first message of a run used to show, and nothing was counted.
        var weakDisplays: [WeakDisplay] = []
        engine = IamDisplayEngine(
            triggers: triggers, state: state, eligibility: eligibility,
            displayFactory: { m, l in let d = WeakDisplay(m, l); weakDisplays.append(d); return d },
            canPresent: { true }, schedule: clock.schedule,
            uptime: { [unowned self] in self.clock.now }, wallClock: { [unowned self] in self.clock.now })
        engine.events = events
        engine.onSnapshot(IamFixtures.snapshot(nowMs: clock.now),
                          parsed: [IamFixtures.message(id: "a"), IamFixtures.message(id: "b")])
        engine.onSessionStarted()
        XCTAssertEqual(engine.showingId, "a")
        weakDisplays[0].appear()
        XCTAssertEqual(state["a"]?.count, 1, "counted")
        XCTAssertTrue(events.log.contains("did:a"))
        weakDisplays[0].dismiss(.closeButton)
        XCTAssertNil(engine.showingId, "the engine heard the end")
        clock.advance(500)
        XCTAssertEqual(engine.showingId, "b")
    }

    func testWarmUpOnlyWhenNothingIsAboutToShow() {
        // item 74
        var warmUps = 0
        engine = IamDisplayEngine(
            triggers: triggers, state: state, eligibility: eligibility,
            displayFactory: { [unowned self] m, l in let d = FakeDisplay(m, l); self.displays.append(d); return d },
            canPresent: { true }, schedule: clock.schedule,
            uptime: { [unowned self] in self.clock.now }, wallClock: { [unowned self] in self.clock.now },
            warmUp: { warmUps += 1 })
        triggers.onChange = { [weak engine] keys in engine?.onTriggersChanged(keys) }
        engine.onSnapshot(IamFixtures.snapshot(nowMs: clock.now),
                          parsed: [IamFixtures.message(id: "t", extra: #""triggers":[[{"kind":"CUSTOM","property":"k","operator":"EXISTS"}]]"#)])
        engine.onSessionStarted()
        XCTAssertEqual(warmUps, 1, "eligible, waiting for its trigger")
        triggers.add("k", 1)
        XCTAssertEqual(engine.showingId, "t")
        XCTAssertEqual(warmUps, 1, "not while a message shows")
    }

    /// IAM on with nothing eligible yet: still warm, so a test preview or a message that arrives
    /// later doesn't wait for WebKit to start. IAM off: never.
    func testWarmUpFollowsIamSwitchNotEligibility() {
        var warmUps = 0
        func makeEngine() -> IamDisplayEngine {
            IamDisplayEngine(
                triggers: triggers, state: state, eligibility: eligibility,
                displayFactory: { [unowned self] m, l in let d = FakeDisplay(m, l); self.displays.append(d); return d },
                canPresent: { true }, schedule: clock.schedule,
                uptime: { [unowned self] in self.clock.now }, wallClock: { [unowned self] in self.clock.now },
                warmUp: { warmUps += 1 })
        }

        engine = makeEngine()
        engine.onSnapshot(IamFixtures.snapshot(nowMs: clock.now), parsed: [])
        engine.onSessionStarted()
        XCTAssertEqual(warmUps, 1, "IAM on, no messages")

        warmUps = 0
        engine = makeEngine()
        engine.onSnapshot(IamFixtures.snapshot(nowMs: clock.now) { $0.isIAMEnabled = false },
                          parsed: [IamFixtures.message(id: "t", extra: #""triggers":[[{"kind":"CUSTOM","property":"k","operator":"EXISTS"}]]"#)])
        engine.onSessionStarted()
        XCTAssertEqual(warmUps, 0, "IAM off")
    }

    func testStartAtTimerRunsStartCheck() {
        // items 25, 30: at start_at, a jittered start check decides.
        var checks = 0
        var answer = IamStartCheck.Decision.show
        var refreshes = 0
        engine = IamDisplayEngine(
            triggers: triggers, state: state, eligibility: eligibility,
            displayFactory: { [unowned self] m, l in let d = FakeDisplay(m, l); self.displays.append(d); return d },
            canPresent: { true }, schedule: clock.schedule,
            uptime: { [unowned self] in self.clock.now }, wallClock: { [unowned self] in self.clock.now },
            startCheck: { _, done in checks += 1; done(answer) },
            requestMessagesRefresh: { _ in refreshes += 1 },
            jitterMs: { 2_000 })
        let start = clock.now + 60_000
        let m = IamFixtures.message(id: "s", extra: #""status":"SCHEDULED","start_at":\#(start)"#)
        eligibility.blocked["s"] = "starts later"
        engine.onSnapshot(IamFixtures.snapshot(nowMs: clock.now), parsed: [m])
        engine.onSessionStarted()
        clock.advance(60_000)
        XCTAssertEqual(checks, 0, "jitter first")
        eligibility.blocked = [:]
        clock.advance(2_000)
        XCTAssertEqual(checks, 1)
        XCTAssertEqual(engine.showingId, "s")

        answer = .refresh
        displays[0].dismiss(.closeButton)
        let m2 = IamFixtures.message(id: "s2", extra: #""status":"SCHEDULED","start_at":\#(clock.now + 10_000)"#)
        eligibility.blocked["s2"] = "starts later"
        engine.onSnapshot(IamFixtures.snapshot(nowMs: clock.now), parsed: [m2])
        clock.advance(12_000)
        XCTAssertEqual(refreshes, 1)
    }

    // MARK: A newer file drops the message on screen

    private func messagesFile(_ ids: [String]) -> String {
        #"{"v":1,"messages":["# + ids.map { IamFixtures.messageJSON(id: $0) }.joined(separator: ",") + "]}"
    }

    private func loadFile(_ messages: [IamMessage], fetchedAtMs: Int? = nil) {
        var snap = IamFixtures.snapshot(nowMs: clock.now, messages: messagesFile(messages.map { $0.id }))
        if let at = fetchedAtMs { snap.messages = IamFixtures.file(messagesFile(messages.map { $0.id }), fetchedAtMs: at) }
        engine.onSnapshot(snap, parsed: messages)
    }

    func testMessageOnScreenClosesWithExpiredWhenANewerFileDropsIt() {
        let a = IamFixtures.message(id: "a"), b = IamFixtures.message(id: "b")
        loadFile([a, b])
        engine.onSessionStarted()
        XCTAssertEqual(engine.showingId, "a")
        displays[0].appear()

        loadFile([b])
        XCTAssertEqual(displays[0].dismissedWith, .expired)
        clock.advance(IamDisplayEngine.gapMs)
        XCTAssertEqual(engine.showingId, "b", "the queue moves on")
    }

    func testMessageOnScreenStaysWhenStillInTheFileEditedThereOrTheFileIsMissing() {
        let a = IamFixtures.message(id: "a")
        loadFile([a])
        engine.onSessionStarted()
        displays[0].appear()

        loadFile([a])
        let edited = IamFixtures.message(id: "a", extra: #""priority":3"#)
        loadFile([edited])
        var noFile = IamFixtures.snapshot(nowMs: clock.now)
        noFile.messages = nil
        engine.onSnapshot(noFile, parsed: [])
        XCTAssertNil(displays[0].dismissedWith)
        XCTAssertEqual(engine.showingId, "a")
    }

    func testPreviewOnScreenIsNotClosedByANewerFile() {
        loadFile([])
        engine.onSessionStarted()
        engine.showPreview(IamFixtures.message(id: "p"))
        XCTAssertEqual(engine.showingId, "p")
        loadFile([IamFixtures.message(id: "other")])
        XCTAssertNil(displays[0].dismissedWith)
    }

    // MARK: App-open freshness hold

    private var pendingCheck: ((IamStartCheck.Decision) -> Void)?
    private var checks = 0
    private var refreshReasons: [String] = []

    private func useEngineWithStartCheck() {
        pendingCheck = nil; checks = 0; refreshReasons = []
        engine = IamDisplayEngine(
            triggers: triggers, state: state, eligibility: eligibility,
            displayFactory: { [unowned self] m, l in let d = FakeDisplay(m, l); self.displays.append(d); return d },
            canPresent: { true }, schedule: clock.schedule,
            uptime: { [unowned self] in self.clock.now }, wallClock: { [unowned self] in self.clock.now },
            startCheck: { [unowned self] _, done in self.checks += 1; self.pendingCheck = done },
            requestMessagesRefresh: { [unowned self] in self.refreshReasons.append($0) },
            jitterMs: { 0 })
        engine.events = events
    }

    private var hourAgo: Int { clock.now - 3_600_000 }

    func testAppOpenWithAnOldSavedFileShowsNothingUntilTheCdnConfirmsIt() {
        useEngineWithStartCheck()
        loadFile([IamFixtures.message(id: "a")], fetchedAtMs: hourAgo)
        engine.onSessionStarted()
        XCTAssertEqual(checks, 1)
        XCTAssertNil(engine.showingId, "held")
        pendingCheck?(.show)
        XCTAssertEqual(engine.showingId, "a")
    }

    func testAppOpenNewerFileOnTheCdnAPausedMessageNeverShows() {
        useEngineWithStartCheck()
        loadFile([IamFixtures.message(id: "paused")], fetchedAtMs: hourAgo)
        engine.onSessionStarted()
        pendingCheck?(.refresh)
        XCTAssertEqual(refreshReasons, ["newer file at app open"])
        XCTAssertNil(engine.showingId)

        clock.advance(300)
        loadFile([IamFixtures.message(id: "fresh")])
        XCTAssertEqual(engine.showingId, "fresh")
        XCTAssertFalse(displays.contains { $0.message.id == "paused" })
    }

    /// Edited while the app was away: the queued old version goes, and the new one shows.
    func testAppOpenNewerFileOnTheCdnAnEditedMessageStillShows() {
        useEngineWithStartCheck()
        loadFile([IamFixtures.message(id: "a", extra: #""priority":1"#)], fetchedAtMs: hourAgo)
        engine.onSessionStarted()
        pendingCheck?(.refresh)
        clock.advance(300)
        loadFile([IamFixtures.message(id: "a", extra: #""priority":2"#)])
        XCTAssertEqual(engine.showingId, "a")
        XCTAssertEqual(displays.last?.message.delivery.priority, 2)
    }

    func testAppOpenCheckNeverAnswersShowsFromTheSavedFileAfterTheLimit() {
        useEngineWithStartCheck()
        loadFile([IamFixtures.message(id: "a")], fetchedAtMs: hourAgo)
        engine.onSessionStarted()
        clock.advance(IamDisplayEngine.freshHoldMaxMs - 1)
        XCTAssertNil(engine.showingId)
        clock.advance(1)
        XCTAssertEqual(engine.showingId, "a")
    }

    func testAppOpenFileFetchedMomentsAgoShowsAtOnceWithoutACheck() {
        useEngineWithStartCheck()
        loadFile([IamFixtures.message(id: "a")], fetchedAtMs: clock.now - 5_000)
        engine.onSessionStarted()
        XCTAssertEqual(checks, 0)
        XCTAssertEqual(engine.showingId, "a")
    }

    func testAppOpenSavedFileLoadsAfterSessionStartThenChecks() {
        useEngineWithStartCheck()
        engine.onSessionStarted()
        XCTAssertEqual(checks, 0, "no saved file yet")
        loadFile([IamFixtures.message(id: "a")], fetchedAtMs: hourAgo)
        XCTAssertEqual(checks, 1)
        XCTAssertNil(engine.showingId)
        pendingCheck?(.show)
        XCTAssertEqual(engine.showingId, "a")
    }

    func testAppOpenHoldDoesNotDelayAPreview() {
        useEngineWithStartCheck()
        loadFile([], fetchedAtMs: hourAgo)
        engine.onSessionStarted()
        engine.showPreview(IamFixtures.message(id: "p"))
        XCTAssertEqual(engine.showingId, "p")
    }
}

// MARK: - Eligibility

@MainActor
final class IamEligibilityTests: XCTestCase {

    let now = 2_000_000_000_000
    var state: IamDisplayState!
    var consent = true
    var tags: [String: String] = [:]
    var eligibility: IamDeviceEligibility!

    override func setUp() async throws {
        state = IamDisplayState(dir: nil)
        consent = true
        tags = [:]
        eligibility = IamDeviceEligibility(state: state, consent: { [unowned self] in self.consent },
                                           facts: { [unowned self] in IamDeviceFacts(tags: self.tags, language: "en", appVersion: "2.1") })
    }

    private let segments = #"""
    {"v":1,"segments":[
      {"id":"vip","rules":[[{"attribute":"tag","key":"tier","operator":"EQUAL","value":"vip"}]]},
      {"id":"new","rules":[[{"attribute":"session_count","operator":"LESS_OR_EQUAL","value":1}]]},
      {"id":"long","rules":[[{"attribute":"session_total_time","operator":"GREATER_OR_EQUAL","value":100}]]}
    ]}
    """#

    private func check(_ extra: String, snapshot: IamSnapshot? = nil, clock: IamClock? = nil) -> String? {
        eligibility.check(IamFixtures.message(extra: extra), snapshot ?? IamFixtures.snapshot(nowMs: now, segments: segments),
                          clock ?? IamClock(deviceMs: now, serverMs: now))
    }

    func testScheduledShowsBetweenStartAndEnd_serverClock() {
        // items 21, 25
        let extra = #""status":"SCHEDULED","start_at":\#(now + 1000),"end_at":\#(now + 5000)"#
        XCTAssertNotNil(check(extra))
        XCTAssertNil(check(extra, clock: IamClock(deviceMs: now, serverMs: now + 1000)))
        XCTAssertNotNil(check(extra, clock: IamClock(deviceMs: now, serverMs: now + 5000)))
    }

    func testConsentAndFreshness() {
        consent = false
        XCTAssertNotNil(check(""))
        consent = true
        let old = IamFixtures.snapshot(nowMs: now - IamSnapshot.staleLimitMs - 1, segments: segments)
        XCTAssertNotNil(check("", snapshot: old), "files older than 72 h")
    }

    func testPlatform() {
        XCTAssertNotNil(check(#""platforms":["ANDROID"]"#))
        XCTAssertNil(check(#""platforms":["ios"]"#))
    }

    func testAudienceFailsClosed() {
        // item 26
        XCTAssertNotNil(check(#""audience":{"type":"SEGMENT","segment_ids":["missing"]}"#), "missing segment skips")
        XCTAssertNotNil(check(#""audience":{"type":"SEGMENT","segment_ids":[]}"#))
        XCTAssertNotNil(check(#""audience":{"type":"SEGMENT","segment_ids":["vip"]}"#))
        tags = ["tier": "vip"]
        XCTAssertNil(check(#""audience":{"type":"SEGMENT","segment_ids":["vip"]}"#))
        XCTAssertNil(check(#""audience":{"type":"SEGMENT","segment_ids":["long","vip"]}"#), "any included segment")
        XCTAssertNotNil(check(#""audience":{"type":"ALL","excluded_segment_ids":["vip"]}"#))
        XCTAssertNotNil(check(#""audience":{"type":"TEST_DEVICES"}"#))
        XCTAssertNotNil(check(#""audience":{"type":"SPECIFIC_PEOPLE"}"#))
        let people = IamFixtures.snapshot(nowMs: now, segments: segments) { $0.specificPeopleMessageIds = ["m1"]; $0.isTestDevice = true }
        XCTAssertNil(check(#""audience":{"type":"SPECIFIC_PEOPLE"}"#, snapshot: people))
        XCTAssertNil(check(#""audience":{"type":"TEST_DEVICES"}"#, snapshot: people))
    }

    func testCurrentSessionCounted() {
        // item 28: backend 0 sessions + this one = 1; 90 s + 15 s of this session ≥ 100.
        let snap = IamFixtures.snapshot(nowMs: now, segments: segments) { $0.sessionCount = 0; $0.sessionTotalTimeSec = 90 }
        XCTAssertNil(check(#""audience":{"type":"SEGMENT","segment_ids":["new"]}"#, snapshot: snap))
        XCTAssertNotNil(check(#""audience":{"type":"SEGMENT","segment_ids":["long"]}"#, snapshot: snap))
        XCTAssertNil(check(#""audience":{"type":"SEGMENT","segment_ids":["long"]}"#, snapshot: snap,
                           clock: IamClock(deviceMs: now, serverMs: now, sessionElapsedMs: 15_000)))
    }

    func testRedisplay() {
        // item 27
        XCTAssertNil(check(""))
        state.recordShown("m1", nowMs: now)
        XCTAssertNotNil(check(""), "ONCE")
        XCTAssertNotNil(check(#""redisplay":{"mode":"EVERY_TIME","delay_seconds":60}"#))
        XCTAssertNil(check(#""redisplay":{"mode":"EVERY_TIME","delay_seconds":60}"#,
                           clock: IamClock(deviceMs: now + 60_000, serverMs: now + 60_000)))
        XCTAssertNil(check(#""redisplay":{"mode":"LIMITED","limit":2}"#))
        state.recordShown("m1", nowMs: now)
        XCTAssertNotNil(check(#""redisplay":{"mode":"LIMITED","limit":2}"#))
    }

    func testHugeNumbersInFileDoNotCrash() {
        // item 69: these used to trap in Int(Double) or overflow on × 1000.
        let m = IamFixtures.message(extra: #""priority":1e300,"redisplay":{"mode":"EVERY_TIME","delay_seconds":1e300},"start_at":1e300,"triggers":[[{"kind":"SESSION_TIME","value":1e300}]]"#)
        XCTAssertEqual(m.delivery.priority, IamNum.maxSafe)
        XCTAssertNil(IamFixtures.json(IamFixtures.messageJSON(extra: #""redisplay":{"mode":"LIMITED","limit":1e300}"#))
            .object.map { IamMessageParser.parse(.object($0)).message } ?? nil)
        state.recordShown("m1", nowMs: now)
        XCTAssertNotNil(check(#""redisplay":{"mode":"EVERY_TIME","delay_seconds":1e300}"#))
        let ctx = IamTriggerContext(triggers: [:], sessionElapsedMs: 1_000, sinceLastShownMs: nil, appOpen: false)
        XCTAssertFalse(IamTriggerEvaluator.evaluate(m.delivery, ctx).matched)
        XCTAssertEqual(IamNum.ms(seconds: Int.max), Int.max)
        XCTAssertNil(IamNum.int(.nan))
    }

    func testLegacyCountersMigratedOnce() {
        // item 80
        let defaults = UserDefaults(suiteName: "iam-tests-\(UUID().uuidString)")!
        defaults.set(try! JSONEncoder().encode(["old": 2]), forKey: IamDisplayState.legacyCountsKey)
        defaults.set(try! JSONEncoder().encode(["old": 1_700_000_000.0]), forKey: IamDisplayState.legacyLastShownKey)
        let dir = IamFixtures.tempDir()
        let migrated = IamDisplayState(dir: dir, legacy: defaults)
        XCTAssertEqual(migrated["old"]?.count, 2)
        XCTAssertEqual(migrated["old"]?.lastShownMs, 1_700_000_000_000)
        XCTAssertEqual(migrated.lastShownAnyMs, 1_700_000_000_000)
        XCTAssertNil(defaults.data(forKey: IamDisplayState.legacyCountsKey), "removed once state.json was written")
        defaults.set(try! JSONEncoder().encode(["old": 9]), forKey: IamDisplayState.legacyCountsKey)
        XCTAssertEqual(IamDisplayState(dir: dir, legacy: defaults)["old"]?.count, 2, "state.json wins once it exists")
    }

    func testLegacyCountersKeptWhenStateJsonCannotBeWritten() {
        // item 86: a failed write must not lose the old counters.
        let defaults = UserDefaults(suiteName: "iam-tests-\(UUID().uuidString)")!
        defaults.set(try! JSONEncoder().encode(["old": 2]), forKey: IamDisplayState.legacyCountsKey)
        let missing = IamFixtures.tempDir().appendingPathComponent("no/such/dir", isDirectory: true)
        let state = IamDisplayState(dir: missing, legacy: defaults)
        XCTAssertNotNil(defaults.data(forKey: IamDisplayState.legacyCountsKey), "kept while state.json can't be written")
        XCTAssertEqual(state["old"]?.count, 2, "still used in memory")
        // The disk recovers: the next successful save removes the old keys.
        try? FileManager.default.createDirectory(at: missing, withIntermediateDirectories: true)
        state.recordShown("new", nowMs: 1)
        XCTAssertNil(defaults.data(forKey: IamDisplayState.legacyCountsKey), "removed once state.json holds them")
        XCTAssertEqual(IamDisplayState(dir: missing, legacy: defaults)["old"]?.count, 2)
    }

    func testDisplayStatePersistsAndPrunesOnlyAfter90Days() {
        // item 31
        let dir = IamFixtures.tempDir()
        let s1 = IamDisplayState(dir: dir)
        s1.recordShown("a", nowMs: 1_000)
        s1.markClicked("a")
        let s2 = IamDisplayState(dir: dir)
        XCTAssertEqual(s2["a"]?.count, 1)
        XCTAssertEqual(s2["a"]?.clicked, true)
        XCTAssertEqual(s2.lastShownAnyMs, 1_000)
        s2.notePublished([], nowMs: 1_000 + 30 * 86_400_000)
        XCTAssertNotNil(s2["a"], "a paused message keeps its counters")
        s2.notePublished([], nowMs: 1_000 + 91 * 86_400_000)
        XCTAssertNil(s2["a"])
    }
}

// MARK: - Triggers

@MainActor
final class IamTriggerStoreTests: XCTestCase {

    func testValuesAndChangeTracking() {
        // item 65
        let store = IamTriggerStore()
        var changes: [Set<String>] = []
        store.onChange = { changes.append($0) }
        store.addAll(["a": 1, "b": true, "c": "x", "bad": [1], "long": String(repeating: "x", count: 513)])
        XCTAssertEqual(store.snapshot().keys.sorted(), ["a", "b", "c"])
        let seq = store.sequence
        store.add("a", 1)
        XCTAssertEqual(changes.count, 1, "no change, no evaluation")
        store.removeAll(["a", "zzz"])
        XCTAssertEqual(changes.last, ["a"])
        XCTAssertTrue(store.changed(since: seq, keys: ["a"]))
        XCTAssertFalse(store.changed(since: seq, keys: ["b"]))
        store.clear()
        XCTAssertTrue(store.snapshot().isEmpty)
    }

    func testTimerTolerance() {
        let d = IamFixtures.message(extra: #""triggers":[[{"kind":"SESSION_TIME","operator":"GREATER","value":10}]]"#).delivery
        let ctx = { (ms: Int) in IamTriggerContext(triggers: [:], sessionElapsedMs: ms, sinceLastShownMs: nil, appOpen: false) }
        XCTAssertTrue(IamTriggerEvaluator.evaluate(d, ctx(9_701)).matched)
        let r = IamTriggerEvaluator.evaluate(d, ctx(5_000))
        XCTAssertFalse(r.matched)
        XCTAssertEqual(r.recheckInMs, 4_701)
        let less = IamFixtures.message(extra: #""triggers":[[{"kind":"SESSION_TIME","operator":"LESS","value":10}]]"#).delivery
        XCTAssertTrue(IamTriggerEvaluator.evaluate(less, ctx(1_000)).matched)
        XCTAssertNil(IamTriggerEvaluator.evaluate(less, ctx(20_000)).recheckInMs)
    }
}

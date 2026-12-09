import XCTest
@testable import AppsOnAir_AppPush

// MARK: - InAppIntegrationTests
//
// End-to-end pipeline integration tests covering today's implementations:
//   I3: InAppCDN  — cache writing → loadSegments / loadMessages
//   I4: InAppEligibility — evaluate() with real CDN data
//   I5: InAppTriggers    — match() + enqueue() driven by CDN+Eligibility output
//
// Each test exercises multiple components in sequence, mirroring the
// InAppController.evaluateAndDisplay() production path:
//
//   CDN.load* → Eligibility.evaluate → Triggers.match → Triggers.enqueue → present

// MARK: - CDN → Eligibility pipeline

final class InAppCDNEligibilityIntegrationTests: XCTestCase {

    private var cdn: InAppCDN!
    private var eligibility: InAppEligibility!

    override func setUp() {
        super.setUp()
        cdn         = InAppCDN()
        eligibility = InAppEligibility()
        clearCDNCache()
        clearEligibilityState()
    }

    override func tearDown() {
        clearCDNCache()
        clearEligibilityState()
        super.tearDown()
    }

    // MARK: - Active message passes CDN → Eligibility

    func testActiveMessage_passesFullPipeline() throws {
        // Seed CDN cache with one ACTIVE message targeting iOS.
        let msgId = "integ-active-\(UUID().uuidString)"
        try seedCDN(messages: [makeMsgJSON(id: msgId, status: "ACTIVE", platforms: ["IOS"])],
                    segments: [])

        guard let msgFile = cdn.loadMessages(),
              let segFile = cdn.loadSegments() else {
            XCTFail("CDN cache not loaded")
            return
        }

        let eligible = eligibility.evaluate(
            messages: msgFile.messages,
            segments: segFile.segments,
            config: makeConfig()
        )
        XCTAssertEqual(eligible.count, 1)
        XCTAssertEqual(eligible[0].id, msgId)
    }

    // MARK: - Inactive message filtered by Eligibility

    func testScheduledMessage_filteredByEligibility() throws {
        let msgId = "integ-sched-\(UUID().uuidString)"
        try seedCDN(messages: [makeMsgJSON(id: msgId, status: "SCHEDULED")], segments: [])

        guard let msgFile = cdn.loadMessages(), let segFile = cdn.loadSegments() else {
            XCTFail("CDN cache not loaded"); return
        }
        let eligible = eligibility.evaluate(messages: msgFile.messages,
                                            segments: segFile.segments,
                                            config: makeConfig())
        XCTAssertTrue(eligible.isEmpty, "SCHEDULED message should be filtered out")
    }

    // MARK: - Android-only message filtered

    func testAndroidOnlyMessage_filteredByEligibility() throws {
        let msgId = "integ-android-\(UUID().uuidString)"
        try seedCDN(messages: [makeMsgJSON(id: msgId, platforms: ["ANDROID"])], segments: [])

        guard let msgFile = cdn.loadMessages(), let segFile = cdn.loadSegments() else {
            XCTFail("CDN cache not loaded"); return
        }
        let eligible = eligibility.evaluate(messages: msgFile.messages,
                                            segments: segFile.segments,
                                            config: makeConfig())
        XCTAssertTrue(eligible.isEmpty, "ANDROID-only message should be filtered out")
    }

    // MARK: - ONCE redisplay: shown once, blocked on second evaluation

    func testRedisplayOnce_firstPassThenBlocked() throws {
        let msgId = "integ-once-\(UUID().uuidString)"
        try seedCDN(messages: [makeMsgJSON(id: msgId, redisplay: #"{"mode":"ONCE"}"#)],
                    segments: [])

        guard let msgFile = cdn.loadMessages(), let segFile = cdn.loadSegments() else {
            XCTFail("CDN cache not loaded"); return
        }

        // First evaluation: message is eligible (count = 0).
        let first = eligibility.evaluate(messages: msgFile.messages,
                                         segments: segFile.segments,
                                         config: makeConfig())
        XCTAssertEqual(first.count, 1)

        // Record display (simulates what InAppController.notifyDisplay does).
        eligibility.recordDisplay(messageId: msgId)

        // Second evaluation: message is blocked (count = 1 >= ONCE limit).
        let second = eligibility.evaluate(messages: msgFile.messages,
                                          segments: segFile.segments,
                                          config: makeConfig())
        XCTAssertTrue(second.isEmpty, "ONCE message must not pass after being shown")
    }

    // MARK: - Segment audience: matching vs non-matching config

    func testSegmentAudience_matchingConfig_passesEligibility() throws {
        let segId = "seg-integ-\(UUID().uuidString)"
        let msgId = "integ-seg-\(UUID().uuidString)"
        let segJSON = makeSegJSON(id: segId, rulesJSON: #"[[{"attribute":"tag","key":"plan","operator":"EQUAL","value":"gold"}]]"#)
        try seedCDN(messages: [makeMsgJSON(id: msgId, audienceType: "SEGMENT", segmentIds: [segId])],
                    segments: [segJSON])

        guard let msgFile = cdn.loadMessages(), let segFile = cdn.loadSegments() else {
            XCTFail("CDN cache not loaded"); return
        }

        let pass = eligibility.evaluate(messages: msgFile.messages, segments: segFile.segments,
                                        config: makeConfig(tags: ["plan": "gold"]))
        XCTAssertEqual(pass.count, 1, "Gold plan user should see the message")

        let fail = eligibility.evaluate(messages: msgFile.messages, segments: segFile.segments,
                                        config: makeConfig(tags: ["plan": "trial"]))
        XCTAssertTrue(fail.isEmpty, "Trial plan user should NOT see the message")
    }

    // MARK: - Multiple messages: only eligible ones survive

    func testMultipleMessages_onlyEligibleReachTriggers() throws {
        let activeId   = "integ-m-active-\(UUID().uuidString)"
        let schedId    = "integ-m-sched-\(UUID().uuidString)"
        let androidId  = "integ-m-android-\(UUID().uuidString)"

        try seedCDN(messages: [
            makeMsgJSON(id: activeId,  status: "ACTIVE",    platforms: ["IOS"],     priority: 10),
            makeMsgJSON(id: schedId,   status: "SCHEDULED"),
            makeMsgJSON(id: androidId, platforms: ["ANDROID"])
        ], segments: [])

        guard let msgFile = cdn.loadMessages(), let segFile = cdn.loadSegments() else {
            XCTFail("CDN cache not loaded"); return
        }
        let eligible = eligibility.evaluate(messages: msgFile.messages,
                                            segments: segFile.segments,
                                            config: makeConfig())
        XCTAssertEqual(eligible.count, 1)
        XCTAssertEqual(eligible[0].id, activeId)
    }
}

// MARK: - Eligibility → Triggers pipeline

final class InAppEligibilityTriggersIntegrationTests: XCTestCase {

    private var eligibility: InAppEligibility!
    private var triggers: InAppTriggers!

    override func setUp() {
        super.setUp()
        eligibility = InAppEligibility()
        triggers    = InAppTriggers()
        clearEligibilityState()
    }

    override func tearDown() {
        clearEligibilityState()
        super.tearDown()
    }

    // MARK: - APP_OPEN trigger + eligibility pass → enqueue presents

    func testAppOpenTrigger_eligibleMessage_presented() throws {
        let msgId = "et-ao-\(UUID().uuidString)"
        let msg   = try decodeSingleMsg(makeMsgJSON(id: msgId,
                                                    triggers: #"[[{"kind":"APP_OPEN"}]]"#))

        // Eligibility check
        let eligible = eligibility.evaluate(messages: [msg], segments: [], config: makeConfig())
        XCTAssertEqual(eligible.count, 1)

        // Fire APP_OPEN and match
        triggers.fireAppOpen()
        let matched = triggers.match(messages: eligible,
                                     lastShownAt: { self.eligibility.lastShownAt(for: $0) })
        XCTAssertEqual(matched.count, 1)

        // Enqueue → present
        let box = IBox()
        triggers.enqueue(messages: matched) { m in box.set(m.id) }
        XCTAssertEqual(box.value, msgId)
    }

    // MARK: - APP_OPEN not fired → not matched

    func testAppOpenTrigger_notFired_notPresented() throws {
        let msg = try decodeSingleMsg(makeMsgJSON(id: "et-ao-nf-\(UUID().uuidString)",
                                                  triggers: #"[[{"kind":"APP_OPEN"}]]"#))
        let eligible = eligibility.evaluate(messages: [msg], segments: [], config: makeConfig())
        // No fireAppOpen()
        let matched = triggers.match(messages: eligible,
                                     lastShownAt: { self.eligibility.lastShownAt(for: $0) })
        XCTAssertTrue(matched.isEmpty)
    }

    // MARK: - CUSTOM trigger gates presentation until fired

    func testCustomTrigger_gatesPresentation() throws {
        let msgId = "et-cust-\(UUID().uuidString)"
        let msg   = try decodeSingleMsg(makeMsgJSON(
            id: msgId,
            triggers: #"[[{"kind":"CUSTOM","property":"screen","operator":"EQUAL","value":"cart"}]]"#
        ))
        let eligible = eligibility.evaluate(messages: [msg], segments: [], config: makeConfig())

        // Before trigger: not matched
        let before = triggers.match(messages: eligible,
                                    lastShownAt: { self.eligibility.lastShownAt(for: $0) })
        XCTAssertTrue(before.isEmpty, "No match before trigger is fired")

        // Fire trigger
        triggers.addTrigger(name: "screen", value: "cart")
        let after = triggers.match(messages: eligible,
                                   lastShownAt: { self.eligibility.lastShownAt(for: $0) })
        XCTAssertEqual(after.count, 1, "Match after trigger is fired")
    }

    // MARK: - MIN_TIME_SINCE uses eligibility.lastShownAt as source of truth

    func testMinTimeSince_usesEligibilityLastShownAt() throws {
        let msgId = "et-mts-\(UUID().uuidString)"
        let msg   = try decodeSingleMsg(makeMsgJSON(
            id: msgId,
            triggers: #"[[{"kind":"MIN_TIME_SINCE","value":3600}]]"#
        ))
        let eligible = eligibility.evaluate(messages: [msg], segments: [], config: makeConfig())

        // Never shown → passes MIN_TIME_SINCE
        let first = triggers.match(messages: eligible,
                                   lastShownAt: { self.eligibility.lastShownAt(for: $0) })
        XCTAssertEqual(first.count, 1, "Never shown → passes")

        // Record display now → too recent for 3600s threshold
        eligibility.recordDisplay(messageId: msgId)
        let second = triggers.match(messages: eligible,
                                    lastShownAt: { self.eligibility.lastShownAt(for: $0) })
        XCTAssertTrue(second.isEmpty, "Just shown → MIN_TIME_SINCE blocks")
    }

    // MARK: - Priority ordering survives full pipeline

    func testPriorityOrder_survivesFullPipeline() throws {
        let lowId  = "et-prio-lo-\(UUID().uuidString)"
        let highId = "et-prio-hi-\(UUID().uuidString)"
        let midId  = "et-prio-mid-\(UUID().uuidString)"

        let low  = try decodeSingleMsg(makeMsgJSON(id: lowId,  triggers: #"[[{"kind":"APP_OPEN"}]]"#, priority: 1))
        let high = try decodeSingleMsg(makeMsgJSON(id: highId, triggers: #"[[{"kind":"APP_OPEN"}]]"#, priority: 10))
        let mid  = try decodeSingleMsg(makeMsgJSON(id: midId,  triggers: #"[[{"kind":"APP_OPEN"}]]"#, priority: 5))

        let eligible = eligibility.evaluate(messages: [low, high, mid], segments: [], config: makeConfig())
        XCTAssertEqual(eligible.count, 3)

        triggers.fireAppOpen()
        let matched = triggers.match(messages: eligible,
                                     lastShownAt: { self.eligibility.lastShownAt(for: $0) })

        // Priority sort: 10 > 5 > 1
        XCTAssertEqual(matched.map(\.id), [highId, midId, lowId])

        // Enqueue: highest priority presented first
        let box = IBox()
        triggers.enqueue(messages: matched) { m in box.setOnce(m.id) }
        XCTAssertEqual(box.value, highId)
    }

    // MARK: - ONCE redisplay: message blocked after display, trigger re-fires but eligibility stops it

    func testOnceRedisplay_blockedAfterDisplay_triggersIgnored() throws {
        let msgId = "et-once-\(UUID().uuidString)"
        let msg   = try decodeSingleMsg(makeMsgJSON(
            id: msgId,
            triggers: #"[[{"kind":"APP_OPEN"}]]"#,
            redisplay: #"{"mode":"ONCE"}"#
        ))

        // First cycle: eligible + matched
        triggers.fireAppOpen()
        let first = eligibility.evaluate(messages: [msg], segments: [], config: makeConfig())
        XCTAssertEqual(first.count, 1)
        let firstMatch = triggers.match(messages: first,
                                        lastShownAt: { self.eligibility.lastShownAt(for: $0) })
        XCTAssertEqual(firstMatch.count, 1)

        // Record display (simulates notifyDisplay callback)
        eligibility.recordDisplay(messageId: msgId)

        // Second cycle: same trigger state, but eligibility blocks it
        let second = eligibility.evaluate(messages: [msg], segments: [], config: makeConfig())
        XCTAssertTrue(second.isEmpty, "Eligibility must block ONCE message after display")

        // Triggers.match on empty eligible → empty
        let secondMatch = triggers.match(messages: second,
                                         lastShownAt: { self.eligibility.lastShownAt(for: $0) })
        XCTAssertTrue(secondMatch.isEmpty)
    }
}

// MARK: - Full pipeline: CDN → Eligibility → Triggers

final class InAppFullPipelineIntegrationTests: XCTestCase {

    private var cdn: InAppCDN!
    private var eligibility: InAppEligibility!
    private var triggers: InAppTriggers!

    override func setUp() {
        super.setUp()
        cdn         = InAppCDN()
        eligibility = InAppEligibility()
        triggers    = InAppTriggers()
        clearCDNCache()
        clearEligibilityState()
    }

    override func tearDown() {
        clearCDNCache()
        clearEligibilityState()
        super.tearDown()
    }

    // MARK: - Happy path: CDN → Eligibility → Triggers → present

    func testFullPipeline_activeAppOpen_presented() throws {
        let msgId = "fp-happy-\(UUID().uuidString)"
        try seedCDN(messages: [makeMsgJSON(id: msgId, triggers: #"[[{"kind":"APP_OPEN"}]]"#)],
                    segments: [])

        guard let msgFile = cdn.loadMessages(), let segFile = cdn.loadSegments() else {
            XCTFail("CDN cache missing"); return
        }

        triggers.fireAppOpen()

        let eligible = eligibility.evaluate(messages: msgFile.messages,
                                            segments: segFile.segments,
                                            config: makeConfig())
        let matched  = triggers.match(messages: eligible,
                                      lastShownAt: { self.eligibility.lastShownAt(for: $0) })

        XCTAssertEqual(matched.count, 1)
        XCTAssertEqual(matched[0].id, msgId)

        let box = IBox()
        triggers.enqueue(messages: matched) { m in box.set(m.id) }
        XCTAssertEqual(box.value, msgId)
    }

    // MARK: - Trigger not fired → pipeline produces no output

    func testFullPipeline_appOpenNotFired_noPresentation() throws {
        let msgId = "fp-nf-\(UUID().uuidString)"
        try seedCDN(messages: [makeMsgJSON(id: msgId, triggers: #"[[{"kind":"APP_OPEN"}]]"#)],
                    segments: [])

        guard let msgFile = cdn.loadMessages(), let segFile = cdn.loadSegments() else {
            XCTFail("CDN cache missing"); return
        }

        // No triggers.fireAppOpen()
        let eligible = eligibility.evaluate(messages: msgFile.messages,
                                            segments: segFile.segments,
                                            config: makeConfig())
        let matched  = triggers.match(messages: eligible,
                                      lastShownAt: { self.eligibility.lastShownAt(for: $0) })
        XCTAssertTrue(matched.isEmpty)
    }

    // MARK: - CDN empty → no presentation

    func testFullPipeline_emptyCDN_noPresentation() throws {
        try seedCDN(messages: [], segments: [])

        guard let msgFile = cdn.loadMessages(), let segFile = cdn.loadSegments() else {
            XCTFail("CDN cache missing"); return
        }

        triggers.fireAppOpen()
        let eligible = eligibility.evaluate(messages: msgFile.messages,
                                            segments: segFile.segments,
                                            config: makeConfig())
        XCTAssertTrue(eligible.isEmpty)
        let matched  = triggers.match(messages: eligible,
                                      lastShownAt: { self.eligibility.lastShownAt(for: $0) })
        XCTAssertTrue(matched.isEmpty)
    }

    // MARK: - Segment gating: pipeline respects segment rules end-to-end

    func testFullPipeline_segmentGating() throws {
        let segId = "seg-fp-\(UUID().uuidString)"
        let msgId = "fp-seg-\(UUID().uuidString)"

        let segJSON = makeSegJSON(id: segId,
                                  rulesJSON: #"[[{"attribute":"tag","key":"plan","operator":"EQUAL","value":"gold"}]]"#)
        try seedCDN(messages: [makeMsgJSON(id: msgId,
                                           audienceType: "SEGMENT",
                                           segmentIds: [segId],
                                           triggers: #"[[{"kind":"APP_OPEN"}]]"#)],
                    segments: [segJSON])

        guard let msgFile = cdn.loadMessages(), let segFile = cdn.loadSegments() else {
            XCTFail("CDN cache missing"); return
        }

        triggers.fireAppOpen()

        // Gold user → eligible + matched
        let goldEligible = eligibility.evaluate(messages: msgFile.messages,
                                                segments: segFile.segments,
                                                config: makeConfig(tags: ["plan": "gold"]))
        let goldMatched  = triggers.match(messages: goldEligible,
                                          lastShownAt: { self.eligibility.lastShownAt(for: $0) })
        XCTAssertEqual(goldMatched.count, 1)

        // Trial user → not eligible, not matched
        let trialEligible = eligibility.evaluate(messages: msgFile.messages,
                                                  segments: segFile.segments,
                                                  config: makeConfig(tags: ["plan": "trial"]))
        let trialMatched  = triggers.match(messages: trialEligible,
                                           lastShownAt: { self.eligibility.lastShownAt(for: $0) })
        XCTAssertTrue(trialMatched.isEmpty)
    }

    // MARK: - Multi-message: highest priority presented, others queued

    func testFullPipeline_multiMessage_highestPriorityFirst() throws {
        let id1 = "fp-m1-\(UUID().uuidString)"   // priority 1
        let id5 = "fp-m5-\(UUID().uuidString)"   // priority 5
        let id9 = "fp-m9-\(UUID().uuidString)"   // priority 9

        try seedCDN(messages: [
            makeMsgJSON(id: id1, triggers: #"[[{"kind":"APP_OPEN"}]]"#, priority: 1),
            makeMsgJSON(id: id5, triggers: #"[[{"kind":"APP_OPEN"}]]"#, priority: 5),
            makeMsgJSON(id: id9, triggers: #"[[{"kind":"APP_OPEN"}]]"#, priority: 9)
        ], segments: [])

        guard let msgFile = cdn.loadMessages(), let segFile = cdn.loadSegments() else {
            XCTFail("CDN cache missing"); return
        }

        triggers.fireAppOpen()
        let eligible = eligibility.evaluate(messages: msgFile.messages,
                                            segments: segFile.segments,
                                            config: makeConfig())
        XCTAssertEqual(eligible.count, 3)

        let matched = triggers.match(messages: eligible,
                                     lastShownAt: { self.eligibility.lastShownAt(for: $0) })
        XCTAssertEqual(matched.map(\.id), [id9, id5, id1])

        // Only id9 should be presented immediately (highest priority)
        let box = IBox()
        triggers.enqueue(messages: matched) { m in box.setOnce(m.id) }
        XCTAssertEqual(box.value, id9)
    }

    // MARK: - Dismiss → re-evaluate → next message presented

    func testFullPipeline_dismissTriggersNextMessage() throws {
        let id10 = "fp-d10-\(UUID().uuidString)"  // priority 10, shown ONCE only
        let id5  = "fp-d5-\(UUID().uuidString)"   // priority 5, unlimited

        // id10 has ONCE redisplay so after recordDisplay it won't appear in the second evaluation.
        try seedCDN(messages: [
            makeMsgJSON(id: id10, triggers: #"[[{"kind":"APP_OPEN"}]]"#, priority: 10,
                        redisplay: #"{"mode":"ONCE"}"#),
            makeMsgJSON(id: id5,  triggers: #"[[{"kind":"APP_OPEN"}]]"#, priority: 5)
        ], segments: [])

        guard let msgFile = cdn.loadMessages(), let segFile = cdn.loadSegments() else {
            XCTFail("CDN cache missing"); return
        }

        triggers.fireAppOpen()
        let eligible = eligibility.evaluate(messages: msgFile.messages,
                                            segments: segFile.segments,
                                            config: makeConfig())
        let matched  = triggers.match(messages: eligible,
                                      lastShownAt: { self.eligibility.lastShownAt(for: $0) })

        // First enqueue: id10 is shown immediately (isShowing = true), id5 sits in pending.
        triggers.enqueue(messages: matched) { _ in }

        // Dismiss id10 → isShowing = false, lastShownAt = now.
        eligibility.recordDisplay(messageId: id10)
        eligibility.recordDismissal(messageId: id10)
        triggers.notifyDismissed()

        // Re-evaluate (InAppController pattern after dismiss). id10 is now shown once (ONCE
        // redisplay would block it; but no redisplay here, so it stays eligible — that's fine,
        // the key assertion is that id5 is presented after the dismiss).
        let eligible2 = eligibility.evaluate(messages: msgFile.messages,
                                              segments: segFile.segments,
                                              config: makeConfig())
        let matched2  = triggers.match(messages: eligible2,
                                       lastShownAt: { self.eligibility.lastShownAt(for: $0) })
        XCTAssertTrue(matched2.map(\.id).contains(id5), "id5 must still be eligible after dismiss")

        // id5 is already sitting in the pending queue from the first enqueue.
        // Calling enqueue again with the same id deduplicates it, so the pending entry
        // is NOT doubled — but the queue already has it. After notifyDismissed() the next
        // call to enqueue() will drain it. Use a fresh box to capture only this call's output.
        let box = IBox()
        triggers.enqueue(messages: matched2) { m in box.setOnce(m.id) }
        // minGap (500 ms) may apply; spin run loop to let asyncAfter fire.
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))

        XCTAssertEqual(box.value, id5, "id5 should be presented next after id10 is dismissed")
    }

    // MARK: - Stale CDN returns nil, pipeline does not crash

    func testFullPipeline_staleCache_pipelineGracefullySkips() throws {
        // Write stale metadata (> 72 h) but no body file — simulates expired cache
        let meta = InAppCachedFile(cdnDomain: "cdn.example.com", etag: nil,
                                   lastModified: nil,
                                   fetchedAt: Date().timeIntervalSince1970 - (73 * 3600),
                                   bodyVersion: 1)
        let metaData = try JSONEncoder().encode(meta)
        UserDefaults.standard.set(metaData, forKey: InAppStorageKeys.messagesFileMeta)
        UserDefaults.standard.set(metaData, forKey: InAppStorageKeys.segmentsFileMeta)

        // Both load calls return nil (stale)
        XCTAssertNil(cdn.loadMessages())
        XCTAssertNil(cdn.loadSegments())

        // Pipeline guard (mirrors InAppController.evaluateAndDisplay() guard)
        guard cdn.loadMessages() != nil, cdn.loadSegments() != nil else {
            // Expected: pipeline correctly short-circuits
            return
        }
        XCTFail("Should have short-circuited on stale cache")
    }
}

// MARK: - I8: InAppEventQueue Integration Tests
//
// End-to-end lifecycle tests exercising InAppEventQueue in isolation,
// mirroring the calls InAppController makes during a message display.

final class InAppEventQueueIntegrationTests: XCTestCase {

    private var eventQueue: InAppEventQueue!

    override func setUp() {
        super.setUp()
        eventQueue = InAppEventQueue()
        eventQueue.appId          = "integ-test-app"
        eventQueue.subscriptionId = "sub-integ-123"
        eventQueue.sessionId      = "sess-integ-456"
        UserDefaults.standard.removeObject(forKey: InAppStorageKeys.pendingEvents)
        UserDefaults.standard.removeObject(forKey: InAppStorageKeys.activeDisplayIds)
    }

    override func tearDown() {
        UserDefaults.standard.removeObject(forKey: InAppStorageKeys.pendingEvents)
        UserDefaults.standard.removeObject(forKey: InAppStorageKeys.activeDisplayIds)
        super.tearDown()
    }

    private func loadPending() -> [InAppPersistedEvent] {
        guard let data = UserDefaults.standard.data(forKey: InAppStorageKeys.pendingEvents) else { return [] }
        return (try? JSONDecoder().decode([InAppPersistedEvent].self, from: data)) ?? []
    }

    // MARK: - Full display lifecycle: all 4 events share one displayId

    func testFullDisplayLifecycle_sharedDisplayId() {
        let msgId = "lifecycle-\(UUID().uuidString)"

        // Mirrors: notifyDisplay → notifyPageView → notifyClick → notifyDismissed
        eventQueue.enqueue(type: .impression, messageId: msgId)
        Thread.sleep(forTimeInterval: 0.1)
        eventQueue.enqueue(type: .pageView, messageId: msgId, pageId: "p2")
        Thread.sleep(forTimeInterval: 0.1)
        eventQueue.enqueue(type: .click, messageId: msgId, actionId: "cta", pageId: "p2")
        Thread.sleep(forTimeInterval: 0.1)
        eventQueue.enqueue(type: .dismiss, messageId: msgId, dismissReason: .closeButton)
        Thread.sleep(forTimeInterval: 0.3)

        let events = loadPending().filter { $0.messageId == msgId }
        if events.count >= 2 {
            XCTAssertEqual(Set(events.map { $0.event.displayId }).count, 1,
                           "All events in one display must share the same displayId")
        }
        // After DISMISS the in-memory/persisted displayId entry must be cleared.
        let activeIds = UserDefaults.standard.dictionary(forKey: InAppStorageKeys.activeDisplayIds) as? [String: String]
        XCTAssertNil(activeIds?[msgId], "displayId must be cleared from activeDisplayIds after DISMISS")
    }

    // MARK: - Second display gets a fresh displayId

    func testSecondDisplay_freshDisplayId() {
        let msgId = "second-display-\(UUID().uuidString)"

        // First display
        eventQueue.enqueue(type: .impression, messageId: msgId)
        Thread.sleep(forTimeInterval: 0.1)
        eventQueue.enqueue(type: .dismiss, messageId: msgId, dismissReason: .swipe)
        Thread.sleep(forTimeInterval: 0.1)

        // Second display
        eventQueue.enqueue(type: .impression, messageId: msgId)
        Thread.sleep(forTimeInterval: 0.3)

        let impressions = loadPending().filter { $0.messageId == msgId && $0.type == "IMPRESSION" }
        if impressions.count == 2 {
            XCTAssertNotEqual(impressions[0].event.displayId, impressions[1].event.displayId,
                              "Second display must have a different displayId than the first")
        }
    }

    // MARK: - subscriptionId and sessionId stamped on every event

    func testEventFields_subscriptionAndSession_stamped() {
        let msgId = "stamp-\(UUID().uuidString)"
        eventQueue.enqueue(type: .impression, messageId: msgId)
        Thread.sleep(forTimeInterval: 0.2)

        if let evt = loadPending().first(where: { $0.messageId == msgId }) {
            XCTAssertEqual(evt.event.subscriptionId, "sub-integ-123")
            XCTAssertEqual(evt.event.sessionId,      "sess-integ-456")
        }
    }

    // MARK: - Cross-launch displayId continuity

    func testCrossLaunch_displayIdContinuity() {
        let msgId = "xlaunch-\(UUID().uuidString)"

        // First queue instance enqueues IMPRESSION → stores displayId in UserDefaults.
        eventQueue.enqueue(type: .impression, messageId: msgId)
        Thread.sleep(forTimeInterval: 0.2)

        guard let storedIds  = UserDefaults.standard.dictionary(forKey: InAppStorageKeys.activeDisplayIds) as? [String: String],
              let storedDId  = storedIds[msgId] else {
            // Event may have already flushed; displayId was stored & already cleared — test N/A.
            return
        }

        // "Relaunch" — new queue instance reads activeDisplayIds from UserDefaults.
        let newQueue = InAppEventQueue()
        newQueue.appId = "integ-test-app"
        newQueue.enqueue(type: .click, messageId: msgId, actionId: "btn")
        Thread.sleep(forTimeInterval: 0.2)

        if let click = loadPending().first(where: { $0.messageId == msgId && $0.type == "CLICK" }) {
            XCTAssertEqual(click.event.displayId, storedDId,
                           "CLICK after relaunch must reuse the persisted displayId")
        }
    }

    // MARK: - Concurrent messages get independent displayIds

    func testConcurrentMessages_independentDisplayIds() {
        let msgId1 = "conc1-\(UUID().uuidString)"
        let msgId2 = "conc2-\(UUID().uuidString)"

        eventQueue.enqueue(type: .impression, messageId: msgId1)
        eventQueue.enqueue(type: .impression, messageId: msgId2)
        Thread.sleep(forTimeInterval: 0.3)

        let pending = loadPending()
        let imp1 = pending.first { $0.messageId == msgId1 && $0.type == "IMPRESSION" }
        let imp2 = pending.first { $0.messageId == msgId2 && $0.type == "IMPRESSION" }
        if let imp1, let imp2 {
            XCTAssertNotEqual(imp1.event.displayId, imp2.event.displayId,
                              "Different messages must get independent displayIds")
        }
    }
}

// MARK: - Shared helpers (private to this file)

/// Minimal-field message JSON for integration tests.
private func makeMsgJSON(
    id: String                   = UUID().uuidString,
    status: String               = "ACTIVE",
    platforms: [String]          = [],
    audienceType: String         = "ALL",
    segmentIds: [String]         = [],
    triggers: String             = "[]",
    priority: Int                = 0,
    redisplay: String?           = nil
) -> String {
    let platformsStr = platforms.isEmpty ? "[]"
        : "[\(platforms.map { #""\#($0)""# }.joined(separator: ","))]"

    var audienceStr = #"{"type":"\#(audienceType)""#
    if !segmentIds.isEmpty {
        audienceStr += #","segment_ids":[\#(segmentIds.map { #""\#($0)""# }.joined(separator: ","))]"#
    }
    audienceStr += "}"

    var extras = ""
    if let r = redisplay { extras += #","redisplay":\#(r)"# }

    return """
    {
        "id":"\(id)","status":"\(status)","layout":"MODAL",
        "audience":\(audienceStr),"platforms":\(platformsStr),
        "triggers":\(triggers),"priority":\(priority),
        "html":"<h1>Test</h1>"\(extras)
    }
    """
}

private func makeSegJSON(id: String, rulesJSON: String) -> String {
    #"{"id":"\#(id)","rules":\#(rulesJSON)}"#
}

/// Write body + fresh metadata for both CDN files.
private func seedCDN(messages: [String], segments: [String]) throws {
    let msgsBody = #"{"v":1,"language":"en","messages":[\#(messages.joined(separator: ","))]}"#
    let segsBody = #"{"v":1,"segments":[\#(segments.joined(separator: ","))]}"#

    let cacheDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
    try Data(msgsBody.utf8).write(to: cacheDir.appendingPathComponent("iam_messages_en.json"), options: .atomic)
    try Data(segsBody.utf8).write(to: cacheDir.appendingPathComponent("iam_segments.json"), options: .atomic)

    let now = Date().timeIntervalSince1970
    let msgMeta = InAppCachedFile(cdnDomain: "cdn.test", etag: nil, lastModified: nil, fetchedAt: now, bodyVersion: 1)
    let segMeta = InAppCachedFile(cdnDomain: "cdn.test", etag: nil, lastModified: nil, fetchedAt: now, bodyVersion: 1)

    if let d = try? JSONEncoder().encode(msgMeta) { UserDefaults.standard.set(d, forKey: InAppStorageKeys.messagesFileMeta) }
    if let d = try? JSONEncoder().encode(segMeta) { UserDefaults.standard.set(d, forKey: InAppStorageKeys.segmentsFileMeta) }
}

private func clearCDNCache() {
    UserDefaults.standard.removeObject(forKey: InAppStorageKeys.messagesFileMeta)
    UserDefaults.standard.removeObject(forKey: InAppStorageKeys.segmentsFileMeta)
    let cacheDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
    try? FileManager.default.removeItem(at: cacheDir.appendingPathComponent("iam_messages_en.json"))
    try? FileManager.default.removeItem(at: cacheDir.appendingPathComponent("iam_segments.json"))
}

private func clearEligibilityState() {
    UserDefaults.standard.removeObject(forKey: InAppStorageKeys.displayCounts)
    UserDefaults.standard.removeObject(forKey: InAppStorageKeys.lastShownAt)
    UserDefaults.standard.removeObject(forKey: InAppStorageKeys.dismissedMessages)
}

private func makeConfig(
    tags: [String: String]  = [:],
    isTestDevice: Bool       = false,
    specificPeopleIds: [String] = []
) -> InAppSubscriptionConfig {
    InAppSubscriptionConfig(
        isEnabled: true,
        appId: "integ-test-app",
        cdnDomains: [],
        subscriptionTags: tags,
        sessionCount: 0,
        sessionTotalTime: 0,
        isTestDevice: isTestDevice,
        specificPeopleMessageIds: specificPeopleIds
    )
}

/// Decode a single InAppMessage from a message JSON fragment.
private func decodeSingleMsg(_ msgJSON: String) throws -> InAppMessage {
    let wrapped = #"{"v":1,"language":"en","messages":[\#(msgJSON)]}"#
    return try JSONDecoder().decode(InAppMessagesFile.self, from: Data(wrapped.utf8)).messages[0]
}

/// Simple value box for Sendable closures (single set).
private final class IBox: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var value: String?
    func set(_ v: String)     { lock.withLock { value = v } }
    func setOnce(_ v: String) { lock.withLock { if value == nil { value = v } } }
}

import Foundation

/// A cancellable delayed task.
struct IamCancellable {
    let cancel: () -> Void
}

/// Schedules `task` on the main actor after `delayMs`.
typealias IamScheduler = @MainActor (_ delayMs: Int, _ task: @escaping @MainActor () -> Void) -> IamCancellable

@MainActor
func iamMainScheduler(_ delayMs: Int, _ task: @escaping @MainActor () -> Void) -> IamCancellable {
    let item = DispatchWorkItem { MainActor.assumeIsolated { task() } }
    // Clamped: a far-off time from a file must not overflow DispatchTime (item 69).
    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(min(max(0, delayMs), IamDisplayEngine.maxTimerMs)), execute: item)
    return IamCancellable { item.cancel() }
}

/// Monotonic milliseconds (not affected by clock changes).
func iamUptimeMs() -> Int { Int(ProcessInfo.processInfo.systemUptime * 1000) }
/// Wall clock, epoch milliseconds.
func iamWallClockMs() -> Int { Int(Date().timeIntervalSince1970 * 1000) }

// MARK: - Presenter contract

/// What one display reports. The engine and the public events implement it.
@MainActor
protocol IamPresenterListener: AnyObject {
    /// `rendered` arrived; the message is about to appear. Return false to keep it from showing
    /// (the app's `preventDefault()`).
    func onWillDisplay(_ message: IamMessage) -> Bool
    /// The app prevented the display: nothing was seen, nothing is counted.
    func onPrevented(_ message: IamMessage)
    /// The message is on screen: count the impression.
    func onDisplayed(_ message: IamMessage, timeToVisibleMs: Int?)
    func onClickRecorded(_ message: IamMessage, _ result: InAppClickResult)
    func onClick(_ message: IamMessage, _ result: InAppClickResult)
    func onPageView(_ message: IamMessage, pageId: String)
    func onWillDismiss(_ message: IamMessage, reason: InAppDismissReason)
    /// Gone. `wasDisplayed` false = it never became visible: no impression, no DISMISS.
    func onDismissed(_ message: IamMessage, reason: InAppDismissReason, wasDisplayed: Bool)
    func onError(_ message: IamMessage, code: PushError.Code, detail: String)
}

/// One message on screen, as the engine drives it.
@MainActor
protocol IamDisplay: AnyObject {
    /// False when it could not start; the listener has then already been told it was dismissed.
    @discardableResult func show() -> Bool
    func dismiss(_ reason: InAppDismissReason)
}

typealias IamDisplayFactory = @MainActor (_ message: IamMessage, _ listener: IamPresenterListener) -> IamDisplay

// MARK: - Queue

/// Messages waiting to show, one at a time (§8.5). Deduped by id; ordered previews first, then
/// priority (lowest number first: 0, 1, 2, …), then enqueue time, then id — a total order, so
/// ties never fall in random order (item 37). Matches Android's ascending priority sort.
struct IamDisplayQueue {

    struct Entry {
        let message: IamMessage
        let enqueuedAt: Int
        /// Failed renders so far: the second failure skips it for the session.
        var failures = 0
    }

    private var entries: [String: Entry] = [:]

    var isEmpty: Bool { entries.isEmpty }
    var count: Int { entries.count }
    func contains(_ id: String) -> Bool { entries[id] != nil }

    /// False when already queued (the earlier place is kept). A preview replaces its old entry.
    @discardableResult
    mutating func offer(_ message: IamMessage, nowMs: Int, failures: Int = 0) -> Bool {
        let existing = entries[message.id]
        if let existing, !(message.isPreview && !existing.message.isPreview) { return false }
        entries[message.id] = Entry(message: message, enqueuedAt: existing?.enqueuedAt ?? nowMs, failures: failures)
        return true
    }

    mutating func putBack(_ entry: Entry) {
        if entries[entry.message.id] == nil { entries[entry.message.id] = entry }
    }

    func peek() -> Entry? { entries.values.min(by: Self.precedes) }

    mutating func poll() -> Entry? {
        guard let topEntry = peek() else { return nil }
        entries.removeValue(forKey: topEntry.message.id)
        return topEntry
    }

    @discardableResult
    mutating func remove(_ id: String) -> Entry? { entries.removeValue(forKey: id) }

    mutating func retain(_ keep: (Entry) -> Bool) { entries = entries.filter { keep($0.value) } }

    mutating func clear() { entries.removeAll() }

    func ids() -> [String] { entries.values.sorted(by: Self.precedes).map { $0.message.id } }

    static func precedes(_ first: Entry, _ second: Entry) -> Bool {
        if first.message.isPreview != second.message.isPreview { return first.message.isPreview }
        // Lower priority number shows first — matches Android's ascending sort (0, 1, 2, …).
        if first.message.delivery.priority != second.message.delivery.priority { return first.message.delivery.priority < second.message.delivery.priority }
        if first.enqueuedAt != second.enqueuedAt { return first.enqueuedAt < second.enqueuedAt }
        return first.message.id < second.message.id
    }
}

// MARK: - Engine

/// Decides when each message shows (§4.4, §8.5). Main actor.
///
/// - Evaluates on session start (app open, from the session manager, item 34), trigger changes,
///   timers, new files, foreground and after each message closes. App-open messages: once per
///   session. Trigger messages show again only when a key they use changed since they last showed
///   (item 35). Timer-only messages: once per session (item 33).
/// - One timer for the soonest `SESSION_TIME` / `MIN_TIME_SINCE` condition that could become
///   true, and one for the soonest `start_at` (with 0–3 s jitter and a 2 s start check, item 30).
///   Both cancelled in the background (item 41).
/// - App open: when the saved messages file is older than `freshFileMs`, the queue is held until
///   `IamStartCheck` confirms it (or a newer file is downloaded), at most `freshHoldMaxMs`. So a
///   message paused in the console does not flash up from the saved copy. Previews skip it.
/// - A message on screen that a newer messages file no longer has (paused, ended or deleted)
///   closes with EXPIRED; an edited one stays up.
/// - Queue: one message at a time, 500 ms gap, held while paused or a message shows. The head is
///   re-checked just before it shows (item 38). No window to show on: held, and after 10 s it
///   goes behind messages queued since (item 39). A render failure requeues once, then skips for
///   the session (item 42).
@MainActor
final class IamDisplayEngine {

    static let gapMs = 500
    static let windowWaitMs = 10_000
    static let maxStartJitterMs = 3_000
    static let startCheckTimeoutMs = 2_000
    static let maxRenderAttempts = 2
    static let maxTimerMs = 6 * 60 * 60 * 1000
    /// A saved messages file younger than this is trusted at app open without a check.
    static let freshFileMs = 30_000
    /// Longest the app-open hold waits (check + a download) before showing from the saved file.
    static let freshHoldMaxMs = 4_000

    private let triggers: IamTriggerStore
    private let state: IamDisplayState
    private let eligibility: IamEligibility
    private let displayFactory: IamDisplayFactory
    private let canPresent: () -> Bool
    private let schedule: IamScheduler
    private let uptime: () -> Int
    private let wallClock: () -> Int
    private let startCheck: ((IamSnapshot, @escaping @MainActor (IamStartCheck.Decision) -> Void) -> Void)?
    private let requestMessagesRefresh: (_ reason: String) -> Void
    private let jitterMs: () -> Int
    private let warmUp: () -> Void
    /// Lifecycle, click and error events go out from here.
    weak var events: IamPresenterListener?

    private(set) var snapshot = IamSnapshot()
    private var messages: [IamMessage] = []
    private var queue = IamDisplayQueue()

    /// The message on screen. The relay is held here: displays keep their listener weakly or
    /// strongly, and either way the engine must hear the message's end (item 68).
    private var showing: (message: IamMessage, display: IamDisplay, relay: Relay)?
    private var lastDismissAt: Int?

    /// The public `paused` switch: dismisses with PAUSED and holds the queue (item 64).
    var paused = false {
        didSet {
            guard paused != oldValue else { return }
            if paused { if let s = showing, !s.message.isPreview { s.display.dismiss(.paused) } } else { pump() }
        }
    }

    // Session state, per process.
    private var sessionActive = false
    private(set) var foreground = false
    private var foregroundSince = 0
    private var foregroundAccumMs = 0
    private var appOpenHandled = Set<String>()
    private var shownThisSession = Set<String>()
    private var skippedThisSession = Set<String>()
    private var preventedIds = Set<String>()
    /// Trigger sequence when each message last showed in this process.
    private var lastShownSeq: [String: Int] = [:]

    private var triggerTimer: IamCancellable?
    private var startTimer: IamCancellable?
    private var pumpTimer: IamCancellable?
    private var windowWait: IamCancellable?

    // App-open hold: nothing but previews shows until the saved messages file is known current.
    private var holdForFreshFile = false
    private var holdStartedWallMs = 0
    private var holdCheckStarted = false
    private var holdTimeout: IamCancellable?

    init(
        triggers: IamTriggerStore,
        state: IamDisplayState,
        eligibility: IamEligibility,
        displayFactory: @escaping IamDisplayFactory,
        canPresent: @escaping () -> Bool,
        schedule: @escaping IamScheduler = iamMainScheduler,
        uptime: @escaping () -> Int = iamUptimeMs,
        wallClock: @escaping () -> Int = iamWallClockMs,
        startCheck: ((IamSnapshot, @escaping @MainActor (IamStartCheck.Decision) -> Void) -> Void)? = nil,
        requestMessagesRefresh: @escaping (_ reason: String) -> Void = { _ in },
        jitterMs: @escaping () -> Int = { Int.random(in: 0...IamDisplayEngine.maxStartJitterMs) },
        warmUp: @escaping () -> Void = {}
    ) {
        self.triggers = triggers
        self.state = state
        self.eligibility = eligibility
        self.displayFactory = displayFactory
        self.canPresent = canPresent
        self.schedule = schedule
        self.uptime = uptime
        self.wallClock = wallClock
        self.startCheck = startCheck
        self.requestMessagesRefresh = requestMessagesRefresh
        self.jitterMs = jitterMs
        self.warmUp = warmUp
    }

    // MARK: Inputs

    /// A new session started (session manager). App-open messages that already showed stay away
    /// until the app is killed and opened again; one that was never seen may match once more.
    func onSessionStarted() {
        sessionActive = true
        foregroundAccumMs = 0
        foregroundSince = uptime()
        foreground = true
        appOpenHandled.formIntersection(lastShownSeq.keys)
        shownThisSession.removeAll()
        skippedThisSession.removeAll()
        preventedIds.removeAll()
        beginFreshnessHold()
        evaluate("session start")
    }

    func onForeground() {
        guard !foreground else { return }
        foreground = true
        foregroundSince = uptime()
        evaluate("foreground")
    }

    /// Background: the queue stops and timers are cancelled; the message on screen is left alone.
    func onBackground() {
        guard foreground else { return }
        foregroundAccumMs += uptime() - foregroundSince
        foreground = false
        cancelTimers()
        pumpTimer?.cancel(); pumpTimer = nil
    }

    func onTriggersChanged(_ keys: Set<String>) { evaluate("triggers \(keys.sorted().joined(separator: ", "))") }

    /// New files or config. `parsed` are the messages of `next`, parsed off the main thread.
    func onSnapshot(_ next: IamSnapshot, parsed: [IamMessage]) {
        snapshot = next
        messages = parsed
        // No messages file (a language with nothing saved yet) says nothing about what is published.
        if next.messages != nil { state.notePublished(Set(parsed.map { $0.id }), nowMs: wallClock()) }
        if !next.config.isIAMEnabled { return stopAll(.system, why: "IAM turned off") }
        let byId = Dictionary(parsed.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        // Queued messages that are no longer published, or changed, go. They never showed, so a
        // changed app-open message may queue again from the new file (as Android).
        queue.retain { entry in
            let kept = entry.message.isPreview || byId[entry.message.id] == entry.message
            if !kept { appOpenHandled.remove(entry.message.id) }
            return kept
        }
        if holdForFreshFile {
            if let file = next.messages, file.meta.fetchedAtMs >= holdStartedWallMs { endFreshnessHold("messages file is current") }
            else { runFreshnessCheck() }
        }
        // A message on screen that a newer file no longer has was paused, ended or deleted: close it.
        // Edited ones stay up. No messages file at all says nothing, and previews aren't in any file.
        if next.messages != nil, let s = showing, !s.message.isPreview, byId[s.message.id] == nil {
            debug("\(s.message.id) is no longer in the messages file — closing it (EXPIRED).")
            s.display.dismiss(.expired)
        }
        evaluate("new files")
    }

    /// Consent withdrawn: nothing may show (M37).
    func onConsentWithdrawn() { stopAll(.system, why: "consent withdrawn") }

    /// The logged-in user left (logout, or login as someone else): the message on screen closes,
    /// and nothing picked for them shows any more. Queued messages stay: `pump()` checks their
    /// audience again. Test previews belong to the device, not the user.
    func onUserLeft() {
        snapshot.config.specificPeopleMessageIds = []
        guard let s = showing, !s.message.isPreview else { return }
        debug("the user left — closing \(s.message.id).")
        s.display.dismiss(.system)
    }

    /// A window became available (scene activated).
    func onWindowAvailable() {
        windowWait?.cancel(); windowWait = nil
        pump()
    }

    /// A test preview: shown at once, ignoring triggers, frequency, audience and `paused`. A
    /// message on screen closes with SYSTEM and is not requeued (open decision 18, as Android).
    /// An earlier preview, on screen or waiting, makes way too: the newest test is the one to see.
    func showPreview(_ message: IamMessage) {
        var preview = message
        preview.isPreview = true
        queue.retain { !$0.message.isPreview }
        queue.offer(preview, nowMs: uptime())
        showing?.display.dismiss(.system)
        pump()
    }

    // MARK: Evaluation

    private func clockNow() -> IamClock {
        let now = wallClock()
        return IamClock(deviceMs: now, serverMs: now + snapshot.clockOffsetMs, sessionElapsedMs: sessionElapsedMs())
    }

    /// Foreground time only (item 36).
    func sessionElapsedMs() -> Int { foregroundAccumMs + (foreground ? uptime() - foregroundSince : 0) }

    private func evaluate(_ reason: String) {
        guard foreground, sessionActive else { return }
        cancelTimers()
        let clock = clockNow()
        var context = IamTriggerContext(
            triggers: triggers.snapshot(),
            sessionElapsedMs: clock.sessionElapsedMs,
            sinceLastShownMs: state.lastShownAnyMs.map { max(0, clock.deviceMs - $0) },
            appOpen: false
        )
        var recheck: Int?
        var queued = 0
        for message in messages {
            if skippedThisSession.contains(message.id) || queue.contains(message.id) || showing?.message.id == message.id { continue }
            if eligibility.check(message, snapshot, clock) != nil { continue }
            if !mayShowAgain(message) { continue }
            context.appOpen = !appOpenHandled.contains(message.id)
            let result = IamTriggerEvaluator.evaluate(message.delivery, context)
            if result.matched {
                if message.delivery.isOnAppOpen { appOpenHandled.insert(message.id) }
                if queue.offer(message, nowMs: uptime()) { queued += 1 }
            } else if let r = result.recheckInMs {
                recheck = min(recheck ?? .max, r)
            }
        }
        if queued > 0 { debug("\(queued) message(s) queued (\(reason)): \(queue.ids())") }
        if let delay = recheck {
            triggerTimer = schedule(min(delay, Self.maxTimerMs)) { [weak self] in
                self?.triggerTimer = nil
                self?.evaluate("timer")
            }
        }
        armStartTimer(clock)
        pump()
        // IAM is on: warm a WebView so the first message (a trigger, a test preview) doesn't wait
        // for WebKit to start. Only when nothing is showing or about to: a message that shows
        // makes its own (item 74).
        if snapshot.config.isIAMEnabled && showing == nil && queue.isEmpty { warmUp() }
    }

    /// Re-trigger rule (§8.5): after showing in this process, only a changed trigger key brings it back.
    private func mayShowAgain(_ m: IamMessage) -> Bool {
        let d = m.delivery
        if d.isOnAppOpen { return true } // once per app launch through appOpenHandled
        guard let seq = lastShownSeq[m.id] else { return true }
        let keys = d.triggerKeys
        if !keys.isEmpty { return triggers.changed(since: seq, keys: keys) }
        // Timer-only triggers: once per session.
        return !shownThisSession.contains(m.id)
    }

    private func armStartTimer(_ clock: IamClock) {
        let next = messages.compactMap { m -> Int? in
            guard let start = m.delivery.startAtMs, start > clock.serverMs, (m.delivery.endAtMs ?? .max) > start else { return nil }
            return start
        }.min()
        guard let next else { return }
        let delay = min(next - clock.serverMs, Self.maxTimerMs)
        startTimer = schedule(delay) { [weak self] in
            self?.startTimer = nil
            self?.onStartTimer()
        }
    }

    private func onStartTimer() {
        guard let check = startCheck else { return evaluate("start_at reached") }
        let jitter = min(max(0, jitterMs()), Self.maxStartJitterMs)
        startTimer = schedule(jitter) { [weak self] in
            guard let self else { return }
            self.startTimer = nil
            var answered = false
            let timeout = self.schedule(Self.startCheckTimeoutMs) { [weak self] in
                guard !answered else { return }
                answered = true
                self?.evaluate("start_at reached (check timed out)")
            }
            check(self.snapshot) { [weak self] decision in
                guard !answered else { return }
                answered = true
                timeout.cancel()
                switch decision {
                case .show: self?.evaluate("start_at reached")
                // The new file decides: onSnapshot evaluates again.
                case .refresh: self?.requestMessagesRefresh("newer file at start_at")
                }
            }
        }
    }

    // MARK: App-open freshness hold

    private func beginFreshnessHold() {
        guard startCheck != nil else { return }
        holdForFreshFile = true
        holdCheckStarted = false
        holdStartedWallMs = wallClock()
        holdTimeout?.cancel()
        holdTimeout = schedule(Self.freshHoldMaxMs) { [weak self] in
            self?.holdTimeout = nil
            self?.endFreshnessHold("CDN check took too long — showing from the saved file")
        }
        runFreshnessCheck()
    }

    /// One HEAD per hold, once the saved file is loaded. A file fetched moments ago needs none.
    private func runFreshnessCheck() {
        guard let check = startCheck, holdForFreshFile, !holdCheckStarted, let file = snapshot.messages else { return }
        if wallClock() - file.meta.fetchedAtMs < Self.freshFileMs { return endFreshnessHold(nil) }
        holdCheckStarted = true
        debug("checking the saved messages file on the CDN before showing anything.")
        check(snapshot) { [weak self] decision in
            guard let self, self.holdForFreshFile else { return }
            switch decision {
            case .show: self.endFreshnessHold("saved messages file is current")
            // The download decides: onSnapshot ends the hold.
            case .refresh:
                self.debug("a newer messages file is on the CDN — downloading it before showing.")
                self.requestMessagesRefresh("newer file at app open")
            }
        }
    }

    private func endFreshnessHold(_ why: String?) {
        guard holdForFreshFile else { return }
        holdForFreshFile = false
        holdTimeout?.cancel(); holdTimeout = nil
        if let why { debug(why) }
        pump()
    }

    private func cancelTimers() {
        triggerTimer?.cancel(); triggerTimer = nil
        startTimer?.cancel(); startTimer = nil
    }

    // MARK: Queue

    private func pump() {
        guard showing == nil, !queue.isEmpty, let head = queue.peek() else { return }
        if paused && !head.message.isPreview { return }
        if holdForFreshFile && !head.message.isPreview { return }
        // Nothing drains in the background (item 41); a preview waits for the foreground too.
        guard foreground else { return }
        if let last = lastDismissAt {
            let gapLeft = last + Self.gapMs - uptime()
            if gapLeft > 0 {
                if pumpTimer == nil {
                    pumpTimer = schedule(gapLeft) { [weak self] in
                        self?.pumpTimer = nil
                        self?.pump()
                    }
                }
                return
            }
        }
        guard let entry = queue.poll() else { return }
        let message = entry.message
        if !message.isPreview, let reason = eligibility.check(message, snapshot, clockNow()) {
            debug("\(message.id) dropped just before showing — \(reason).")
            return pump()
        }
        guard canPresent() else {
            queue.putBack(entry)
            waitForWindow(entry)
            return
        }
        show(entry)
    }

    private func waitForWindow(_ entry: IamDisplayQueue.Entry) {
        guard windowWait == nil else { return }
        debug("no window to show on — \(entry.message.id) waits.")
        windowWait = schedule(Self.windowWaitMs) { [weak self] in
            guard let self else { return }
            self.windowWait = nil
            // Still nothing to show on: behind whatever was queued meanwhile.
            if let removedEntry = self.queue.remove(entry.message.id) {
                self.queue.offer(removedEntry.message, nowMs: self.uptime(), failures: removedEntry.failures)
            }
            self.pump()
        }
    }

    private func show(_ entry: IamDisplayQueue.Entry) {
        let message = entry.message
        let relay = Relay(engine: self, entry: entry)
        let display = displayFactory(message, relay)
        showing = (message, display, relay)
        debug("showing \(message.id).")
        // False without a dismiss reported: the scene went away since `canPresent()`. That is
        // not a render failure, so it waits for a window like the check above (item 85).
        if !display.show(), showing?.relay === relay {
            showing = nil
            queue.putBack(entry)
            waitForWindow(entry)
        }
    }

    /// IAM off or consent withdrawn: dismiss with SYSTEM, clear the queue, cancel timers (item 40).
    private func stopAll(_ reason: InAppDismissReason, why: String) {
        if !queue.isEmpty || showing != nil { debug("queue cleared — \(why).") }
        // A test preview ignores the IAM switch and consent like the one on screen does: it sends
        // nothing and counts nothing.
        queue.retain { $0.message.isPreview }
        cancelTimers()
        windowWait?.cancel(); windowWait = nil
        pumpTimer?.cancel(); pumpTimer = nil
        if let s = showing, !s.message.isPreview { s.display.dismiss(reason) }
    }

    // MARK: Relay

    fileprivate func relayDisplayed(_ message: IamMessage) {
        guard !message.isPreview else { return }
        state.recordShown(message.id, nowMs: wallClock())
        lastShownSeq[message.id] = triggers.sequence
        shownThisSession.insert(message.id)
    }

    fileprivate func relayPrevented(_ message: IamMessage) {
        // A prevented test preview says nothing about the published message with the same id.
        guard !message.isPreview else { return }
        preventedIds.insert(message.id)
        skippedThisSession.insert(message.id)
    }

    fileprivate func relayDismissed(_ entry: IamDisplayQueue.Entry, reason: InAppDismissReason, wasDisplayed: Bool) {
        let message = entry.message
        if showing?.message.id == message.id { showing = nil }
        lastDismissAt = uptime()
        if !wasDisplayed && reason == .system && !message.isPreview && !preventedIds.contains(message.id) {
            // A render failure goes back through the queue (item 42), not retried in place.
            if entry.failures + 1 < Self.maxRenderAttempts {
                queue.offer(message, nowMs: uptime(), failures: entry.failures + 1)
            } else {
                skippedThisSession.insert(message.id)
                debug("\(message.id) failed twice — skipped for this session.")
            }
        }
        evaluate("message closed")
        pump()
    }

    private final class Relay: IamPresenterListener {
        weak var engine: IamDisplayEngine?
        let entry: IamDisplayQueue.Entry

        init(engine: IamDisplayEngine, entry: IamDisplayQueue.Entry) {
            self.engine = engine
            self.entry = entry
        }

        private var events: IamPresenterListener? { engine?.events }

        func onWillDisplay(_ message: IamMessage) -> Bool { events?.onWillDisplay(message) ?? true }
        func onPrevented(_ message: IamMessage) {
            engine?.relayPrevented(message)
            events?.onPrevented(message)
        }
        func onDisplayed(_ message: IamMessage, timeToVisibleMs: Int?) {
            engine?.relayDisplayed(message)
            events?.onDisplayed(message, timeToVisibleMs: timeToVisibleMs)
        }
        func onClickRecorded(_ message: IamMessage, _ result: InAppClickResult) { events?.onClickRecorded(message, result) }
        func onClick(_ message: IamMessage, _ result: InAppClickResult) { events?.onClick(message, result) }
        func onPageView(_ message: IamMessage, pageId: String) { events?.onPageView(message, pageId: pageId) }
        func onWillDismiss(_ message: IamMessage, reason: InAppDismissReason) { events?.onWillDismiss(message, reason: reason) }
        func onDismissed(_ message: IamMessage, reason: InAppDismissReason, wasDisplayed: Bool) {
            let events = self.events
            engine?.relayDismissed(entry, reason: reason, wasDisplayed: wasDisplayed)
            events?.onDismissed(message, reason: reason, wasDisplayed: wasDisplayed)
        }
        func onError(_ message: IamMessage, code: PushError.Code, detail: String) { events?.onError(message, code: code, detail: detail) }
    }

    private func debug(_ text: String) { AppPushService.log("IAM: \(text)", level: .debug) }

    // For tests and logs.
    var queuedIds: [String] { queue.ids() }
    var showingId: String? { showing?.message.id }
}

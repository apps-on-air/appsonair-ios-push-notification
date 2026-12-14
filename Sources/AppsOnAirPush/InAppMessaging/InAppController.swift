import Foundation
import UIKit

// MARK: - Controller

/// Owns the config and the CDN files (§8.4): state lives on the main actor as one immutable
/// `IamSnapshot`; downloads run in the `IamCdnFetcher` actor and report back here.
///
/// - Config from both the subscription and the session-start responses (items 11, 12); a body
///   without `isInAppMessagingEnabled` is ignored, invalid fields keep their last value.
/// - Saved config and files are tied to the app id (item 14).
/// - First launch (no config ever received): both files are prefetched from
///   `blob.appsonair.com` (item 15); nothing shows until the config turns IAM on.
/// - Refresh (item 20): on every config with IAM on, on a language change, and on foreground
///   after 15 min (never the launch foreground). One refresh per kind at a time plus one queued
///   rerun. A refresh that failed everywhere retries after 5, 15 and 45 s, at most 3 per session.
@MainActor
final class IamController {

    static let shared = IamController()

    static let defaultCdnDomain = "blob.appsonair.com"
    static let foregroundMinIntervalMs = 15 * 60 * 1000
    static let retryDelaysMs = [5_000, 15_000, 45_000]

    enum Kind: CaseIterable, CustomStringConvertible {
        case segments, messages
        var description: String { self == .segments ? "segments" : "messages" }
    }

    private(set) var snapshot = IamSnapshot()
    private(set) var started = false

    /// Told with the new snapshot whenever the config or file content changed.
    var onSnapshot: ((IamSnapshot) -> Void)?

    // Seams.
    var clock: () -> Int = iamWallClockMs
    var schedule: IamScheduler = iamMainScheduler
    var language: () -> String = { AppPushService.shared.language }
    var consent: () -> Bool = { AppPushService.hasConsent }
    var transport: IamCdnTransport = IamURLSessionTransport()
    var emitError: (PushError) -> Void = { AppPushService.emitError($0) }

    private var configStore: IamConfigStore?
    private(set) var fileStore: IamFileStore?
    private var fetcher: IamCdnFetcher?
    private(set) var appId = ""

    private var running = Set<Kind>()
    private var rerun = Set<Kind>()
    private var retriesThisSession = 0
    private var retryGeneration = 0
    private var foregroundsSeen = 0

    /// Loads the saved config and files, so a slow or failed registration never delays the
    /// first message. Called from `AppPushService.initialize()`.
    func start(appId: String, dir: URL? = IamStorage.directory()) {
        guard !started else { return }
        started = true
        self.appId = appId
        IamConfigStore.removeLegacyDefaults()
        let store = IamConfigStore(dir: dir, appId: appId)
        configStore = store
        let files = IamFileStore(dir: dir, appId: appId.isEmpty ? nil : appId)
        fileStore = files
        if !appId.isEmpty {
            fetcher = IamCdnFetcher(transport: transport, store: files, appId: appId, clock: { iamWallClockMs() })
        }
        // Config and files saved under another app id are dropped (item 14).
        if store.belongsToOtherApp() {
            AppPushService.log("IAM: saved config and files belong to another app id — removed.", level: .warn)
            store.remove()
            files.removeAll()
        }
        let saved = store.load()
        let (lang, messages) = loadSavedMessages(language())
        snapshot = IamSnapshot(config: saved ?? IamSubscriptionConfig(), segments: files.load(.segments),
                               messages: messages, messagesLanguage: lang)
        AppPushService.log("IAM: started. enabled=\(snapshot.config.isIAMEnabled) cdnDomains=\(snapshot.config.cdnDomains) " +
                           "segments=\(snapshot.segments != nil) messages=\(snapshot.messagesLanguage ?? "-")", level: .debug)
        onSnapshot?(snapshot)
        if isFirstLaunch(snapshot.config) { refresh(Kind.allCases, "first launch prefetch") }
    }

    // MARK: Hooks from the push core

    /// A `/v1/subscriptions` or `/v1/sessions` response body.
    func applyConfig(_ body: [String: IamJSON], source: String) {
        guard started else { return }
        guard SubscriptionConfigParser.hasConfig(body) else {
            AppPushService.log("IAM: \(source) has no in-app messaging config — saved config kept.", level: .debug)
            return
        }
        let previous = snapshot.config
        let result = SubscriptionConfigParser.parse(body, previous: previous, nowMs: clock())
        if !result.warnings.isEmpty {
            AppPushService.log("IAM: \(source) fields kept at their last value — \(result.warnings.joined(separator: "; "))", level: .warn)
        }
        let next = result.config
        configStore?.save(next)
        snapshot.config = next
        if previous.isIAMEnabled && !next.isIAMEnabled {
            AppPushService.log("IAM: turned off for this app — nothing will be shown.", level: .info)
        } else if !previous.isIAMEnabled && next.isIAMEnabled {
            AppPushService.log("IAM: turned on. cdnDomains=\(next.cdnDomains)", level: .info)
        } else {
            AppPushService.log("IAM: config applied. enabled=\(next.isIAMEnabled)", level: .debug)
        }
        onSnapshot?(snapshot)
        if next.isIAMEnabled {
            refresh(Kind.allCases, source)
        } else {
            retryGeneration += 1
        }
    }

    func onSessionStarted() {
        retriesThisSession = 0
    }

    func onForeground() {
        guard started else { return }
        // Never called for the launch foreground: the registration that follows covers it.
        foregroundsSeen += 1
        if !snapshot.config.isIAMEnabled { return }
        let lastCheck = min(snapshot.segments?.meta.fetchedAtMs ?? 0, snapshot.messages?.meta.fetchedAtMs ?? 0)
        if clock() - lastCheck < Self.foregroundMinIntervalMs { return }
        refresh(Kind.allCases, "foreground")
    }

    func onLanguageChanged(_ language: String) {
        guard started else { return }
        let wanted = IamCdnResource.languageCandidates(language).first
        if wanted != snapshot.messagesLanguage {
            // The new language's saved file, if any, until the refresh answers.
            let (lang, saved) = loadSavedMessages(language)
            snapshot.messages = saved
            snapshot.messagesLanguage = lang
            onSnapshot?(snapshot)
        }
        refresh([.messages], "language changed to \(language)")
    }

    func onConsentChanged(_ granted: Bool) {
        guard started else { return }
        if !granted {
            retryGeneration += 1
            AppPushService.log("IAM: consent withdrawn — fetches stopped. Saved files kept.", level: .info)
        } else if snapshot.config.isIAMEnabled {
            refresh(Kind.allCases, "consent given")
        }
    }

    /// A scheduled message's start check saw a newer messages file (M20).
    func refreshMessages(_ reason: String) { refresh([.messages], reason) }

    // MARK: Refresh

    private func isFirstLaunch(_ c: IamSubscriptionConfig) -> Bool { !c.isReceived && c.cdnDomains.isEmpty }

    private func mayFetch() -> Bool {
        started && consent() && (snapshot.config.isIAMEnabled || isFirstLaunch(snapshot.config))
    }

    private func domains() -> [String] {
        snapshot.config.cdnDomains.isEmpty ? [Self.defaultCdnDomain] : snapshot.config.cdnDomains
    }

    private func refresh(_ kinds: [Kind], _ reason: String) {
        guard let fetcher else { return }
        for kind in kinds {
            guard mayFetch() else {
                AppPushService.log("IAM: \(kind) refresh skipped (\(reason)) — IAM off or no consent.", level: .debug)
                continue
            }
            if running.contains(kind) {
                rerun.insert(kind)
                continue
            }
            running.insert(kind)
            let domains = domains()
            let language = language()
            AppPushService.log("IAM: refreshing \(kind) (\(reason)).", level: .debug)
            Task { [weak self] in
                let resource: IamCdnResource
                let outcome: IamFetchOutcome
                switch kind {
                case .segments:
                    resource = .segments
                    outcome = await fetcher.fetch(.segments, domains: domains)
                case .messages:
                    (resource, outcome) = await Self.fetchMessages(fetcher, language: language, domains: domains)
                }
                let offset = await fetcher.clockOffsetMs
                self?.onFetched(kind, resource, outcome, offset)
            }
        }
    }

    /// Walks the language chain; moves on only when every CDN said the file does not exist (item 17).
    nonisolated private static func fetchMessages(_ fetcher: IamCdnFetcher, language: String, domains: [String]) async -> (IamCdnResource, IamFetchOutcome) {
        let candidates = IamCdnResource.languageCandidates(language)
        for (i, lang) in candidates.enumerated() {
            let resource = IamCdnResource.messages(language: lang)
            let outcome = await fetcher.fetch(resource, domains: domains)
            if i < candidates.count - 1, case .failed(_, true) = outcome {
                AppPushService.log("IAM: no messages file for \"\(lang)\" — trying \"\(candidates[i + 1])\".", level: .debug)
                continue
            }
            return (resource, outcome)
        }
        let fallback = IamCdnResource.messages(language: "en")
        return (fallback, .failed(reason: "no language", allNotFound: false))
    }

    func onFetched(_ kind: Kind, _ resource: IamCdnResource, _ outcome: IamFetchOutcome, _ clockOffsetMs: Int?) {
        running.remove(kind)
        let current = snapshot
        var next = current
        if let clockOffsetMs { next.clockOffsetMs = clockOffsetMs }
        var contentChanged = false
        switch outcome {
        case .updated(let file):
            next.set(kind, file, resource.language)
            contentChanged = true
        case .unchanged(let meta):
            let held = kind == .segments ? current.segments
                : (current.messagesLanguage == resource.language ? current.messages : nil)
            if let held {
                next.set(kind, IamCachedCdnFile(body: held.body, json: held.json, meta: meta), resource.language)
            } else if let file = fileStore?.load(resource) {
                next.set(kind, file, resource.language)
                contentChanged = true
            }
        case .failed(let reason, _):
            let held = kind == .segments ? current.segments : current.messages
            if held == nil && mayFetch() {
                emitError(PushError(code: .iamFetchFailed, message: "In-app \(kind) file: \(reason)"))
            }
            scheduleRetry(kind)
        }
        snapshot = next
        // A fresher fetchedAt also matters to eligibility (72 h), so the engine always hears.
        if contentChanged || next != current { onSnapshot?(snapshot) }
        if rerun.remove(kind) != nil { refresh([kind], "requested again while running") }
    }

    private func scheduleRetry(_ kind: Kind) {
        guard retriesThisSession < Self.retryDelaysMs.count else {
            AppPushService.log("IAM: \(kind) retries used up for this session — next try on a later check.", level: .debug)
            return
        }
        let delay = Self.retryDelaysMs[retriesThisSession]
        retriesThisSession += 1
        let generation = retryGeneration
        AppPushService.log("IAM: retrying \(kind) in \(delay)ms.", level: .debug)
        _ = schedule(delay) { [weak self] in
            guard let self, generation == self.retryGeneration else { return }
            self.refresh([kind], "retry")
        }
    }

    private func loadSavedMessages(_ language: String) -> (String?, IamCachedCdnFile?) {
        guard let store = fileStore else { return (nil, nil) }
        for lang in IamCdnResource.languageCandidates(language) {
            if let file = store.load(.messages(language: lang)) { return (lang, file) }
        }
        return (nil, nil)
    }

    /// Tests only.
    func resetForTests() {
        snapshot = IamSnapshot()
        started = false
        running.removeAll()
        rerun.removeAll()
        retriesThisSession = 0
        retryGeneration += 1
        foregroundsSeen = 0
        onSnapshot = nil
        fetcher = nil
        fileStore = nil
        configStore = nil
    }
}

private extension IamSnapshot {
    mutating func set(_ kind: IamController.Kind, _ file: IamCachedCdnFile, _ language: String?) {
        switch kind {
        case .segments: segments = file
        case .messages:
            messages = file
            messagesLanguage = language
        }
    }
}

// MARK: - Previews

/// Test previews (master §8.11, item 10): the console's "Send test" push carries
/// `aoa_iam_preview_id`; the SDK takes it before any host listener, fetches the message (S6)
/// and shows it at once, ignoring triggers, frequency, audience, schedule and `paused`, with no
/// events. In the background it is held for 10 minutes and shown on the next foreground.
///
/// Fallback for a dropped push: on a test device, a foreground (at most every 2 minutes) asks
/// for the subscription's pending previews. Each preview id is handled once.
@MainActor
final class IamPreviews {

    static let previewKey = "aoa_iam_preview_id"
    static let holdMs = 10 * 60 * 1000
    static let pendingCheckIntervalMs = 2 * 60 * 1000
    private static let maxHandled = 100
    private static let previewId = try! NSRegularExpression(pattern: "^[A-Za-z0-9_-]{1,128}$")

    typealias Getter = @MainActor (_ path: String, _ done: @escaping @MainActor (IamApiResult) -> Void) -> Void

    private let show: (IamMessage) -> Void
    private let isForeground: () -> Bool
    private let clock: () -> Int
    private let get: Getter
    private let subscriptionId: () -> String?
    private let isTestDevice: () -> Bool

    private var held: (message: IamMessage, receivedAt: Int)?
    private var handled: [String] = []
    private var pendingCheckInFlight = false
    private var lastPendingCheckMs = 0

    init(show: @escaping (IamMessage) -> Void,
         isForeground: @escaping () -> Bool,
         clock: @escaping () -> Int = iamWallClockMs,
         get: @escaping Getter = { path, done in IamApi.send(method: "GET", path: path, completion: done) },
         subscriptionId: @escaping () -> String? = { nil },
         isTestDevice: @escaping () -> Bool = { false }) {
        self.show = show
        self.isForeground = isForeground
        self.clock = clock
        self.get = get
        self.subscriptionId = subscriptionId
        self.isTestDevice = isTestDevice
    }

    static func isValidId(_ id: String) -> Bool {
        previewId.firstMatch(in: id, range: NSRange(id.startIndex..., in: id)) != nil
    }

    /// The preview id in a push payload, if it is a preview push.
    static func previewId(in userInfo: [AnyHashable: Any]) -> String? {
        if let s = userInfo[previewKey] as? String, !s.trimmingCharacters(in: .whitespaces).isEmpty { return s }
        if let custom = userInfo["custom"] as? [String: Any], let s = custom[previewKey] as? String, !s.isEmpty { return s }
        if let data = userInfo["data"] as? [String: Any], let s = data[previewKey] as? String, !s.isEmpty { return s }
        return nil
    }

    /// True = the push was a preview and is consumed: no banner, no push listeners.
    func handlePush(_ userInfo: [AnyHashable: Any]) -> Bool {
        guard let id = Self.previewId(in: userInfo) else { return false }
        guard Self.isValidId(id) else {
            AppPushService.log("IAM: preview push with a malformed id ignored.", level: .warn)
            return true
        }
        AppPushService.log("IAM: test preview \(id) received — fetching.", level: .info)
        fetch(id)
        return true
    }

    func checkPending() {
        guard isTestDevice(), let subscription = subscriptionId(), !subscription.isEmpty, !pendingCheckInFlight else { return }
        let now = clock()
        if lastPendingCheckMs != 0 && now - lastPendingCheckMs < Self.pendingCheckIntervalMs { return }
        lastPendingCheckMs = now
        pendingCheckInFlight = true
        get("subscriptions/\(subscription)/in-app-messages/previews") { [weak self] result in
            guard let self else { return }
            self.pendingCheckInFlight = false
            guard case .success(let body) = result else {
                if case .failure(let code, _, _, let message) = result {
                    AppPushService.log("IAM: pending previews could not be checked (\(code)) — \(message)", level: .debug)
                }
                return
            }
            for item in body?["previews"]?.array ?? [] {
                guard let id = item["preview_id"]?.string, Self.isValidId(id), !self.handled.contains(id) else { continue }
                AppPushService.log("IAM: pending test preview \(id) found — fetching.", level: .info)
                self.fetch(id)
            }
        }
    }

    private func fetch(_ id: String) {
        guard !handled.contains(id) else {
            AppPushService.log("IAM: test preview \(id) already handled — skipped.", level: .debug)
            return
        }
        handled.append(id)
        if handled.count > Self.maxHandled { handled.removeFirst() }
        get("in-app-messages/previews/\(id)") { [weak self] result in self?.onFetched(id, result) }
    }

    func onForeground() {
        guard let h = held else { return }
        held = nil
        if clock() - h.receivedAt <= Self.holdMs { show(h.message) }
        else { AppPushService.log("IAM: test preview \(h.message.id) expired while the app was in the background.", level: .info) }
    }

    private func onFetched(_ id: String, _ result: IamApiResult) {
        guard case .success(let body) = result else {
            if case .failure(let code, _, _, let message) = result {
                AppPushService.log("IAM: test preview \(id) could not be fetched (\(code)) — \(message)", level: .warn)
                // Not shown: the next pending check may fetch it again (a 404 means it expired).
                if code != 404 { handled.removeAll { $0 == id } }
            }
            return
        }
        // S6 returns the item itself; older drafts wrapped it in `in_app_message`.
        let wrapped = body?["in_app_message"]
        guard var item = (wrapped?.object != nil ? wrapped : (body?["id"] != nil ? body : nil))?.object else {
            AppPushService.log("IAM: test preview \(id) — response has no message.", level: .warn)
            return
        }
        item["is_preview"] = .bool(true)
        let parsed = IamMessageParser.parse(.object(item))
        guard var message = parsed.message else {
            AppPushService.log("IAM: test preview \(id) can't be shown — \(parsed.problems.joined(separator: "; "))", level: .warn)
            return
        }
        message.isPreview = true
        message.delivery.startAtMs = nil
        message.delivery.endAtMs = nil
        if isForeground() { show(message) } else { held = (message, clock()) }
    }
}

// MARK: - Runtime

/// Connects the display side to the push core, the controller and the public API. Main actor.
@MainActor
final class IamRuntime {

    static let shared = IamRuntime()

    // Public API state: usable before initialize(), applied once the engine exists.
    let triggers = IamTriggerStore()
    private(set) var lifecycleListeners: [InAppLifecycleListener] = []
    private(set) var clickListeners: [InAppClickListener] = []
    var urlHandler: ((InAppClickResult) -> Bool)?
    var locationPermissionHandler: ((Bool) -> Void)? {
        didSet { IamLocationPrompt.shared.onResult = locationPermissionHandler }
    }

    var paused = false {
        didSet { engine?.paused = paused }
    }

    private(set) var engine: IamDisplayEngine?
    private(set) var previews: IamPreviews?
    private(set) var events: IamEventQueue?
    private var publicEvents: IamPublicEvents?
    private var parsed: [IamMessage] = []
    private var parsedFrom: IamCachedCdnFile?
    private var appVersion = ""
    private var currentPresenter: IamPresenter?

    func addLifecycleListener(_ l: InAppLifecycleListener) {
        if !lifecycleListeners.contains(where: { $0 === l }) { lifecycleListeners.append(l) }
    }
    func removeLifecycleListener(_ l: InAppLifecycleListener) { lifecycleListeners.removeAll { $0 === l } }
    func addClickListener(_ l: InAppClickListener) {
        if !clickListeners.contains(where: { $0 === l }) { clickListeners.append(l) }
    }
    func removeClickListener(_ l: InAppClickListener) { clickListeners.removeAll { $0 === l } }

    /// From `AppPushService.initialize()`.
    func start(appId: String) {
        guard engine == nil else { return }
        appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let dir = IamStorage.directory()
        let state = IamDisplayState(dir: dir)
        let queue = IamEventQueue(dir: dir,
                                  subscriptionId: { AppPushService.subscriptionId },
                                  sessionId: { AppPushService.shared.storage.sessionId })
        events = queue
        let startCheck = appId.isEmpty ? nil : IamStartCheck(transport: IamController.shared.transport, appId: appId)
        let appVersion = self.appVersion
        let e = IamDisplayEngine(
            triggers: triggers,
            state: state,
            eligibility: IamDeviceEligibility(
                state: state,
                consent: { AppPushService.hasConsent },
                facts: {
                    IamDeviceFacts(tags: AppPushService.shared.tags,
                                   language: IamCdnResource.languageCandidates(AppPushService.shared.language).first ?? "en",
                                   appVersion: appVersion)
                },
                warn: { AppPushService.log("IAM: \($0)", level: .warn) }
            ),
            displayFactory: { [weak self] message, listener, moreQueued in
                self?.presenter(message, listener, moreQueued) ?? IamNullDisplay(message: message, listener: listener)
            },
            canPresent: { IamWindows.activeScene() != nil },
            startCheck: startCheck.map { check in
                { snapshot, done in
                    let saved = snapshot.messages
                    let lang = snapshot.messagesLanguage
                    Task { @MainActor in done(await check.run(saved: saved, language: lang)) }
                }
            },
            requestMessagesRefresh: { IamController.shared.refreshMessages("newer file at start_at") },
            warmUp: { IamWebViewPool.shared.warmUp() }
        )
        let pub = IamPublicEvents(
            lifecycle: { [weak self] in self?.lifecycleListeners ?? [] },
            clicks: { [weak self] in self?.clickListeners ?? [] },
            state: state,
            queue: queue,
            language: { IamController.shared.snapshot.messagesLanguage },
            consent: { AppPushService.hasConsent },
            sessionId: { AppPushService.shared.storage.sessionId },
            emitError: { AppPushService.emitError($0) }
        )
        publicEvents = pub
        e.events = pub
        e.paused = paused
        engine = e
        previews = IamPreviews(
            show: { [weak e] in e?.showPreview($0) },
            isForeground: { UIApplication.shared.applicationState == .active },
            subscriptionId: { AppPushService.subscriptionId },
            isTestDevice: { IamController.shared.snapshot.config.isTestDevice }
        )
        triggers.onChange = { [weak e] keys in e?.onTriggersChanged(keys) }
        let controller = IamController.shared
        controller.onSnapshot = { [weak self] snapshot in self?.publish(snapshot) }
        controller.start(appId: appId)
        publish(controller.snapshot)
        queue.flush()
        // initialize() after the app became active: this launch's session is already running.
        if UIApplication.shared.applicationState == .active && !AppsOnAirSessionManager.shared.launchSessionStarted {
            AppsOnAirSessionManager.shared.launchSessionStarted = true
            onSessionStarted()
        }
    }

    private func publish(_ snapshot: IamSnapshot) {
        if snapshot.messages != parsedFrom {
            parsed = Self.parseMessages(snapshot.messages?.json)
            parsedFrom = snapshot.messages
        }
        engine?.onSnapshot(snapshot, parsed: parsed)
    }

    static func parseMessages(_ json: IamJSON?) -> [IamMessage] {
        var out: [IamMessage] = []
        var problems: [String] = []
        for item in json?["messages"]?.array ?? [] {
            let result = IamMessageParser.parse(item)
            problems += result.problems
            if let m = result.message { out.append(m) }
        }
        if !problems.isEmpty { AppPushService.log("IAM: messages file — \(problems.joined(separator: "; "))", level: .warn) }
        for p in problems where p.contains(IamMessageParser.needsNewerBridge) {
            AppPushService.emitError(PushError(code: .iamUnsupportedMessage, message: "In-app message \(p)"))
        }
        return out
    }

    private func presenter(_ message: IamMessage, _ listener: IamPresenterListener, _ moreQueued: @escaping () -> Bool) -> IamDisplay {
        let language = IamController.shared.snapshot.messagesLanguage ?? AppPushService.shared.language
        let p = IamPresenter(message: message, listener: listener, moreQueued: moreQueued, language: language) { [weak self] presenter in
            IamSystemActionEffects(urlHandler: { self?.urlHandler }, presenterWindow: { [weak presenter] in presenter?.activeWindow })
        }
        currentPresenter = p
        return p
    }

    // MARK: Hooks

    /// A session started (launch or a foreground after 30 s): app-open messages may show once more.
    func onSessionStarted() {
        IamController.shared.onSessionStarted()
        engine?.onSessionStarted()
        events?.flush()
        previews?.onForeground()
        previews?.checkPending()
    }

    /// A foreground that continues the current session.
    func onForeground() {
        IamController.shared.onForeground()
        events?.flush()
        engine?.onForeground()
        previews?.onForeground()
        previews?.checkPending()
    }

    func onBackground() { engine?.onBackground() }

    /// A subscription or session-start response body.
    func applyConfig(_ body: [String: IamJSON], source: String) {
        IamController.shared.applyConfig(body, source: source)
    }
    func onSceneActivated() { engine?.onWindowAvailable() }
    func onSubscriptionIdChanged() { events?.flush() }

    func onConsentChanged(_ granted: Bool) {
        IamController.shared.onConsentChanged(granted)
        if !granted { engine?.onConsentWithdrawn() }
    }

    func onLanguageChanged(_ language: String) { IamController.shared.onLanguageChanged(language) }

    /// From the push paths before anything else sees the push. True = it was a preview.
    func handlePreviewPush(_ userInfo: [AnyHashable: Any]) -> Bool {
        guard IamPreviews.previewId(in: userInfo) != nil else { return false }
        guard let previews else {
            AppPushService.log("IAM: preview push before initialize() — ignored.", level: .warn)
            return true
        }
        return previews.handlePush(userInfo)
    }
}

/// Used only if the runtime is gone: reports the display as never shown.
@MainActor
private final class IamNullDisplay: IamDisplay {
    let message: IamMessage
    weak var listener: IamPresenterListener?
    init(message: IamMessage, listener: IamPresenterListener) { self.message = message; self.listener = listener }
    func show() -> Bool { listener?.onDismissed(message, reason: .system, wasDisplayed: false); return false }
    func dismiss(_ reason: InAppDismissReason) {}
}

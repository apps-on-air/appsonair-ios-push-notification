import Foundation
#if SWIFT_PACKAGE
import AppsOnAir_AppPush_Shared
#endif

// MARK: - IamApi

/// The answer to one in-app messaging backend request.
enum IamApiResult: Sendable {
    case success(IamJSON?)
    /// `retryable`: offline, a timeout or a 5xx. `retryAfterMs`: from a 429's `Retry-After`.
    case failure(code: Int, retryable: Bool, retryAfterMs: Int?, message: String)
}

/// Requests to the push backend for in-app messaging (events S2–S5, previews S6), with the
/// same headers as every other SDK request (item 9): `X-App-Id`, `X-SDK-Version`, `X-Platform`
/// and `X-Iam-Bridge-Version`.
enum IamApi {

    typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    nonisolated(unsafe) static var transport: Transport = { try await URLSession.shared.data(for: $0) }

    @MainActor
    static func request(method: String, path: String, body: IamJSON? = nil) -> URLRequest? {
        guard let url = URL(string: EnvironmentConfig.serverBaseURL + "v1/" + path) else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.httpMethod = method
        if let body {
            request.httpBody = body.jsonData
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        request.setValue(AppPushService.shared._appId, forHTTPHeaderField: "X-App-Id")
        request.setValue(AppsOnAirDeviceInfo.sdkVersion, forHTTPHeaderField: "X-SDK-Version")
        request.setValue("ios", forHTTPHeaderField: "X-Platform")
        request.setValue(AppsOnAirIamBridge.headerValue, forHTTPHeaderField: AppsOnAirIamBridge.headerName)
        return request
    }

    /// Sends and reports on the main actor.
    @MainActor
    static func send(method: String, path: String, body: IamJSON? = nil, completion: @escaping @MainActor (IamApiResult) -> Void) {
        guard let request = request(method: method, path: path, body: body) else {
            completion(.failure(code: 0, retryable: false, retryAfterMs: nil, message: "bad url"))
            return
        }
        let sent = request.httpBody.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        AppPushService.log("API: → \(method) \(request.url?.absoluteString ?? path) body=\(sent)", level: .verbose)
        let transport = self.transport
        Task {
            let result: IamApiResult
            do {
                let (data, response) = try await transport(request)
                result = interpret(data: data, response: response)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                AppPushService.log("API: ← \(method) v1/\(path) HTTP \(status) response=\(String(data: data, encoding: .utf8) ?? "")", level: .verbose)
            } catch {
                AppPushService.log("API: ← \(method) v1/\(path) failed: \(error.localizedDescription)", level: .verbose)
                result = .failure(code: 0, retryable: true, retryAfterMs: nil, message: error.localizedDescription)
            }
            await MainActor.run { completion(result) }
        }
    }

    static func interpret(data: Data, response: URLResponse) -> IamApiResult {
        let http = response as? HTTPURLResponse
        let code = http?.statusCode ?? 0
        let text = String(data: data, encoding: .utf8) ?? ""
        if (200..<300).contains(code) || code == 409 {
            return .success(data.isEmpty ? nil : IamJSON.parse(data))
        }
        var retryAfter: Int?
        if code == 429, let header = http?.value(forHTTPHeaderField: "Retry-After") {
            if let seconds = Double(header.trimmingCharacters(in: .whitespaces)) {
                retryAfter = IamNum.ms(seconds: max(0, seconds))
            } else if let date = IamCdnFetcher.parseHttpDate(header) {
                retryAfter = max(0, date - iamWallClockMs())
            }
        }
        let retryable = code == 429 || code == 408 || code >= 500 || code == 0
        return .failure(code: code, retryable: retryable, retryAfterMs: retryAfter, message: String(text.prefix(300)))
    }
}

// MARK: - Events

enum IamEventType: String, Sendable {
    case impression = "IMPRESSION", click = "CLICK", pageView = "PAGE_VIEW", dismiss = "DISMISS"

    var route: String {
        switch self {
        case .impression: return "impression"
        case .click: return "click"
        case .pageView: return "page-view"
        case .dismiss: return "dismiss"
        }
    }
}

/// One report for S2–S5 (§8.3, master §8.10). `displayId` is a UUID generated when the message
/// becomes visible (one per display, matches Android). `sessionId` is the session the event
/// happened in, stored when the event is created; when none was known yet, the one current at
/// send time is used.
struct IamEvent: Sendable, Equatable {
    let type: IamEventType
    let messageId: String
    let displayId: String
    /// Language of the loaded `inapp/{lang}.json`.
    let language: String?
    let timestampMs: Int
    var extras: [String: IamJSON] = [:]
    var sessionId: String? = nil

    static let platform = "IOS"

    /// `subscription_id, session_id, display_id, language, platform, occurred_at` plus the extras.
    func body(subscriptionId: String, currentSessionId: String?) -> IamJSON {
        var payload = extras
        payload["subscription_id"] = .string(subscriptionId)
        if let sid = sessionId ?? currentSessionId { payload["session_id"] = .string(sid) }
        payload["display_id"] = .string(displayId)
        if let language { payload["language"] = .string(language) }
        payload["platform"] = .string(Self.platform)
        // Epoch ms, like the other SDK time fields.
        payload["occurred_at"] = .int(timestampMs)
        return .object(payload)
    }

    func toJSON() -> IamJSON {
        var json: [String: IamJSON] = [
            "type": .string(type.rawValue), "message_id": .string(messageId), "display_id": .string(displayId),
            "timestamp": .int(timestampMs), "extras": .object(extras),
        ]
        json["language"] = language.map(IamJSON.string) ?? IamJSON.null
        json["session_id"] = sessionId.map(IamJSON.string) ?? IamJSON.null
        return .object(json)
    }

    static func from(_ json: IamJSON) -> IamEvent? {
        guard let type = json["type"]?.string.flatMap(IamEventType.init(rawValue:)),
              let messageId = json["message_id"]?.string,
              let ts = json["timestamp"]?.int else { return nil }
        // Accept both UUID String (current) and Int (events persisted by an older build).
        let displayId = json["display_id"]?.string ?? json["display_id"]?.int.map(String.init)
        guard let displayId else { return nil }
        return IamEvent(type: type, messageId: messageId, displayId: displayId, language: json["language"]?.string,
                        timestampMs: ts, extras: json["extras"]?.object ?? [:], sessionId: json["session_id"]?.string)
    }
}

/// In-app message events, sent one at a time from a file-backed queue (master §8.10):
///
/// - At most 500; when full, the oldest page view goes first, then the oldest event. Events older
///   than 7 days are dropped.
/// - `2xx` (a duplicate included), `400`, `404` and other final `4xx` remove the event. `429`
///   waits for `Retry-After`; `5xx` and offline back off 2 s × 2ⁿ up to 5 min, with a scheduled
///   retry.
/// - No subscription id yet: held until one exists (`flush()` when it is set).
/// - Events enqueued while one is in flight are sent after it.
/// - No consent: saved events are held, and sent only if consent is given again.
@MainActor
final class IamEventQueue {

    static let maxEvents = 500
    static let maxAgeMs = 7 * 24 * 60 * 60 * 1000
    static let baseBackoffMs = 2_000
    static let maxBackoffMs = 5 * 60 * 1000

    typealias Sender = @MainActor (_ path: String, _ body: IamJSON, _ done: @escaping @MainActor (IamApiResult) -> Void) -> Void

    private let url: URL?
    private let subscriptionId: () -> String?
    private let sessionId: () -> String?
    private let consent: () -> Bool
    private let schedule: IamScheduler
    private let clock: () -> Int
    private let send: Sender

    private var events: [IamEvent] = []
    private var loaded = false
    private var inFlight = false
    private var failures = 0
    private var waitUntil = 0
    private var retryTimer: IamCancellable?

    init(dir: URL?,
         subscriptionId: @escaping () -> String?,
         sessionId: @escaping () -> String?,
         consent: @escaping () -> Bool = { true },
         schedule: @escaping IamScheduler = iamMainScheduler,
         clock: @escaping () -> Int = iamWallClockMs,
         send: @escaping Sender = { path, body, done in IamApi.send(method: "POST", path: path, body: body, completion: done) }) {
        url = dir?.appendingPathComponent("events.json")
        self.subscriptionId = subscriptionId
        self.sessionId = sessionId
        self.consent = consent
        self.schedule = schedule
        self.clock = clock
        self.send = send
    }

    func enqueue(_ event: IamEvent) {
        load()
        events.append(event)
        trim()
        save()
        drain()
    }

    /// Foreground, a new subscription id, connectivity: try again now.
    func flush() {
        load()
        waitUntil = 0
        drain()
    }

    var pending: [IamEvent] { load(); return events }

    private func drain() {
        guard !inFlight, let event = events.first else { return }
        if clock() < waitUntil { return }
        guard consent() else {
            AppPushService.log("IAM: \(events.count) event(s) held — no consent.", level: .debug)
            return
        }
        guard let subscription = subscriptionId(), !subscription.isEmpty else {
            AppPushService.log("IAM: \(events.count) event(s) held — no subscription id yet.", level: .debug)
            return
        }
        let path = "in-app-messages/\(event.messageId)/\(event.type.route)"
        inFlight = true
        AppPushService.log("IAM: POST /\(path)", level: .debug)
        send(path, event.body(subscriptionId: subscription, currentSessionId: sessionId())) { [weak self] result in
            self?.onResult(event, result)
        }
    }

    private func onResult(_ event: IamEvent, _ result: IamApiResult) {
        inFlight = false
        switch result {
        case .success:
            failures = 0
            remove(event)
        case .failure(let code, let retryable, let retryAfterMs, _):
            if code == 429 {
                backOff(retryAfterMs)
            } else if retryable {
                backOff(nil)
            } else {
                AppPushService.log("IAM: \(event.type.rawValue) for \(event.messageId) refused (\(code)) — dropped.", level: .warn)
                failures = 0
                remove(event)
            }
        }
    }

    private func remove(_ event: IamEvent) {
        if let i = events.firstIndex(of: event) { events.remove(at: i) }
        save()
        drain()
    }

    private func backOff(_ retryAfterMs: Int?) {
        let delay: Int
        if let retryAfterMs {
            delay = min(max(0, retryAfterMs), Self.maxBackoffMs)
        } else {
            delay = min(Self.baseBackoffMs << min(failures, 20), Self.maxBackoffMs)
            failures += 1
        }
        waitUntil = clock() + delay
        AppPushService.log("IAM: events paused for \(delay)ms.", level: .debug)
        retryTimer?.cancel()
        retryTimer = schedule(delay) { [weak self] in
            self?.retryTimer = nil
            self?.drain()
        }
    }

    private func trim() {
        let cutoff = clock() - Self.maxAgeMs
        events.removeAll { $0.timestampMs < cutoff }
        while events.count > Self.maxEvents {
            if let pv = events.firstIndex(where: { $0.type == .pageView }) { events.remove(at: pv) } else { events.removeFirst() }
        }
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        guard let url, let data = try? Data(contentsOf: url) else { return }
        guard let arr = IamJSON.parse(data)?.array else {
            AppPushService.log("IAM: saved events unreadable — dropped.", level: .warn)
            return
        }
        events = arr.compactMap(IamEvent.from) + events
        trim()
    }

    private func save() {
        guard let url else { return }
        IamStorage.write(IamJSON.array(events.map { $0.toJSON() }).jsonData, to: url)
    }
}

// MARK: - Public events

/// What one display tells the outside (§8.3, §8.10): the app's lifecycle and click listeners on
/// the main thread, errors through `PushListener.onError`, and the S2–S5 events. Previews send no
/// events; nothing is recorded without consent (item 7).
@MainActor
final class IamPublicEvents: IamPresenterListener {

    private let lifecycle: () -> [InAppLifecycleListener]
    private let clicks: () -> [InAppClickListener]
    private let state: IamDisplayState
    private let queue: IamEventQueue?
    private let language: () -> String?
    private let consent: () -> Bool
    private let clock: () -> Int
    private let sessionId: () -> String?
    private let emitError: (PushError) -> Void

    /// Messages the app was told are displaying; only those get dismiss callbacks.
    private var visible = Set<String>()
    /// UUID generated when each message becomes visible; used as display_id for all events in that display.
    private var displayIds: [String: String] = [:]

    init(lifecycle: @escaping () -> [InAppLifecycleListener],
         clicks: @escaping () -> [InAppClickListener],
         state: IamDisplayState,
         queue: IamEventQueue?,
         language: @escaping () -> String?,
         consent: @escaping () -> Bool,
         clock: @escaping () -> Int = iamWallClockMs,
         sessionId: @escaping () -> String?,
         emitError: @escaping (PushError) -> Void) {
        self.lifecycle = lifecycle
        self.clicks = clicks
        self.state = state
        self.queue = queue
        self.language = language
        self.consent = consent
        self.clock = clock
        self.sessionId = sessionId
        self.emitError = emitError
    }

    func onWillDisplay(_ message: IamMessage) -> Bool {
        visible.insert(message.id)
        let event = InAppWillDisplayEvent(messageId: message.id)
        lifecycle().forEach { $0.iamWillDisplay(event: event) }
        return !event.isPreventDefault
    }

    func onPrevented(_ message: IamMessage) {
        visible.remove(message.id)
        AppPushService.log("IAM: display of \(message.id) prevented by the app — skipped for this session.", level: .debug)
    }

    func onDisplayed(_ message: IamMessage, timeToVisibleMs: Int?) {
        displayIds[message.id] = UUID().uuidString
        let event = InAppDisplayEvent(messageId: message.id)
        lifecycle().forEach { $0.iamDidDisplay(event: event) }
        var extras: [String: IamJSON] = ["renderer": .string("html")]
        if let ttv = timeToVisibleMs { extras["ttv_ms"] = .int(ttv) }
        record(message, .impression, extras)
    }

    func onClickRecorded(_ message: IamMessage, _ result: InAppClickResult) {
        if !message.isPreview && consent() { state.markClicked(message.id) }
        var extras: [String: IamJSON] = [
            "action_id": .string(result.actionId),
            "action_type": .string(result.actionType.rawValue),
        ]
        if let page = result.pageId { extras["page_id"] = .string(page) }
        record(message, .click, extras)
    }

    func onClick(_ message: IamMessage, _ result: InAppClickResult) {
        let event = InAppClickEvent(messageId: message.id, result: result)
        clicks().forEach { $0.iamDidClick(event: event) }
    }

    func onPageView(_ message: IamMessage, pageId: String) {
        record(message, .pageView, ["page_id": .string(pageId)])
    }

    func onWillDismiss(_ message: IamMessage, reason: InAppDismissReason) {
        guard visible.contains(message.id) else { return }
        let event = InAppWillDismissEvent(messageId: message.id, reason: reason)
        lifecycle().forEach { $0.iamWillDismiss(event: event) }
    }

    func onDismissed(_ message: IamMessage, reason: InAppDismissReason, wasDisplayed: Bool) {
        guard visible.remove(message.id) != nil else { return }
        let event = InAppDidDismissEvent(messageId: message.id, reason: reason)
        lifecycle().forEach { $0.iamDidDismiss(event: event) }
        // A tap that closed it is already reported as the click (item 3).
        if wasDisplayed && reason != .action {
            record(message, .dismiss, ["reason": .string(reason.rawValue)])
        }
        displayIds.removeValue(forKey: message.id)
    }

    func onError(_ message: IamMessage, code: PushError.Code, detail: String) {
        emitError(PushError(code: code, message: "In-app message \(message.id): \(detail)"))
    }

    private func record(_ message: IamMessage, _ type: IamEventType, _ extras: [String: IamJSON]) {
        guard !message.isPreview, consent(), let queue else { return }
        // No display id means the message was never shown in this session — skip.
        guard let displayId = displayIds[message.id] else { return }
        queue.enqueue(IamEvent(type: type, messageId: message.id, displayId: displayId, language: language(),
                               timestampMs: clock(), extras: extras, sessionId: sessionId()))
    }
}

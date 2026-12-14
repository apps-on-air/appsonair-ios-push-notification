import Foundation
import UIKit

// MARK: - InAppController
//
// Central orchestrator for In-App Messaging.
// All mutable state is protected by a serial queue; only the presenter touches the main thread.

// @unchecked Sendable: all mutable state protected by serial `queue`.
final class InAppController: @unchecked Sendable {

    nonisolated(unsafe) static let shared = InAppController()

    private let queue = DispatchQueue(label: "com.appsonair.iam", qos: .userInitiated)

    private var config: InAppSubscriptionConfig?
    private var isPaused = false
    private var isStarted = false

    private var cdn: InAppCDN?
    private var eligibility: InAppEligibility?
    private var triggers: InAppTriggers?
    private var eventQueue: InAppEventQueue?

    weak var listener: InAppListener?
    var urlHandler: ((String) -> Bool)?

    private init() {}

    // MARK: - Start

    @MainActor
    func start() {
        guard !isStarted else { return }
        isStarted = true

        let cdn        = InAppCDN()
        let eligibility = InAppEligibility()
        let triggers   = InAppTriggers()
        let eventQueue = InAppEventQueue()

        queue.async { [weak self] in
            guard let self else { return }
            self.cdn        = cdn
            self.eligibility = eligibility
            self.triggers   = triggers
            self.eventQueue = eventQueue
        }

        NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.onAppForeground()
        }

        AppPushService.log("InAppController started.", level: .debug)
    }

    // MARK: - Subscription config

    func onSubscriptionConfigReceived(_ config: InAppSubscriptionConfig) {
        queue.async { [weak self] in
            guard let self else { return }
            self.config = config
            // Propagate identifiers into event queue so it can stamp events correctly.
            self.eventQueue?.appId = config.appId
            AppPushService.log(
                "IAM config received. enabled=\(config.isEnabled) cdns=\(config.cdnDomains)",
                level: .debug
            )
            guard config.isEnabled else { return }
            self.refreshCDN()
        }
    }

    /// Call when subscriptionId or sessionId becomes available / changes.
    func onIdentifiersUpdated(subscriptionId: String?, sessionId: String?) {
        queue.async { [weak self] in
            self?.eventQueue?.subscriptionId = subscriptionId
            self?.eventQueue?.sessionId      = sessionId
        }
    }

    // MARK: - Trigger API

    func addTrigger(name: String, value: String) {
        queue.async { [weak self] in
            self?.triggers?.addTrigger(name: name, value: value)
            self?.evaluateAndDisplay()
        }
    }

    func removeTrigger(name: String) {
        queue.async { [weak self] in
            self?.triggers?.removeTrigger(name: name)
        }
    }

    func clearTriggers() {
        queue.async { [weak self] in
            self?.triggers?.clearAll()
        }
    }

    // MARK: - Pause / Resume

    var paused: Bool { queue.sync { isPaused } }

    func pause() {
        queue.async { [weak self] in
            self?.isPaused = true
            AppPushService.log("IAM paused.", level: .debug)
        }
    }

    func resume() {
        queue.async { [weak self] in
            self?.isPaused = false
            AppPushService.log("IAM resumed.", level: .debug)
            self?.evaluateAndDisplay()
        }
    }

    // MARK: - Foreground

    private func onAppForeground() {
        queue.async { [weak self] in
            guard let self, self.isStarted else { return }
            self.refreshCDN()
            self.triggers?.fireAppOpen()
            self.evaluateAndDisplay()
            self.eventQueue?.flush()   // retry any queued analytics events
        }
    }

    // MARK: - CDN + evaluation

    private func refreshCDN() {
        guard let config, !config.cdnDomains.isEmpty else { return }
        cdn?.refresh(cdnDomains: config.cdnDomains, appId: config.appId) { [weak self] changed in
            if changed { self?.evaluateAndDisplay() }
        }
    }

    private func evaluateAndDisplay() {
        guard let config, config.isEnabled, !isPaused, !consentBlocked() else { return }
        guard let cdn, let eligibility, let triggers else { return }
        guard let segments = cdn.loadSegments(), let messages = cdn.loadMessages() else { return }

        let eligible = eligibility.evaluate(messages: messages.messages, segments: segments.segments, config: config)
        let matched  = triggers.match(messages: eligible, lastShownAt: { eligibility.lastShownAt(for: $0) })
        guard !matched.isEmpty else { return }

        triggers.enqueue(messages: matched) { [weak self] message in
            self?.present(message: message)
        }
    }

    private func present(message: InAppMessage) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            InAppPresenter.shared.present(message: message, controller: self)
        }
    }

    // MARK: - Presenter callbacks

    /// Called by InAppPresenter after a message becomes visible.
    func notifyDisplay(messageId: String) {
        queue.async { [weak self] in
            guard let self else { return }
            self.eligibility?.recordDisplay(messageId: messageId)
            // Fire IMPRESSION analytics event (BE spec S2).
            self.eventQueue?.enqueue(type: .impression, messageId: messageId)
        }
    }

    /// Called by InAppPresenter after a message is dismissed.
    /// Records dismissal, fires DISMISS event, unblocks the display queue, and re-evaluates.
    func notifyDismissed(messageId: String, reason: InAppDismissReason = .closeButton) {
        queue.async { [weak self] in
            guard let self else { return }
            self.eligibility?.recordDismissal(messageId: messageId)
            // Fire DISMISS analytics event (BE spec S5).
            self.eventQueue?.enqueue(type: .dismiss, messageId: messageId, dismissReason: reason)
            self.triggers?.notifyDismissed()
            self.evaluateAndDisplay()
        }
    }

    /// Called by InAppPresenter when an action button is tapped.
    /// Fires CLICK analytics event (BE spec S3).
    func notifyClick(messageId: String, actionId: String, pageId: String? = nil) {
        queue.async { [weak self] in
            self?.eventQueue?.enqueue(type: .click, messageId: messageId,
                                      actionId: actionId, pageId: pageId)
        }
    }

    /// Called by InAppPresenter when a multi-page message navigates to a new page.
    /// Fires PAGE_VIEW analytics event (BE spec S4).
    func notifyPageView(messageId: String, pageId: String) {
        queue.async { [weak self] in
            self?.eventQueue?.enqueue(type: .pageView, messageId: messageId, pageId: pageId)
        }
    }

    /// Called when a message was never shown (preventDefault or render failure).
    /// Unblocks the display queue WITHOUT firing a DISMISS analytics event.
    func notifySkipped(messageId: String) {
        queue.async { [weak self] in
            guard let self else { return }
            self.triggers?.notifyDismissed()
            self.evaluateAndDisplay()
        }
    }

    /// Flush pending events — called on app foreground.
    func flushEvents() {
        queue.async { [weak self] in
            self?.eventQueue?.flush()
        }
    }

    // MARK: - Preview (QA test devices)

    /// Fetch and immediately display an IAM preview by ID.
    /// Bypasses all eligibility and trigger rules — only available on test devices.
    /// Called from AppPushService.InAppMessages.showPreview(previewId:).
    @MainActor
    func showPreview(previewId: String) {
        guard !previewId.isEmpty else { return }

        let urlString = EnvironmentConfig.iamPreviewBase + previewId
        guard let url = URL(string: urlString) else {
            AppPushService.log("IAM preview: invalid previewId '\(previewId)'", level: .warn)
            return
        }

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.httpMethod = "GET"
        queue.sync { request.setValue(config?.appId ?? AppPushService.shared._appId, forHTTPHeaderField: "X-App-Id") }

        AppPushService.log("IAM preview: fetching previewId=\(previewId)", level: .debug)

        URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
            guard let self else { return }
            if let error {
                AppPushService.log("IAM preview: network error — \(error.localizedDescription)", level: .warn)
                return
            }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200...299).contains(status), let data else {
                AppPushService.log("IAM preview: HTTP \(status) — no data", level: .warn)
                return
            }
            guard let message = try? JSONDecoder().decode(InAppMessage.self, from: data) else {
                AppPushService.log("IAM preview: failed to decode InAppMessage from response", level: .warn)
                return
            }
            DispatchQueue.main.async { [weak self] in
                self?.present(message: message)
            }
        }.resume()
    }

    private func consentBlocked() -> Bool {
        UserDefaults.standard.bool(forKey: "com.appsonair.push.consentRequired") &&
        !UserDefaults.standard.bool(forKey: "com.appsonair.push.consentGiven")
    }
}

// MARK: - AppPushService + IAM Integration

extension AppPushService {

    /// Parse IAM fields from the /v1/subscriptions response and forward to InAppController.
    internal static func applyIAMSubscriptionConfig(from json: [String: Any]) {
        let config = InAppSubscriptionConfig(
            isEnabled: json["isInAppMessagingEnabled"] as? Bool ?? false,
            appId: AppPushService.shared._appId,
            cdnDomains: json["cdnDomains"] as? [String] ?? [],
            subscriptionTags: json["tags"] as? [String: String] ?? [:],
            sessionCount: json["sessionCount"] as? Int ?? 0,
            sessionTotalTime: json["sessionTotalTime"] as? Int ?? 0,
            isTestDevice: json["isTestDevice"] as? Bool ?? false,
            specificPeopleMessageIds: json["specificPeopleMessageIds"] as? [String] ?? []
        )
        persistIAMConfig(config)
        log("IAM config: enabled=\(config.isEnabled) cdns=\(config.cdnDomains)", level: .debug)
        InAppController.shared.onSubscriptionConfigReceived(config)
    }

    /// Restore cached IAM config on cold launch so IAM can serve before the subscription POST returns.
    internal static func restoreIAMConfigIfAvailable() {
        let defaults = UserDefaults.standard
        guard defaults.bool(forKey: InAppStorageKeys.isIAMEnabled) else { return }

        let cdnDomains: [String]       = decode([String].self, from: defaults, key: InAppStorageKeys.cdnDomains) ?? []
        let tags: [String: String]     = decode([String: String].self, from: defaults, key: InAppStorageKeys.subscriptionTags) ?? [:]
        let specificPeople: [String]   = decode([String].self, from: defaults, key: InAppStorageKeys.specificPeopleMessageIds) ?? []

        let config = InAppSubscriptionConfig(
            isEnabled: true,
            appId: defaults.string(forKey: InAppStorageKeys.appId) ?? AppPushService.shared._appId,
            cdnDomains: cdnDomains,
            subscriptionTags: tags,
            sessionCount: defaults.integer(forKey: InAppStorageKeys.sessionCount),
            sessionTotalTime: defaults.integer(forKey: InAppStorageKeys.sessionTotalTime),
            isTestDevice: defaults.bool(forKey: InAppStorageKeys.isTestDevice),
            specificPeopleMessageIds: specificPeople
        )
        log("IAM: restored config from previous launch.", level: .debug)
        InAppController.shared.onSubscriptionConfigReceived(config)
    }

    private static func persistIAMConfig(_ config: InAppSubscriptionConfig) {
        let userDefaults = UserDefaults.standard
        userDefaults.set(config.isEnabled,        forKey: InAppStorageKeys.isIAMEnabled)
        userDefaults.set(config.appId,            forKey: InAppStorageKeys.appId)
        userDefaults.set(config.sessionCount,     forKey: InAppStorageKeys.sessionCount)
        userDefaults.set(config.sessionTotalTime, forKey: InAppStorageKeys.sessionTotalTime)
        userDefaults.set(config.isTestDevice,     forKey: InAppStorageKeys.isTestDevice)
        encode(config.cdnDomains,              to: userDefaults, key: InAppStorageKeys.cdnDomains)
        encode(config.subscriptionTags,         to: userDefaults, key: InAppStorageKeys.subscriptionTags)
        encode(config.specificPeopleMessageIds, to: userDefaults, key: InAppStorageKeys.specificPeopleMessageIds)
    }

    private static func encode<T: Encodable>(_ value: T, to defaults: UserDefaults, key: String) {
        if let data = try? JSONEncoder().encode(value) { defaults.set(data, forKey: key) }
    }

    private static func decode<T: Decodable>(_ type: T.Type, from defaults: UserDefaults, key: String) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
}

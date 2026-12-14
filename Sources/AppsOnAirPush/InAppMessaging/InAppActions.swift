import Foundation
import SafariServices
import UIKit

// MARK: - URL rules

/// URL rules for `OPEN_URL` and `DEEP_LINK` (§4.3, SDK scope §12), checked again on the device
/// even though the console and backend check on write (item 59): the scheme is lower-cased
/// before checking, URLs are at most 2048 characters, and OPEN_URL allows only https, http,
/// mailto and tel.
enum IamUrlRules {

    static let maxLength = 2048
    private static let blocked: Set<String> = ["javascript", "data", "file", "content", "intent", "about", "blob", "vbscript", "android-app"]
    private static let openUrlSchemes: Set<String> = ["https", "http", "mailto", "tel"]
    private static let schemeRegex = try! NSRegularExpression(pattern: "^[a-z][a-z0-9+.-]*$")

    enum Check: Equatable {
        case allowed(URL)
        case rejected(String)
    }

    static func check(_ type: InAppActionType, _ url: String?) -> Check {
        guard let raw = url?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return .rejected("no url") }
        if raw.count > maxLength { return .rejected("url longer than \(maxLength)") }
        if raw.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) || $0 == " " }) {
            return .rejected("url has spaces or control characters")
        }
        guard let parsed = URL(string: raw) else { return .rejected("url does not parse") }
        guard let scheme = parsed.scheme?.lowercased(),
              schemeRegex.firstMatch(in: scheme, range: NSRange(scheme.startIndex..., in: scheme)) != nil else {
            return .rejected("url has no valid scheme")
        }
        if blocked.contains(scheme) { return .rejected("scheme \"\(scheme)\" is blocked") }
        let web = scheme == "http" || scheme == "https"
        switch type {
        case .openURL:
            if !openUrlSchemes.contains(scheme) { return .rejected("scheme \"\(scheme)\" not allowed for OPEN_URL") }
            if web && (parsed.host ?? "").isEmpty { return .rejected("url has no host") }
        case .deepLink:
            if web && (parsed.host ?? "").isEmpty { return .rejected("url has no host") }
        default:
            return .rejected("\(type.rawValue) takes no url")
        }
        return .allowed(parsed)
    }
}

// MARK: - Executor

/// The message being shown, as the executor sees it. Implemented by the presenter.
@MainActor
protocol IamActionHost: AnyObject {
    /// A dismiss is running (taps are ignored).
    var isBusy: Bool { get }
    func startDismiss(_ reason: InAppDismissReason)
    func goToPage(_ pageId: String)
    func nextPage()
    /// Queue the CLICK event. Called before anything can leave the app.
    func recordClick(_ result: InAppClickResult)
    /// The app's click listeners.
    func notifyClick(_ result: InAppClickResult)
    func reportError(_ code: PushError.Code, _ message: String)
}

/// What a tap may do outside the message. `IamSystemActionEffects` in production; faked in tests.
@MainActor
protocol IamActionEffects: AnyObject {
    /// The app's URL handler. True = the app took it, the SDK opens nothing.
    func handleUrl(_ result: InAppClickResult) -> Bool
    func openInBrowser(_ url: URL)
    /// `SFSafariViewController`; false when it can't (not http/https, no window).
    func openInApp(_ url: URL) -> Bool
    /// Deep links stay in the host app: universal links only for http(s), never the browser.
    func openDeepLink(_ url: URL)
    func requestPushPermission()
    /// False when the app's Info.plist has no location purpose string.
    func requestLocationPermission(_ precision: IamLocationPrecision) -> Bool
}

/// Runs one tap (SDK scope §12, master §8.9, item 60):
///
/// 1. Ignore it while the message is dismissing, or within 500 ms of the previous tap.
/// 2. Look up the id in the message's `actions[]`; unknown → IAM_ACTION_REJECTED.
/// 3. Record the CLICK, then call the app's click listeners.
/// 4. Start the dismiss if the action closes (reason ACTION; `CLOSE` always closes).
/// 5. Run the type. A bad URL is rejected, but the message still closes if the action said so.
@MainActor
final class IamActionExecutor {

    static let tapGapMs = 500

    private let message: IamMessage
    private weak var host: IamActionHost?
    private let effects: IamActionEffects
    private let clock: () -> Int
    private var lastTapAt: Int?

    init(message: IamMessage, host: IamActionHost, effects: IamActionEffects, clock: @escaping () -> Int = iamUptimeMs) {
        self.message = message
        self.host = host
        self.effects = effects
        self.clock = clock
    }

    func onAction(_ actionId: String, pageId: String?) {
        guard let host else { return }
        let now = clock()
        if host.isBusy { return debug("tap on \(actionId) ignored — closing") }
        if let last = lastTapAt, now - last < Self.tapGapMs { return debug("tap on \(actionId) ignored — within \(Self.tapGapMs)ms of the last") }
        lastTapAt = now

        guard let action = message.actions[actionId] else {
            return reject("action \"\(actionId)\" is not in this message's actions")
        }
        let closes = action.close || action.type == .close
        let result = InAppClickResult(
            actionId: action.id,
            actionType: action.type,
            url: action.url,
            urlTarget: action.type == .openURL ? action.target : nil,
            pageId: pageId,
            customName: action.type == .custom ? action.name : nil,
            customData: action.data.mapValues(InAppRuleValue.init),
            closingMessage: closes
        )
        host.recordClick(result)
        host.notifyClick(result)
        if closes { host.startDismiss(.action) }
        run(action, result)
    }

    private func run(_ action: IamAction, _ result: InAppClickResult) {
        switch action.type {
        case .close, .custom:
            break
        case .nextPage:
            host?.nextPage()
        case .goToPage:
            let page = action.pageId ?? ""
            if !message.pages.isEmpty && !message.pages.contains(page) { reject("page \"\(page)\" is not in this message") }
            else { host?.goToPage(page) }
        case .pushPrompt:
            effects.requestPushPermission()
        case .locationPrompt:
            if !effects.requestLocationPermission(action.precision) {
                reject("location prompt: the app's Info.plist has no NSLocationWhenInUseUsageDescription")
            }
        case .openURL:
            guard let url = allowedUrl(action) else { return }
            if effects.handleUrl(result) { return }
            switch action.target {
            case .inApp: if !effects.openInApp(url) { effects.openInBrowser(url) }
            case .browser: effects.openInBrowser(url)
            }
        case .deepLink:
            guard let url = allowedUrl(action) else { return }
            if effects.handleUrl(result) { return }
            effects.openDeepLink(url)
        }
    }

    private func allowedUrl(_ action: IamAction) -> URL? {
        switch IamUrlRules.check(action.type, action.url) {
        case .allowed(let url):
            if url.scheme?.lowercased() == "http" { AppPushService.log("IAM: action \(action.id) opens a plain http url.", level: .warn) }
            return url
        case .rejected(let reason):
            reject("action \(action.id): \(reason)")
            return nil
        }
    }

    private func reject(_ reason: String) {
        AppPushService.log("IAM: action rejected — \(reason) (message \(message.id)).", level: .warn)
        host?.reportError(.iamActionRejected, reason)
    }

    private func debug(_ text: String) { AppPushService.log("IAM: \(text)", level: .debug) }
}

// MARK: - iOS effects

@MainActor
final class IamSystemActionEffects: IamActionEffects {

    private let urlHandler: () -> ((InAppClickResult) -> Bool)?
    private let presenterWindow: () -> UIWindow?

    init(urlHandler: @escaping () -> ((InAppClickResult) -> Bool)?, presenterWindow: @escaping () -> UIWindow?) {
        self.urlHandler = urlHandler
        self.presenterWindow = presenterWindow
    }

    func handleUrl(_ result: InAppClickResult) -> Bool { urlHandler()?(result) ?? false }

    func openInBrowser(_ url: URL) {
        UIApplication.shared.open(url, options: [:]) { ok in
            if !ok { AppPushService.log("IAM: no app could open \(url.scheme ?? "") url.", level: .warn) }
        }
    }

    func openInApp(_ url: URL) -> Bool {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""), let top = IamWindows.topViewController() else { return false }
        let safari = SFSafariViewController(url: url)
        top.present(safari, animated: true)
        return true
    }

    func openDeepLink(_ url: URL) {
        let web = ["http", "https"].contains(url.scheme?.lowercased() ?? "")
        // Universal links only: an https deep link never falls back to the browser.
        UIApplication.shared.open(url, options: web ? [.universalLinksOnly: true] : [:]) { ok in
            if !ok { AppPushService.log("IAM: the app has no screen for this deep link.", level: .warn) }
        }
    }

    func requestPushPermission() {
        AppPushService.Notifications.requestPermission(fallbackToSettings: true)
    }

    func requestLocationPermission(_ precision: IamLocationPrecision) -> Bool {
        IamLocationPrompt.shared.request()
    }
}

/// Asks for location permission without linking CoreLocation (item 60): `CLLocationManager` is
/// loaded at runtime, so apps that never use location don't get its symbols, and the action is
/// rejected when the purpose string is missing (asking without one crashes). The result goes to
/// the app's location permission handler (item 66). The SDK never reads a location.
@MainActor
final class IamLocationPrompt {

    static let shared = IamLocationPrompt()
    var onResult: ((Bool) -> Void)?

    private var manager: NSObject?
    private var observer: NSObjectProtocol?

    // CLAuthorizationStatus raw values.
    private enum Status: Int { case notDetermined = 0, restricted = 1, denied = 2, always = 3, whenInUse = 4 }

    func request() -> Bool {
        guard Bundle.main.object(forInfoDictionaryKey: "NSLocationWhenInUseUsageDescription") is String,
              let cls = NSClassFromString("CLLocationManager") as? NSObject.Type else { return false }
        let m = manager ?? cls.init()
        manager = m
        let status = currentStatus(m)
        guard status == .notDetermined else {
            onResult?(status == .always || status == .whenInUse)
            return true
        }
        let selector = NSSelectorFromString("requestWhenInUseAuthorization")
        guard m.responds(to: selector) else { return false }
        m.perform(selector)
        // The system alert makes the app inactive; the answer is readable once it is active again.
        observer.map(NotificationCenter.default.removeObserver)
        observer = NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                let prompt = IamLocationPrompt.shared
                guard let m = prompt.manager else { return }
                let status = prompt.currentStatus(m)
                guard status != .notDetermined else { return }
                prompt.observer.map(NotificationCenter.default.removeObserver)
                prompt.observer = nil
                prompt.onResult?(status == .always || status == .whenInUse)
            }
        }
        return true
    }

    private func currentStatus(_ m: NSObject) -> Status {
        let raw = (m.value(forKey: "authorizationStatus") as? Int)
            ?? ((NSClassFromString("CLLocationManager") as? NSObject.Type)?.value(forKey: "authorizationStatus") as? Int)
            ?? 0
        return Status(rawValue: raw) ?? .notDetermined
    }
}

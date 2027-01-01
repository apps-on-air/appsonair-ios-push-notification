import Foundation
import UIKit
import WebKit

// MARK: - IamWebView

/// A WKWebView set up to show one in-app message at a time, failing closed (§8.7):
///
/// - Non-persistent data store; no windows (`createWebViewWith` returns nil), no JS dialogs,
///   no link previews, no automatic content insets (item 46).
/// - Only the document the SDK loads may navigate the main frame; every other navigation
///   (links, forms, `location` changes, frames) is cancelled and logged at VERBOSE. A blocked URL
///   is never opened (item 43): only `actions[]` can leave the message.
/// - The page's origin is `https://iam.appsonair.invalid/` (item 44).
/// - A dead WebContent process or a failed load fails the render (item 52).
///
/// Reusable: `load` replaces the document and the session it talks to.
@MainActor
final class IamWebView: NSObject {

    let view: WKWebView
    private var session: IamRenderSession?
    /// The one main-frame load the SDK started and has not seen yet: its URL. A newer load
    /// replaces it, so a superseded load can't leave a spare permission (item 79).
    private var expectedLoad: URL?
    private var loadCount = 0
    static let blankURL = URL(string: "about:blank")!
    private(set) var isDestroyed = false

    override init() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.allowsInlineMediaPlayback = true
        // A muted video may start by itself (as on Android); sound always needs a tap.
        configuration.mediaTypesRequiringUserActionForPlayback = .audio
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.dataDetectorTypes = []
        configuration.userContentController = WKUserContentController()
        view = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        configuration.userContentController.add(IamWeakScriptHandler(target: self), name: IamBridgeScript.handlerName)
        view.navigationDelegate = self
        view.uiDelegate = self
        view.allowsLinkPreview = false
        view.allowsBackForwardNavigationGestures = false
        view.isOpaque = false
        view.backgroundColor = .clear
        view.scrollView.backgroundColor = .clear
        view.scrollView.bounces = false
        view.scrollView.contentInsetAdjustmentBehavior = .never
        if #available(iOS 16.4, *) {
            view.isInspectable = AppPushService.Debug.logLevel >= .verbose
        }
    }

    /// Loads `preparedHtml` (from `IamHtmlDocument.prepare`) for `session`.
    func load(_ preparedHtml: String, session: IamRenderSession) {
        guard !isDestroyed else { return }
        self.session = session
        // Its own URL: the late policy check of a message replaced while it was still loading
        // must not use up this one's allowed navigation, which left it to time out.
        loadCount += 1
        let url = IamHtmlDocument.baseURL.appendingPathComponent("\(loadCount)")
        expectedLoad = url
        session.start()
        view.loadHTMLString(preparedHtml, baseURL: url)
    }

    /// Loads an empty page. WebKit starts its web-content process on a view's first load, which
    /// takes seconds on a cold start: done here, the first message doesn't wait for it.
    ///
    /// Its own URL, not the message base URL: a message loaded while this page is still loading
    /// must not have its one allowed navigation used up by this page's (late) policy check. A
    /// late check for this page is then simply blocked.
    func prewarm() {
        guard !isDestroyed else { return }
        expectedLoad = Self.prewarmURL
        view.loadHTMLString(Self.prewarmDocument, baseURL: Self.prewarmURL)
    }

    static let prewarmURL = URL(string: "https://iam.appsonair.invalid/warm")!

    static let prewarmDocument = "<!doctype html><html><head><meta charset=\"utf-8\"></head><body></body></html>"

    /// Sends an envelope built by `IamBridgeProtocol` to the page.
    func send(_ envelope: String) {
        guard !isDestroyed else { return }
        view.evaluateJavaScript(IamBridgeProtocol.deliveryScript(envelope), completionHandler: nil)
    }

    /// Background / foreground / closing: tell the page (it pauses media when hidden).
    func setVisible(_ visible: Bool) { send(IamBridgeProtocol.visibility(visible)) }

    /// VoiceOver came to the message: start at its title instead of the close button.
    func focusTitle() {
        guard !isDestroyed else { return }
        view.evaluateJavaScript(IamBridgeScript.focusTitle, completionHandler: nil)
    }

    /// Calls `done` once when what the page shows now is on screen, or after `timeoutMs`. A page
    /// can report `rendered` before WebKit has drawn it, by hundreds of ms on a cold start.
    /// The 1 px snapshot is only the public way to wait for that (`afterScreenUpdates`).
    func afterPaint(timeoutMs: Int = IamWebView.paintTimeoutMs, schedule: IamScheduler = iamMainScheduler,
                    _ done: @escaping @MainActor () -> Void) {
        guard !isDestroyed else { return done() }
        var finished = false
        var timeout: IamCancellable?
        let finish: @MainActor () -> Void = {
            guard !finished else { return }
            finished = true
            timeout?.cancel()
            done()
        }
        timeout = schedule(timeoutMs, finish)
        let configuration = WKSnapshotConfiguration()
        configuration.rect = CGRect(x: 0, y: 0, width: 1, height: 1)
        configuration.snapshotWidth = 1
        configuration.afterScreenUpdates = true
        view.takeSnapshot(with: configuration) { _, _ in finish() }
    }

    static let paintTimeoutMs = 1_000

    /// Ends the current message and blanks the page, keeping the WebView for the next one.
    func reset() {
        guard !isDestroyed else { return }
        session?.end()
        session = nil
        view.removeFromSuperview()
        view.stopLoading()
        expectedLoad = Self.blankURL
        view.loadHTMLString("", baseURL: nil)
    }

    func destroy() {
        guard !isDestroyed else { return }
        isDestroyed = true
        session?.end()
        session = nil
        view.stopLoading()
        view.configuration.userContentController.removeScriptMessageHandler(forName: IamBridgeScript.handlerName)
        view.navigationDelegate = nil
        view.uiDelegate = nil
        view.removeFromSuperview()
    }

    fileprivate func received(_ body: Any) {
        guard !isDestroyed else { return }
        // The bootstrap always sends a JSON string; anything else is not ours.
        session?.onPageMessage(body as? String)
    }
}

extension IamWebView: WKNavigationDelegate {

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        let mainFrame = navigationAction.targetFrame?.isMainFrame ?? false
        if mainFrame, navigationAction.navigationType == .other, let expected = expectedLoad,
           let url = navigationAction.request.url, Self.sameDocument(url, expected) {
            expectedLoad = nil
            decisionHandler(.allow)
            return
        }
        AppPushService.log("IAM: navigation blocked.", level: .debug)
        AppPushService.log("IAM: blocked navigation to \(navigationAction.request.url?.absoluteString ?? "-")", level: .verbose)
        decisionHandler(.cancel)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        loadFailed(error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        loadFailed(error)
    }

    private func loadFailed(_ error: Error) {
        // A cancelled navigation is our own policy decision, not a load failure.
        if (error as NSError).code == NSURLErrorCancelled || (error as NSError).code == 102 { return }
        session?.fail(.loadError, detail: "main document: \(error.localizedDescription)")
    }

    /// Scheme, host and path equal. `about:` URLs are compared as text: they have no host or
    /// path, and the URL WebKit reports for `about:blank` parses its path differently from
    /// `URL(string: "about:blank")`, so a path check blocked the SDK's own blank page.
    static func sameDocument(_ a: URL, _ b: URL) -> Bool {
        let scheme = a.scheme?.lowercased()
        guard scheme == b.scheme?.lowercased() else { return false }
        if scheme == "about" { return a.absoluteString.lowercased() == b.absoluteString.lowercased() }
        return a.host?.lowercased() == b.host?.lowercased()
            && (a.path.isEmpty ? "/" : a.path) == (b.path.isEmpty ? "/" : b.path) && a.query == nil
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        AppPushService.log("IAM: WebView content process terminated.", level: .warn)
        let current = session
        session = nil
        current?.fail(.processGone, detail: "WebContent process terminated")
        destroy()
    }
}

extension IamWebView: WKUIDelegate {
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? { nil }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor () -> Void) { completionHandler() }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor (Bool) -> Void) { completionHandler(false) }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor (String?) -> Void) { completionHandler(nil) }
}

/// Breaks the WKUserContentController → handler retain cycle.
private final class IamWeakScriptHandler: NSObject, WKScriptMessageHandler {
    weak var target: IamWebView?
    init(target: IamWebView) { self.target = target }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        MainActor.assumeIsolated {
            // Only the main frame of our own document may talk to the SDK (item 79).
            let origin = message.frameInfo.securityOrigin
            guard message.frameInfo.isMainFrame, origin.protocol == "https",
                  origin.host == IamHtmlDocument.baseURL.host else { return }
            target?.received(message.body)
        }
    }
}

// MARK: - Pool (items 67, 74)

/// At most one idle WebView (master §8.6), so the first message doesn't pay for WebKit start-up:
///
/// - Warmed 1 s after it is asked for (clear of app launch) while IAM is on and no message is
///   showing or about to (a message that shows creates its own), and never while one is in use.
///   It loads an empty page so WebKit's web-content process is running before a message needs it.
/// - Kept after a message closes, so the next one reuses it instead of starting a new WebView.
/// - Dropped after 5 min idle, when the app goes to the background, and on memory warnings.
@MainActor
final class IamWebViewPool {

    static let shared = IamWebViewPool()
    static let idleTimeoutMs = 5 * 60 * 1000
    static let warmUpDelayMs = 1_000

    private var warm: IamWebView?
    private var inUse = 0
    private var pendingWarmUp: IamCancellable?
    private var idleTimer: IamCancellable?
    private var observers: [NSObjectProtocol] = []
    var schedule: IamScheduler = iamMainScheduler

    private init() {
        let center = NotificationCenter.default
        for name in [UIApplication.didReceiveMemoryWarningNotification, UIApplication.didEnterBackgroundNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { note in
                let reason = note.name == UIApplication.didEnterBackgroundNotification ? "app in background" : "memory warning"
                MainActor.assumeIsolated { IamWebViewPool.shared.trim(reason) }
            })
        }
    }

    var hasIdle: Bool { warm != nil }

    func acquire() -> IamWebView {
        inUse += 1
        idleTimer?.cancel(); idleTimer = nil
        if let w = warm, !w.isDestroyed {
            warm = nil
            return w
        }
        warm = nil
        return IamWebView()
    }

    /// Keeps `view` for the next message when `keep`, else drops it. Never kept in the
    /// background, where the pool holds nothing.
    func release(_ view: IamWebView, keep: Bool) {
        inUse = max(0, inUse - 1)
        guard keep, !view.isDestroyed, warm == nil, UIApplication.shared.applicationState != .background else {
            view.destroy()
            return
        }
        view.reset()
        park(view)
    }

    /// Creates the idle WebView and starts WebKit in it after `warmUpDelayMs`, if still nothing
    /// uses one.
    func warmUp() {
        guard warm == nil, inUse == 0, pendingWarmUp == nil else { return }
        pendingWarmUp = schedule(Self.warmUpDelayMs) { [weak self] in
            guard let self else { return }
            self.pendingWarmUp = nil
            guard self.warm == nil, self.inUse == 0, UIApplication.shared.applicationState != .background else { return }
            let view = IamWebView()
            view.prewarm()
            AppPushService.log("IAM: WebView warmed up.", level: .debug)
            self.park(view)
        }
    }

    private func park(_ view: IamWebView) {
        warm = view
        idleTimer?.cancel()
        idleTimer = schedule(Self.idleTimeoutMs) { [weak self] in
            self?.idleTimer = nil
            self?.trim("idle for 5 min")
        }
    }

    func trim(_ reason: String = "trim") {
        idleTimer?.cancel(); idleTimer = nil
        pendingWarmUp?.cancel(); pendingWarmUp = nil
        guard let w = warm else { return }
        AppPushService.log("IAM: idle WebView dropped (\(reason)).", level: .debug)
        w.destroy()
        warm = nil
    }
}

// MARK: - Renderer

/// Renders one message's HTML and reports when it can be shown (§8.6). Main actor; one per display.
@MainActor
final class IamHtmlRenderer: IamRenderListener {

    private weak var listener: IamRenderListener?
    private let pool: IamWebViewPool
    private let clock: () -> Int
    private(set) var webView: IamWebView?
    private var session: IamRenderSession?
    private var loadStartedAt = 0

    /// Load start to `rendered`, for the impression's `ttv_ms`.
    private(set) var timeToVisibleMs: Int?

    init(listener: IamRenderListener, pool: IamWebViewPool = .shared, clock: @escaping () -> Int = iamUptimeMs) {
        self.listener = listener
        self.pool = pool
        self.clock = clock
    }

    /// Starts rendering. Returns the view to attach.
    func render(html: String, env: IamRenderEnvironment, language: String, position: String, isPreview: Bool) -> WKWebView {
        let view = pool.acquire()
        webView = view
        let session = IamRenderSession(listener: self)
        self.session = session
        let initPayload = IamBridgeProtocol.initPayload(env, language: language, isPreview: isPreview,
                                                        position: position, sdkVersion: AppsOnAirDeviceInfo.sdkVersion)
        let document = IamHtmlDocument.prepare(html, bootstrap: IamBridgeScript.build(initPayload: initPayload), theme: env.theme)
        AppPushService.log("IAM: rendering message HTML (\(html.count) chars).", level: .debug)
        loadStartedAt = clock()
        view.load(document, session: session)
        return view.view
    }

    func updateInsets(_ env: IamRenderEnvironment) { webView?.send(IamBridgeProtocol.insets(env)) }
    func goToPage(_ pageId: String) { webView?.send(IamBridgeProtocol.goToPage(pageId)) }
    func nextPage() { webView?.send(IamBridgeProtocol.nextPage()) }
    func setTheme(_ theme: String) { webView?.send(IamBridgeProtocol.theme(theme)) }
    func setVisible(_ visible: Bool) { webView?.setVisible(visible) }
    func focusTitle() { webView?.focusTitle() }
    func afterPaint(_ done: @escaping @MainActor () -> Void) {
        guard let webView else { return done() }
        webView.afterPaint(done)
    }

    /// The message is closing: the page is ignored from now on. The WebView goes back to the pool
    /// for the next message: a new one costs WebKit a content process start (seconds when cold).
    func dismiss() {
        session?.end()
        session = nil
        if let w = webView { pool.release(w, keep: true) }
        webView = nil
    }

    // MARK: IamRenderListener (from the session)

    func onRendered(height: Int, pageId: String?) {
        timeToVisibleMs = clock() - loadStartedAt
        listener?.onRendered(height: height, pageId: pageId)
    }
    func onResize(height: Int) { listener?.onResize(height: height) }
    func onAction(actionId: String, pageId: String?) { listener?.onAction(actionId: actionId, pageId: pageId) }
    func onPageView(pageId: String) { listener?.onPageView(pageId: pageId) }
    func onCloseRequested() { listener?.onCloseRequested() }
    func onEscapeRequested() { listener?.onEscapeRequested() }
    func onRenderFailed(_ failure: IamRenderFailure, detail: String) {
        // Never reused after a failure: its page or process may be in any state.
        if let w = webView { pool.release(w, keep: false) }
        webView = nil
        session = nil
        listener?.onRenderFailed(failure, detail: detail)
    }
}

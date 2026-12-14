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
    /// Main-frame loads the SDK started and has not seen yet.
    private var allowedLoads = 0
    private(set) var isDestroyed = false

    override init() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = .all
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
        allowedLoads += 1
        session.start()
        view.loadHTMLString(preparedHtml, baseURL: IamHtmlDocument.baseURL)
    }

    /// Sends an envelope built by `IamBridgeProtocol` to the page.
    func send(_ envelope: String) {
        guard !isDestroyed else { return }
        view.evaluateJavaScript(IamBridgeProtocol.deliveryScript(envelope), completionHandler: nil)
    }

    /// Background / foreground / closing: tell the page (it pauses media when hidden).
    func setVisible(_ visible: Bool) { send(IamBridgeProtocol.visibility(visible)) }

    /// Ends the current message and blanks the page, keeping the WebView for the next one.
    func reset() {
        guard !isDestroyed else { return }
        session?.end()
        session = nil
        view.removeFromSuperview()
        view.stopLoading()
        allowedLoads += 1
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
        if mainFrame && navigationAction.navigationType == .other && allowedLoads > 0 {
            allowedLoads -= 1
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
            // Only the main frame of our own document may talk to the SDK.
            guard message.frameInfo.isMainFrame else { return }
            target?.received(message.body)
        }
    }
}

// MARK: - Pool (item 67)

/// One warm WebView (master §8.6): created after the first frame once a message is eligible,
/// so the first message doesn't pay for WebKit start-up, and kept between messages while more
/// are queued. Released on memory warnings.
@MainActor
final class IamWebViewPool {

    static let shared = IamWebViewPool()

    private var warm: IamWebView?
    private var warmUpScheduled = false
    private var observer: NSObjectProtocol?

    private init() {
        observer = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { IamWebViewPool.shared.trim() }
        }
    }

    func acquire() -> IamWebView {
        if let w = warm, !w.isDestroyed {
            warm = nil
            return w
        }
        warm = nil
        return IamWebView()
    }

    /// Keeps `view` for the next message when `keep`, else drops it.
    func release(_ view: IamWebView, keep: Bool) {
        guard keep, !view.isDestroyed, warm == nil else {
            view.destroy()
            return
        }
        view.reset()
        warm = view
    }

    /// Creates the warm WebView on the next run-loop turn (never during app start-up itself).
    func warmUp() {
        guard warm == nil, !warmUpScheduled else { return }
        warmUpScheduled = true
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                let pool = IamWebViewPool.shared
                pool.warmUpScheduled = false
                if pool.warm == nil { pool.warm = IamWebView() }
            }
        }
    }

    func trim() {
        warm?.destroy()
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

    /// The message is closing: the page is ignored from now on; the WebView is kept when `moreQueued`.
    func dismiss(moreQueued: Bool) {
        session?.end()
        session = nil
        if let w = webView { pool.release(w, keep: moreQueued) }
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
    func onRenderFailed(_ failure: IamRenderFailure, detail: String) {
        // Never reused after a failure: its page or process may be in any state.
        webView?.destroy()
        webView = nil
        session = nil
        listener?.onRenderFailed(failure, detail: detail)
    }
}

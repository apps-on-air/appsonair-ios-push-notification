import Foundation
import UIKit
import WebKit

// MARK: - InAppWebViewRenderer
//
// Loads an IAM message's pre-rendered HTML into a WKWebView and injects the
// JavaScript bridge (window.AppsOnAirIam). The WebView uses a non-persistent
// data store so no cookies or storage persist between messages.
//
// Display flow:
//   1. load(message:) — load HTML off-screen
//   2. Bridge fires "rendered" → delegate.rendererDidRender(_:) → caller shows the view
//   3. 5 s timeout fires rendererDidFail if "rendered" never arrives
//
// Warm-up: after the first message renders, a blank about:blank page is loaded
// to keep the WebView process alive and reduce cold TTV for subsequent messages.

// MARK: - InAppWebViewRendererDelegate

@MainActor
protocol InAppWebViewRendererDelegate: AnyObject {
    /// HTML finished rendering and the WebView is ready to be shown.
    func rendererDidRender(_ renderer: InAppWebViewRenderer)
    /// User tapped an action inside the message.
    func renderer(_ renderer: InAppWebViewRenderer, didClickAction actionId: String, url: String?)
    /// Message requested dismissal via the JS bridge.
    func renderer(_ renderer: InAppWebViewRenderer, didDismissWithReason reason: InAppDismissReason)
    /// A link navigation occurred; return true if the SDK should handle it, false to let the host app decide.
    func renderer(_ renderer: InAppWebViewRenderer, didNavigateTo url: String) -> Bool
    /// Render timeout or bridge error.
    func renderer(_ renderer: InAppWebViewRenderer, didFailWithError error: InAppError)
}

// MARK: - InAppWebViewRenderer

@MainActor
final class InAppWebViewRenderer: NSObject {

    weak var delegate: InAppWebViewRendererDelegate?
    private(set) var webView: WKWebView?
    private var message: InAppMessage?
    private var renderTimeoutItem: DispatchWorkItem?
    private var isDismissed = false

    // Rate limiting: reject messages arriving faster than 50/s (spec §5.3)
    private var bridgeMessageCount = 0
    private var bridgeRateWindowStart = Date()

    // MARK: - Public API

    /// Load the message HTML and begin the 5 s render timeout clock.
    func load(message: InAppMessage) {
        // Tear down any previous load before starting a new one.
        destroy()
        self.message          = message
        isDismissed           = false
        bridgeMessageCount    = 0
        bridgeRateWindowStart = Date()

        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = .all

        let userContentController = WKUserContentController()
        userContentController.add(WeakScriptHandler(target: self), name: "AppsOnAirIam")
        userContentController.addUserScript(
            WKUserScript(
                source: bridgeScript(),
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true
            )
        )
        configuration.userContentController = userContentController

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate  = self
        webView.scrollView.isScrollEnabled  = true
        webView.scrollView.bounces          = false
        webView.isOpaque                    = false
        webView.backgroundColor             = .clear
        webView.scrollView.backgroundColor  = .clear
        self.webView = webView

        guard let html = message.html, !html.isEmpty else {
            delegate?.renderer(self, didFailWithError: InAppError(code: .fetchFailed, message: "Message has no HTML content"))
            return
        }
        scheduleRenderTimeout()
        webView.loadHTMLString(html, baseURL: nil)
    }

    /// Tear down the WebView and cancel any pending timeout.
    func destroy() {
        renderTimeoutItem?.cancel()
        renderTimeoutItem = nil
        isDismissed = true
        webView?.stopLoading()
        webView?.configuration.userContentController.removeAllUserScripts()
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: "AppsOnAirIam")
        webView?.removeFromSuperview()
        webView  = nil
        message  = nil
    }

    // MARK: - Render timeout

    private func scheduleRenderTimeout() {
        let timeoutItem = DispatchWorkItem { [weak self] in
            guard let self, self.webView != nil else { return }
            AppPushService.log("IAM renderer: render timeout for message \(self.message?.id ?? "-")", level: .warn)
            self.delegate?.renderer(self, didFailWithError: InAppError(code: .renderTimeout, message: "Render timeout"))
            self.destroy()
        }
        renderTimeoutItem = timeoutItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: timeoutItem)
    }

    private func cancelRenderTimeout() {
        renderTimeoutItem?.cancel()
        renderTimeoutItem = nil
    }

    // MARK: - Rate limiting

    /// Returns true if this message is within the 50/s limit.
    private func withinRateLimit() -> Bool {
        let now = Date()
        if now.timeIntervalSince(bridgeRateWindowStart) >= 1.0 {
            bridgeRateWindowStart = now
            bridgeMessageCount    = 0
        }
        bridgeMessageCount += 1
        return bridgeMessageCount <= 50
    }

    // MARK: - Init message (SDK → page)

    /// Send `init` to the page after navigation finishes so the page can
    /// read safe-area, font scale, theme, language, etc.
    private func sendInitToPage() {
        let isDark = UITraitCollection.current.userInterfaceStyle == .dark
        let isReduceMotion = UIAccessibility.isReduceMotionEnabled
        let language = Locale.current.languageCode ?? "en"
        let isRTL = UIApplication.shared.userInterfaceLayoutDirection == .rightToLeft
        let fontScale = UIFontMetrics.default.scaledValue(for: 16) / 16.0

        let payload: [String: Any] = [
            "v":              1,
            "type":           "init",
            "bridge_version": 1,
            "platform":       "ios",
            "language":       language,
            "is_preview":     false,
            "font_scale":     fontScale,
            "reduce_motion":  isReduceMotion,
            "theme":          isDark ? "dark" : "light",
            "dir":            isRTL  ? "rtl"  : "ltr",
            "features":       [String]()
        ]

        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8) else { return }

        webView?.evaluateJavaScript("window.__aoaDispatch && window.__aoaDispatch(\(json))") { _, _ in }
    }

    // MARK: - Bridge JS (injected at document-start)

    private func bridgeScript() -> String {
        let theme = UITraitCollection.current.userInterfaceStyle == .dark ? "dark" : "light"
        let csp = "default-src 'none'; img-src https: data:; style-src 'unsafe-inline' https:; font-src https: data:; script-src 'unsafe-inline'; media-src https:; connect-src 'none'; frame-src 'none'; form-action 'none'"

        return """
        (function() {
            'use strict';

            // Apply theme before page script runs (M16)
            document.documentElement.setAttribute('data-aoa-theme', '\(theme)');
            document.documentElement.style.colorScheme = '\(theme)';

            // Inject CSP meta tag if the template did not include one (§5.2)
            if (!document.querySelector('meta[http-equiv="Content-Security-Policy"]')) {
                var cspMeta = document.createElement('meta');
                cspMeta.httpEquiv = 'Content-Security-Policy';
                cspMeta.content = "\(csp)";
                document.head && document.head.appendChild(cspMeta);
            }

            var _listeners = {};
            var _dismissed = false;

            // Native → page dispatch (called by SDK via evaluateJavaScript)
            window.__aoaDispatch = function(msg) {
                if (!msg || typeof msg !== 'object') return;
                var handlers = _listeners[msg.type] || [];
                for (var i = 0; i < handlers.length; i++) {
                    try { handlers[i](msg); } catch (e) {}
                }
            };

            // Page → native
            function _post(msg) {
                try { window.webkit.messageHandlers.AppsOnAirIam.postMessage(msg); } catch (e) {}
            }

            var AppsOnAirIam = {
                rendered: function(height) {
                    if (_dismissed) return;
                    _post({ v: 1, type: 'rendered', height: height || document.body.scrollHeight });
                },
                click: function(actionId) {
                    if (_dismissed) return;
                    _post({ v: 1, type: 'click', action_id: String(actionId) });
                },
                close: function(reason) {
                    if (_dismissed) return;
                    _dismissed = true;
                    _post({ v: 1, type: 'close', reason: reason || 'closeButton' });
                },
                goToPage: function(pageId) {
                    if (_dismissed) return;
                    _post({ v: 1, type: 'goToPage', page_id: String(pageId) });
                },
                resize: function(height) {
                    _post({ v: 1, type: 'resize', height: height });
                },
                on: function(type, fn) {
                    if (!_listeners[type]) _listeners[type] = [];
                    _listeners[type].push(fn);
                }
            };

            // OneSignal alias (M6) — maps legacy API to AppsOnAirIam
            window.OneSignalIamApi = {
                trackClick:            function(id) { AppsOnAirIam.click(id); },
                close:                 function()   { AppsOnAirIam.close(); },
                openUrl:               function()   {},
                triggerPushPrompt:     function()   { AppsOnAirIam.click('__push_prompt'); },
                triggerLocationPrompt: function()   { AppsOnAirIam.click('__location_prompt'); },
                tagUser:               function()   { console.warn('AOA IAM: tagUser is not supported'); },
                addClickName:          function(id) { AppsOnAirIam.click(id); }
            };

            window.AppsOnAirIam = AppsOnAirIam;
        })();
        """
    }
}

// MARK: - WKNavigationDelegate

extension InAppWebViewRenderer: WKNavigationDelegate {

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        sendInitToPage()
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard !isDismissed else { return }
        cancelRenderTimeout()
        AppPushService.log("IAM renderer: WebView process terminated for message \(message?.id ?? "-")", level: .warn)
        delegate?.renderer(self, didFailWithError: InAppError(code: .renderTimeout, message: "WebView process terminated"))
        destroy()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        guard !isDismissed else { return }
        cancelRenderTimeout()
        delegate?.renderer(self, didFailWithError: InAppError(code: .fetchFailed, message: error.localizedDescription))
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction
    ) async -> WKNavigationActionPolicy {
        // Allow the initial HTML load (navigationType == .other with no source frame)
        if navigationAction.navigationType == .other {
            return .allow
        }
        // All other navigations (link taps, form submissions, etc.) are blocked;
        // forward the URL to the presenter so it can apply URL-handler / action routing.
        if let url = navigationAction.request.url?.absoluteString {
            _ = delegate?.renderer(self, didNavigateTo: url)
        }
        return .cancel
    }
}

// MARK: - WKScriptMessageHandler

extension InAppWebViewRenderer: WKScriptMessageHandler {

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive scriptMessage: WKScriptMessage
    ) {
        guard !isDismissed else { return }

        guard withinRateLimit() else {
            AppPushService.log("IAM bridge: rate limit exceeded (>50/s)", level: .warn)
            return
        }

        guard let body = scriptMessage.body as? [String: Any],
              let type = body["type"] as? String else { return }

        // Reject unknown bridge versions
        if let version = body["v"] as? Int, version > 1 {
            AppPushService.log("IAM bridge: unsupported version \(version)", level: .warn)
            return
        }

        // Reject oversized messages (16 KB limit per spec §5.3)
        if let data = try? JSONSerialization.data(withJSONObject: body), data.count > 16_384 {
            AppPushService.log("IAM bridge: message too large (\(data.count) bytes)", level: .warn)
            return
        }

        switch type {
        case "rendered":
            AppPushService.log("IAM bridge: rendered — message \(message?.id ?? "-")", level: .debug)
            cancelRenderTimeout()
            delegate?.rendererDidRender(self)

        case "click":
            let actionId = body["action_id"] as? String ?? ""
            let url      = body["url"] as? String
            delegate?.renderer(self, didClickAction: actionId, url: url)

        case "close":
            isDismissed = true
            let reasonStr = body["reason"] as? String ?? "closeButton"
            delegate?.renderer(self, didDismissWithReason: InAppDismissReason(bridgeReason: reasonStr))

        case "error":
            let errorMessage = body["message"] as? String ?? "Unknown bridge error"
            let fatal        = body["fatal"] as? Bool ?? false
            AppPushService.log("IAM bridge error: \(errorMessage) fatal=\(fatal)", level: .warn)
            if fatal {
                cancelRenderTimeout()
                delegate?.renderer(self, didFailWithError: InAppError(code: .renderTimeout, message: errorMessage))
            }

        case "goToPage", "resize":
            break // layout / paging handled by presenter

        default:
            AppPushService.log("IAM bridge: unknown message type '\(type)'", level: .warn)
        }
    }
}

// MARK: - WeakScriptHandler (breaks the WKWebView → handler retain cycle)

private final class WeakScriptHandler: NSObject, WKScriptMessageHandler {
    weak var target: InAppWebViewRenderer?
    init(target: InAppWebViewRenderer) { self.target = target }

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        target?.userContentController(userContentController, didReceive: message)
    }
}

// MARK: - InAppDismissReason + bridge string mapping

extension InAppDismissReason {
    /// Map the reason string sent by the page bridge to the SDK enum.
    init(bridgeReason: String) {
        switch bridgeReason {
        case "swipe":        self = .swipe
        case "backdrop":     self = .backdrop
        case "auto":         self = .auto
        case "back_button":  self = .backButton
        default:             self = .closeButton
        }
    }
}

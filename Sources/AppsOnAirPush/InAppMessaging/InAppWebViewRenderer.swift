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
    /// JS bridge sent a page_view event (multi-page message navigated to a new page).
    func rendererDidGoToPage(_ renderer: InAppWebViewRenderer, pageId: String)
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
        userContentController.add(WeakScriptHandler(target: self), name: "aoaIam")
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
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: "aoaIam")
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

        webView?.evaluateJavaScript("window.__aoaReceive && window.__aoaReceive(\(json))") { _, _ in }
    }

    // MARK: - Bridge JS (injected at document-start)

    private func bridgeScript() -> String {
        let theme = UITraitCollection.current.userInterfaceStyle == .dark ? "dark" : "light"
        let csp = "default-src 'none'; img-src https: data:; style-src 'unsafe-inline' https:; font-src https: data:; script-src 'unsafe-inline'; media-src https:; connect-src 'none'; frame-src 'none'; form-action 'none'"

        return """
        (function() {
            'use strict';

            // Apply theme before page script runs.
            document.documentElement.setAttribute('data-aoa-theme', '\(theme)');
            document.documentElement.style.colorScheme = '\(theme)';

            // Inject CSP meta tag if the template did not include one (§5.2).
            if (!document.querySelector('meta[http-equiv="Content-Security-Policy"]')) {
                var cspMeta = document.createElement('meta');
                cspMeta.httpEquiv = 'Content-Security-Policy';
                cspMeta.content = "\(csp)";
                document.head && document.head.appendChild(cspMeta);
            }

            var _listeners = {};
            var _dismissed = false;
            var _msgSeq    = 0;

            // Native → page: SDK calls window.__aoaReceive(msg) to dispatch events.
            function _receive(msg) {
                if (!msg || typeof msg !== 'object') return;
                var handlers = _listeners[msg.type] || [];
                for (var i = 0; i < handlers.length; i++) {
                    try { handlers[i](msg.payload || msg); } catch (e) {}
                }
            }
            window.__aoaReceive = _receive;

            // Page → native: post a structured {v, id, type, ts, payload} envelope.
            function _post(type, payload) {
                if (_dismissed && type !== 'close') return;
                var msg = {
                    v:       1,
                    id:      String(++_msgSeq),
                    type:    type,
                    ts:      Date.now(),
                    payload: payload || {}
                };
                try { window.webkit.messageHandlers.aoaIam.postMessage(msg); } catch (e) {}
            }

            var AppsOnAirIam = {
                rendered: function(height) {
                    _post('rendered', { height: height || document.body.scrollHeight });
                },
                // Primary action API (matches Android BridgeProtocol).
                action: function(actionId) {
                    _post('action', { action_id: String(actionId) });
                },
                // Kept for backwards compatibility.
                click: function(actionId) { AppsOnAirIam.action(actionId); },
                close: function() {
                    if (_dismissed) return;
                    _dismissed = true;
                    _post('close', {});
                },
                pageView: function(pageId) {
                    _post('page_view', { page_id: String(pageId) });
                },
                // Kept for backwards compatibility.
                goToPage: function(pageId) { AppsOnAirIam.pageView(pageId); },
                resize: function(height) {
                    _post('resize', { height: height });
                },
                on: function(type, fn) {
                    if (!_listeners[type]) _listeners[type] = [];
                    _listeners[type].push(fn);
                }
            };

            // Auto-wire data-aoa-action taps (spec §4.4).
            document.addEventListener('DOMContentLoaded', function() {
                document.addEventListener('click', function(e) {
                    var el = e.target;
                    while (el && el !== document.body) {
                        var aid = el.getAttribute && el.getAttribute('data-aoa-action');
                        if (aid) { e.preventDefault(); AppsOnAirIam.action(aid); return; }
                        el = el.parentElement;
                    }
                }, true);
            });

            // OneSignal alias (M6) — maps legacy API.
            window.OneSignalIamApi = {
                trackClick:            function(id) { AppsOnAirIam.action(id); },
                close:                 function()   { AppsOnAirIam.close(); },
                openUrl:               function()   {},
                triggerPushPrompt:     function()   { AppsOnAirIam.action('__push_prompt'); },
                triggerLocationPrompt: function()   { AppsOnAirIam.action('__location_prompt'); },
                tagUser:               function()   { console.warn('AOA IAM: tagUser is not supported'); },
                addClickName:          function(id) { AppsOnAirIam.action(id); }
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

        // Reject unknown bridge versions.
        if let version = body["v"] as? Int, version > 1 {
            AppPushService.log("IAM bridge: unsupported version \(version)", level: .warn)
            return
        }

        // Reject oversized messages (16 KB limit per spec §5.3).
        if let data = try? JSONSerialization.data(withJSONObject: body), data.count > 16_384 {
            AppPushService.log("IAM bridge: message too large (\(data.count) bytes)", level: .warn)
            return
        }

        // New envelope: payload dict holds type-specific fields.
        let payload = body["payload"] as? [String: Any] ?? [:]

        switch type {
        case "rendered":
            AppPushService.log("IAM bridge: rendered — message \(message?.id ?? "-")", level: .debug)
            cancelRenderTimeout()
            delegate?.rendererDidRender(self)

        case "action", "click":   // "click" kept for backwards compat with old templates
            let actionId = payload["action_id"] as? String
                        ?? body["action_id"]   as? String
                        ?? ""
            delegate?.renderer(self, didClickAction: actionId, url: nil)

        case "page_view", "goToPage":
            let pageId = payload["page_id"] as? String
                      ?? body["page_id"]   as? String
                      ?? ""
            delegate?.rendererDidGoToPage(self, pageId: pageId)

        case "close":
            isDismissed = true
            // Spec §4.4: only CLOSE_BUTTON is accepted as a dismiss reason from the page.
            delegate?.renderer(self, didDismissWithReason: .closeButton)

        case "error":
            let errorMessage = payload["message"] as? String
                            ?? body["message"]   as? String
                            ?? "Unknown bridge error"
            let fatal        = payload["fatal"] as? Bool ?? body["fatal"] as? Bool ?? false
            AppPushService.log("IAM bridge error: \(errorMessage) fatal=\(fatal)", level: .warn)
            if fatal {
                cancelRenderTimeout()
                delegate?.renderer(self, didFailWithError: InAppError(code: .renderTimeout, message: errorMessage))
            }

        case "resize":
            break // layout handled by container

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

import Foundation
#if SWIFT_PACKAGE
import AppsOnAir_AppPush_Shared
#endif

// MARK: - Bridge messages (page → SDK)

/// A message from the page, after the envelope checks (§5.3).
enum IamBridgeMessage: Equatable {
    /// The page is laid out: `height` in CSS px (= points). Gate to show the message.
    case rendered(height: Int, pageId: String?, pages: [String], features: [String])
    case resize(height: Int)
    /// The page names an action id; what it does comes from the message's `actions[]` (M7).
    case action(actionId: String, pageId: String?)
    case pageView(pageId: String)
    /// Only CLOSE_BUTTON comes from the page.
    case close
    /// Escape key or VoiceOver's escape gesture inside the page.
    case escape
    case error(message: String, fatal: Bool)
    case log(level: String, message: String)
}

/// What the page is told about where it is shown (`init` and `insets`). Sizes in points (= CSS px).
struct IamRenderEnvironment: Sendable, Equatable {
    var viewportWidth = 0
    var viewportHeight = 0
    var safeTop = 0, safeRight = 0, safeBottom = 0, safeLeft = 0
    var fontScale = 1.0
    var reduceMotion = false
    /// `light` or `dark`: the host view's current style.
    var theme = "light"
    /// `ltr` or `rtl`.
    var dir = "ltr"

    var viewportJSON: IamJSON { .object(["width": .int(viewportWidth), "height": .int(viewportHeight)]) }
    var safeAreaJSON: IamJSON {
        .object(["top": .int(safeTop), "right": .int(safeRight), "bottom": .int(safeBottom), "left": .int(safeLeft)])
    }
}

/// The page ↔ SDK bridge, version 1 (§5.3): envelope `{ v, id, type, ts, payload }` both ways.
/// Pure: parsing and building only, no WebView.
enum IamBridgeProtocol {

    static var version: Int { AppsOnAirIamBridge.version }
    /// Envelopes larger than this many UTF-8 bytes are dropped unread.
    static let maxMessageBytes = 16 * 1024
    /// Features this SDK offers the page in `init`.
    static let features = ["go_to_page", "visibility", "insets", "theme"]
    private static let maxHeight = 100_000
    private static let maxIdChars = 128
    private static let maxTextChars = 2_048

    enum Parsed: Equatable {
        case ok(IamBridgeMessage)
        case rejected(String)
    }

    static func parse(_ raw: String?) -> Parsed {
        guard let raw else { return .rejected("empty") }
        if raw.utf8.count > maxMessageBytes { return .rejected("larger than \(maxMessageBytes) bytes") }
        guard let env = IamJSON.parse(raw)?.object else { return .rejected("not a JSON object") }
        // `v` must be the integer 1 (not 1.0, not "1").
        guard let protocolVersion = env["v"]?.int else { return .rejected("v is not an integer") }
        if protocolVersion > version || protocolVersion < 1 { return .rejected("unsupported bridge version \(protocolVersion)") }
        guard let type = env["type"]?.string else { return .rejected("type missing") }
        let payload: [String: IamJSON]
        switch env["payload"] {
        case nil, .null?: payload = [:]
        case .object(let p)?: payload = p
        default: return .rejected("payload is not an object")
        }
        switch type {
        case "rendered":
            guard let contentHeight = height(payload) else { return .rejected("rendered without a valid height") }
            return .ok(.rendered(height: contentHeight, pageId: id(payload, "page_id"), pages: ids(payload["pages"]), features: ids(payload["features"])))
        case "resize":
            guard let contentHeight = height(payload) else { return .rejected("resize without a valid height") }
            return .ok(.resize(height: contentHeight))
        case "action":
            guard let actionId = id(payload, "action_id") else { return .rejected("action without action_id") }
            return .ok(.action(actionId: actionId, pageId: id(payload, "page_id")))
        case "page_view":
            guard let pageId = id(payload, "page_id") else { return .rejected("page_view without page_id") }
            return .ok(.pageView(pageId: pageId))
        case "close":
            return .ok(.close)
        case "escape":
            return .ok(.escape)
        case "error":
            return .ok(.error(message: text(payload, "message"), fatal: payload["fatal"]?.bool == true))
        case "log":
            let level = text(payload, "level")
            return .ok(.log(level: level.isEmpty ? "debug" : level, message: text(payload, "message")))
        default:
            return .rejected("unknown type \"\(type.prefix(32))\"")
        }
    }

    // MARK: SDK → page

    /// `init`, embedded in the bootstrap and delivered at DOMContentLoaded.
    static func initPayload(_ env: IamRenderEnvironment, language: String, isPreview: Bool, position: String, sdkVersion: String) -> IamJSON {
        .object([
            "bridge_version": .int(version),
            "platform": .string("ios"),
            "sdk_version": .string(sdkVersion),
            "language": .string(language),
            "is_preview": .bool(isPreview),
            "position": .string(position),
            "viewport": env.viewportJSON,
            "safe_area": env.safeAreaJSON,
            "font_scale": .double(env.fontScale),
            "reduce_motion": .bool(env.reduceMotion),
            "theme": .string(env.theme),
            "dir": .string(env.dir),
            "features": .array(features.map(IamJSON.string)),
        ])
    }

    static func insets(_ env: IamRenderEnvironment) -> String {
        envelope("insets", ["viewport": env.viewportJSON, "safe_area": env.safeAreaJSON])
    }
    static func goToPage(_ pageId: String) -> String { envelope("go_to_page", ["page_id": .string(pageId)]) }
    static func nextPage() -> String { envelope("go_to_page", ["next": .bool(true)]) }
    static func visibility(_ visible: Bool) -> String { envelope("visibility", ["visible": .bool(visible)]) }
    static func theme(_ theme: String) -> String { envelope("theme", ["theme": .string(theme)]) }

    nonisolated(unsafe) private static var nativeSeq = 0
    private static let seqLock = NSLock()

    static func envelope(_ type: String, _ payload: [String: IamJSON]) -> String {
        seqLock.lock()
        nativeSeq += 1
        let seq = nativeSeq
        seqLock.unlock()
        return IamJSON.object([
            "v": .int(version), "id": .string("n-\(seq)"), "type": .string(type),
            "ts": .int(iamWallClockMs()), "payload": .object(payload),
        ]).jsonString
    }

    /// The JavaScript that hands `envelope` to the page, passed as a quoted string so it can't
    /// break out of the call.
    static func deliveryScript(_ envelope: String) -> String {
        "window.AppsOnAirIam&&window.AppsOnAirIam._receive(\(IamJSON.string(envelope).jsonString))"
    }

    // MARK: helpers

    private static func height(_ payload: [String: IamJSON]) -> Int? {
        guard let heightValue = payload["height"]?.number, heightValue > 0, heightValue <= Double(maxHeight) else { return nil }
        return Int(heightValue.rounded(.up))
    }

    private static func id(_ payload: [String: IamJSON], _ key: String) -> String? {
        guard let value = payload[key]?.nonBlankString, value.count <= maxIdChars else { return nil }
        return value
    }

    private static func ids(_ raw: IamJSON?) -> [String] {
        (raw?.array ?? []).prefix(50).compactMap { element in
            guard let value = element.nonBlankString, value.count <= maxIdChars else { return nil }
            return value
        }
    }

    private static func text(_ payload: [String: IamJSON], _ key: String) -> String {
        String((payload[key]?.string ?? "").prefix(maxTextChars))
    }
}

/// At most `limit` messages in any one-second window (§5.3: 50 / s).
struct IamBridgeRateLimiter {
    let limit: Int
    private var times: [Int] = []

    init(limit: Int = 50) { self.limit = limit }

    mutating func tryAcquire(nowMs: Int) -> Bool {
        times.removeAll { nowMs - $0 >= 1000 }
        if times.count >= limit { return false }
        times.append(nowMs)
        return true
    }
}

// MARK: - Bootstrap script

/// Defines `window.AppsOnAirIam` (§5.3). Inserted as the first script in `<head>`, so it runs
/// before any page script.
///
/// - One channel: every helper sends an envelope through `webkit.messageHandlers.aoaIam`.
/// - The API object and `init` are frozen, and `window.AppsOnAirIam` is non-writable and
///   non-configurable, so page scripts can't replace the channel or the receive function (item 45).
/// - `init` is embedded here and delivered at DOMContentLoaded (item 47).
/// - `data-aoa-action` / `data-onesignal-unique-label` elements are wired to `click()`; one tap
///   sends one action even if the page's own handler also calls the API.
/// - `window.OneSignalIamApi` maps OneSignal messages onto the same channel; it resolves the
///   action id from the event target's `data-onesignal-unique-label` (item 50). URLs and data
///   passed by the page are ignored: `actions[]` decides (M7). `tagUser` is a no-op.
enum IamBridgeScript {

    static let handlerName = "aoaIam"

    static func build(initPayload: IamJSON) -> String {
        // "</" inside an inline script would end it early.
        let initJSON = initPayload.jsonString.replacingOccurrences(of: "</", with: "<\\/")
        return template.replacingOccurrences(of: "__AOA_INIT__", with: initJSON)
    }

    /// Focuses the first visible heading or, in a page without one, the first visible text or
    /// button, with no focus ring. A page that already focused something keeps its choice.
    static let focusTitle = #"""
(function () {
  var active = document.activeElement;
  if (active && active !== document.body && active !== document.documentElement) return;
  function visible(e) {
    return e.getClientRects().length > 0 && getComputedStyle(e).visibility !== 'hidden' && !e.closest('[aria-hidden="true"]');
  }
  function hasText(e) {
    if (/^(SCRIPT|STYLE)$/.test(e.tagName)) return false;
    if (e.matches('button,a[href],input,img[alt]:not([alt=""])')) return true;
    return Array.prototype.some.call(e.childNodes, function (n) { return n.nodeType === 3 && /[^\s]/.test(n.data); });
  }
  function first(selector, test) {
    return Array.prototype.filter.call(document.body.querySelectorAll(selector), function (e) { return visible(e) && test(e); })[0];
  }
  var start = first('h1,h2,h3,h4,h5,h6,[role="heading"]', function (e) { return e.textContent.trim() || e.getAttribute('aria-label'); }) ||
    first('*', hasText);
  if (!start) return;
  if (start.tabIndex < 0) {
    start.setAttribute('tabindex', '-1');
    start.style.outline = 'none';
  }
  start.focus({ preventScroll: true });
  // VoiceOver settles on the page's first element after the message opens: bring it back to the title.
  setTimeout(function () {
    if (document.activeElement !== start) return;
    start.blur();
    start.focus({ preventScroll: true });
  }, 600);
})();
"""#

    private static let template = """
(function () {
  'use strict';
  if (window.AppsOnAirIam) return;
  var handlers0 = window.webkit && window.webkit.messageHandlers;
  var nativeBridge = handlers0 && handlers0.\(handlerName);
  var INIT = __AOA_INIT__;
  var seq = 0, handlers = {}, currentPage = null;

  function send(type, payload) {
    if (!nativeBridge) return;
    try {
      nativeBridge.postMessage(JSON.stringify({ v: 1, id: 'j-' + (++seq), type: type, ts: Date.now(), payload: payload || {} }));
    } catch (e) {}
  }
  // Content height, not scrollHeight: the WebView is laid out at the card's maximum size, and
  // scrollHeight is never smaller than the viewport, so the card would never shrink to fit.
  function docHeight() {
    var d = document.documentElement, b = document.body, h = d ? d.getBoundingClientRect().height : 0;
    if (b) {
      var cs = window.getComputedStyle ? getComputedStyle(b) : null;
      var margins = cs ? (parseFloat(cs.marginTop) || 0) + (parseFloat(cs.marginBottom) || 0) : 0;
      h = Math.max(h, b.getBoundingClientRect().height + margins);
    }
    return Math.ceil(h);
  }
  function emit(type, payload) {
    var list = handlers[type];
    if (!list) return;
    for (var i = 0; i < list.length; i++) {
      try { list[i](payload); } catch (e) { send('log', { level: 'error', message: String(e && e.message || e) }); }
    }
  }
  function applyTheme(theme) {
    var h = document.documentElement;
    if (!h || (theme !== 'light' && theme !== 'dark')) return;
    h.setAttribute('data-aoa-theme', theme);
    // Only a page that handles themes itself follows dark (see IamHtmlDocument).
    var scheme = document.querySelector('meta[name="color-scheme"]');
    if (!scheme || scheme.content !== 'light') h.style.colorScheme = theme;
  }
  // The safe area as CSS variables on <html>, kept current, so a page can pad without a script:
  // right: calc(var(--aoa-safe-right) + 8px). In px; 0 outside full screen.
  function applySafeArea(sa) {
    var h = document.documentElement;
    if (!h || !sa || typeof sa !== 'object') return;
    var sides = ['top', 'right', 'bottom', 'left'];
    for (var i = 0; i < sides.length; i++) {
      var v = sa[sides[i]];
      h.style.setProperty('--aoa-safe-' + sides[i], (typeof v === 'number' && v > 0 ? v : 0) + 'px');
    }
  }
  function pauseMedia() {
    try {
      var media = document.querySelectorAll('video,audio');
      for (var i = 0; i < media.length; i++) { try { media[i].pause(); } catch (e) {} }
    } catch (e) {}
  }
  function str(v) { return typeof v === 'string' && v.length > 0 ? v : null; }

  var api = {
    bridgeVersion: 1,
    init: INIT,
    postMessage: function (envelope) {
      if (envelope && typeof envelope === 'object' && typeof envelope.type === 'string') send(envelope.type, envelope.payload);
    },
    click: function (actionId) {
      var id = str(actionId);
      if (id) send('action', { action_id: id, page_id: currentPage });
    },
    close: function () { send('close', { reason: 'CLOSE_BUTTON' }); },
    goToPage: function (pageId) {
      var id = str(pageId);
      if (id) { currentPage = id; emit('go_to_page', { page_id: id }); }
    },
    rendered: function (height, extra) {
      var p = { height: typeof height === 'number' && height > 0 ? height : docHeight() };
      if (extra && typeof extra === 'object') {
        if (str(extra.page_id)) { p.page_id = extra.page_id; currentPage = extra.page_id; }
        if (extra.pages) p.pages = extra.pages;
        if (extra.features) p.features = extra.features;
      }
      send('rendered', p);
    },
    resize: function (height) { send('resize', { height: typeof height === 'number' && height > 0 ? height : docHeight() }); },
    pageView: function (pageId) { var id = str(pageId); if (id) { currentPage = id; send('page_view', { page_id: id }); } },
    error: function (message, fatal) { send('error', { message: String(message), fatal: !!fatal }); },
    log: function (level, message) { send('log', { level: String(level), message: String(message) }); },
    on: function (type, fn) {
      if (typeof type !== 'string' || typeof fn !== 'function') return;
      (handlers[type] = handlers[type] || []).push(fn);
    },
    _receive: function (json) {
      var m;
      try { m = JSON.parse(json); } catch (e) { return; }
      if (!m || m.v !== 1 || typeof m.type !== 'string') return;
      var payload = m.payload || {};
      if (m.type === 'theme') applyTheme(payload.theme);
      if (m.type === 'insets') applySafeArea(payload.safe_area);
      if (m.type === 'go_to_page' && str(payload.page_id)) currentPage = payload.page_id;
      if (m.type === 'visibility' && payload.visible === false) pauseMedia();
      emit(m.type, payload);
    }
  };
  Object.freeze(api);
  Object.freeze(INIT);
  Object.defineProperty(window, 'AppsOnAirIam', { value: api, writable: false, configurable: false, enumerable: true });

  applyTheme(INIT.theme);
  applySafeArea(INIT.safe_area);

  function labelOf(target) {
    var el = target && target.closest ? target.closest('[data-aoa-action],[data-onesignal-unique-label]') : null;
    if (!el) return null;
    return str(el.getAttribute('data-aoa-action')) || str(el.getAttribute('data-onesignal-unique-label'));
  }
  function clickOnce(event, id) {
    if (!id) return;
    if (event) { if (event.__aoaHandled) return; try { event.__aoaHandled = true; } catch (e) {} }
    api.click(id);
  }
  // The Escape key, and VoiceOver's two-finger scrub, which WebKit gives to the page as one.
  window.addEventListener('keydown', function (event) {
    if (event.key === 'Escape' && !event.defaultPrevented) send('escape', {});
  });
  document.addEventListener('click', function (event) {
    var id = labelOf(event.target);
    if (!id) return;
    event.preventDefault();
    clickOnce(event, id);
  }, true);

  var oneSignal = {
    trackClick: function (event) { clickOnce(event, labelOf(event && (event.currentTarget || event.target))); },
    close: function () { api.close(); },
    openUrl: function (event) { oneSignal.trackClick(event); },
    triggerPushPrompt: function (event) { oneSignal.trackClick(event); },
    triggerLocationPrompt: function (event) { oneSignal.trackClick(event); },
    addClickName: function (event, name) { clickOnce(event, str(name)); },
    tagUser: function () { send('log', { level: 'warn', message: 'OneSignalIamApi.tagUser is not supported' }); }
  };
  Object.freeze(oneSignal);
  if (!window.OneSignalIamApi) {
    Object.defineProperty(window, 'OneSignalIamApi', { value: oneSignal, writable: false, configurable: false });
  }

  // A page's own viewport tag replaces the SDK's: keep it from zooming the message.
  function lockZoom() {
    var tags = document.querySelectorAll('meta[name="viewport"]'), tag = tags[tags.length - 1];
    if (tag) tag.content = tag.content.split(',').filter(function (part) {
      return part.trim() && !/^\\s*(minimum-scale|maximum-scale|user-scalable)\\s*=/i.test(part);
    }).concat('maximum-scale=1', 'user-scalable=no').join(',');
  }
  function deliverInit() { lockZoom(); emit('init', INIT); }
  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', deliverInit);
  else deliverInit();
})();
"""
}

// MARK: - HTML document

/// Turns a message's HTML into the document the WebView loads (§5.2, §8.7, item 44): the
/// SDK's CSP and `color-scheme` meta tags first in `<head>` (CSP policies combine, so ours can
/// only make the page stricter), the bridge bootstrap right after, and `data-aoa-theme` on
/// `<html>` for the first paint. Works on fragments too. Pure string work.
enum IamHtmlDocument {

    static let csp =
        "default-src 'none'; img-src https: data:; style-src 'unsafe-inline' https:; font-src https: data:; " +
        "script-src 'unsafe-inline'; media-src https:; connect-src 'none'; frame-src 'none'; form-action 'none'"

    static let viewport = "width=device-width, initial-scale=1, maximum-scale=1, user-scalable=no, viewport-fit=cover"

    /// The page's origin: a reserved `.invalid` host that can never resolve or be shared.
    static let baseURL = URL(string: "https://iam.appsonair.invalid/")!

    private static let htmlTag = try! NSRegularExpression(pattern: "<html(\\s[^>]*)?>", options: .caseInsensitive)
    private static let headTag = try! NSRegularExpression(pattern: "<head(\\s[^>]*)?>", options: .caseInsensitive)
    /// A page that mentions any of these handles light and dark itself.
    private static let themeAware = try! NSRegularExpression(pattern: "data-aoa-theme|prefers-color-scheme|color-scheme", options: .caseInsensitive)
    private static let doctype = try! NSRegularExpression(pattern: "^\\s*<!doctype[^>]*>", options: .caseInsensitive)
    private static let themeAttr = try! NSRegularExpression(pattern: "\\sdata-aoa-theme\\s*=\\s*(\"[^\"]*\"|'[^']*'|[^\\s>]+)", options: .caseInsensitive)

    static func prepare(_ html: String, bootstrap: String, theme: String) -> String {
        let safeTheme = theme == "dark" ? "dark" : "light"
        // The viewport first: without one WKWebView lays the page out 980 px wide. A page's own
        // viewport tag comes later and wins.
        // Any other page stays light: dark defaults would turn its uncoloured text white.
        let isThemeAware = themeAware.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)) != nil
        let injected = "<meta name=\"viewport\" content=\"\(viewport)\">" +
            "<meta http-equiv=\"Content-Security-Policy\" content=\"\(csp)\">" +
            "<meta name=\"color-scheme\" content=\"\(isThemeAware ? "light dark" : "light")\">" +
            "<script>\(bootstrap)</script>"
        let ns = html as NSString
        let full = NSRange(location: 0, length: ns.length)
        var doc: String
        if let head = headTag.firstMatch(in: html, range: full) {
            let end = head.range.location + head.range.length
            doc = ns.substring(to: end) + injected + ns.substring(from: end)
        } else if let tag = htmlTag.firstMatch(in: html, range: full) {
            let end = tag.range.location + tag.range.length
            doc = ns.substring(to: end) + "<head>\(injected)</head>" + ns.substring(from: end)
        } else if let dt = doctype.firstMatch(in: html, range: full) {
            let end = dt.range.location + dt.range.length
            doc = ns.substring(to: end) + "<html><head>\(injected)</head><body>" + ns.substring(from: end) + "</body></html>"
        } else {
            doc = "<!doctype html><html><head>\(injected)</head><body>\(html)</body></html>"
        }
        return withTheme(doc, safeTheme)
    }

    private static func withTheme(_ doc: String, _ theme: String) -> String {
        let ns = doc as NSString
        guard let tag = htmlTag.firstMatch(in: doc, range: NSRange(location: 0, length: ns.length)) else { return doc }
        let attrRange = tag.range(at: 1)
        var attrs = attrRange.location == NSNotFound ? "" : ns.substring(with: attrRange)
        attrs = themeAttr.stringByReplacingMatches(in: attrs, range: NSRange(location: 0, length: (attrs as NSString).length), withTemplate: "")
        return ns.replacingCharacters(in: tag.range, with: "<html\(attrs) data-aoa-theme=\"\(theme)\">")
    }
}

// MARK: - Render session

/// Why a message never became visible, or was torn down while showing.
enum IamRenderFailure: String {
    case timeout = "TIMEOUT"
    case fatalError = "FATAL_ERROR"
    case tooManyRejected = "TOO_MANY_REJECTED"
    case loadError = "LOAD_ERROR"
    case processGone = "PROCESS_GONE"

    /// RENDER_TIMEOUT for a timeout; RENDER_FAILED for everything else (item 52).
    var errorCode: PushError.Code { self == .timeout ? .iamRenderTimeout : .iamRenderFailed }
}

/// What a render session tells its owner. Main actor.
@MainActor
protocol IamRenderListener: AnyObject {
    func onRendered(height: Int, pageId: String?)
    func onResize(height: Int)
    func onAction(actionId: String, pageId: String?)
    /// First view of `pageId` in this display (the first page is reported with `rendered`).
    func onPageView(pageId: String)
    func onCloseRequested()
    func onEscapeRequested()
    func onRenderFailed(_ failure: IamRenderFailure, detail: String)
}

/// One display's bridge state (§5.3, §8.6, item 49): LOADING until `rendered`, then SHOWN, then
/// ENDED. Before `rendered` only `rendered`, `error` and `log` mean anything; a fatal error or
/// more than 3 rejected messages fail the render. A second `rendered` is a resize. Page views
/// are reported at most once per page per display (item 5). More than 50 messages a second
/// are dropped.
@MainActor
final class IamRenderSession {

    enum State { case idle, loading, shown, ended }

    static let defaultTimeoutMs = 5_000
    static let maxRejectedBeforeRendered = 3

    private(set) var state = State.idle
    private weak var listener: IamRenderListener?
    private let schedule: IamScheduler
    private let clock: () -> Int
    private let timeoutMs: Int
    private var limiter = IamBridgeRateLimiter()
    private var rejectedBeforeRendered = 0
    private var pagesSeen = Set<String>()
    private var timeout: IamCancellable?

    init(listener: IamRenderListener, schedule: @escaping IamScheduler = iamMainScheduler,
         clock: @escaping () -> Int = iamUptimeMs, timeoutMs: Int = IamRenderSession.defaultTimeoutMs) {
        self.listener = listener
        self.schedule = schedule
        self.clock = clock
        self.timeoutMs = timeoutMs
    }

    func start() {
        guard state == .idle else { return }
        state = .loading
        timeout = schedule(timeoutMs) { [weak self] in
            guard let self, self.state == .loading else { return }
            self.fail(.timeout, detail: "no rendered within \(self.timeoutMs)ms")
        }
    }

    func onPageMessage(_ raw: String?) {
        guard state == .loading || state == .shown else { return }
        guard limiter.tryAcquire(nowMs: clock()) else { return reject("more than 50 messages per second") }
        switch IamBridgeProtocol.parse(raw) {
        case .rejected(let reason): reject(reason)
        case .ok(let message): handle(message)
        }
    }

    private func handle(_ message: IamBridgeMessage) {
        if case .log(let level, let text) = message {
            AppPushService.log("IAM page [\(level)]: \(text)", level: .verbose)
            return
        }
        if state == .loading {
            switch message {
            case .rendered(let height, let pageId, _, _):
                state = .shown
                timeout?.cancel()
                if let pageId { pagesSeen.insert(pageId) }
                listener?.onRendered(height: height, pageId: pageId)
            case .error(let text, let fatal):
                if fatal { fail(.fatalError, detail: text) } else { AppPushService.log("IAM page error: \(text)", level: .debug) }
            default:
                // Not visible yet: nothing the user could have tapped.
                AppPushService.log("IAM: \(message) before rendered — ignored.", level: .debug)
            }
            return
        }
        switch message {
        case .rendered(let height, _, _, _), .resize(let height): listener?.onResize(height: height)
        case .action(let id, let page): listener?.onAction(actionId: id, pageId: page)
        case .pageView(let page): if pagesSeen.insert(page).inserted { listener?.onPageView(pageId: page) }
        case .close: listener?.onCloseRequested()
        case .escape: listener?.onEscapeRequested()
        // A fatal error after rendered is logged only (open decision 9: as Android).
        case .error(let text, _): AppPushService.log("IAM page error: \(text)", level: .debug)
        case .log: break
        }
    }

    private func reject(_ reason: String) {
        AppPushService.log("IAM: bridge message rejected — \(reason)", level: .debug)
        if state == .loading {
            rejectedBeforeRendered += 1
            if rejectedBeforeRendered > Self.maxRejectedBeforeRendered {
                fail(.tooManyRejected, detail: "more than \(Self.maxRejectedBeforeRendered) rejected messages before rendered")
            }
        }
    }

    /// External failure: load error, dead WebContent process. Reported once.
    func fail(_ failure: IamRenderFailure, detail: String) {
        guard state != .ended else { return }
        state = .ended
        timeout?.cancel()
        AppPushService.log("IAM: render failed (\(failure.rawValue)) — \(detail)", level: .warn)
        listener?.onRenderFailed(failure, detail: detail)
    }

    /// The message is being dismissed: ignore anything the page sends from now on.
    func end() {
        state = .ended
        timeout?.cancel()
    }
}

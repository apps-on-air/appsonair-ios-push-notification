import XCTest
import WebKit
@testable import AppsOnAir_AppPush

/// Real WebKit, real bootstrap: the page ↔ SDK path the unit tests fake.
@MainActor
final class IamWebKitTests: XCTestCase {

    // WebKit does not execute JavaScript on WKWebViews that are off-screen in iOS 16+.
    // A shared UIWindow keeps every test WebView in the view hierarchy so navigation
    // callbacks and JS bridge messages fire reliably in the simulator.
    private static let testWindow: UIWindow = {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 600))
        window.isHidden = false
        window.makeKeyAndVisible()
        return window
    }()

    final class Listener: IamRenderListener {
        var log: [String] = []
        var onEvent: (() -> Void)?
        func onRendered(height: Int, pageId: String?) { log.append("rendered:\(height):\(pageId ?? "-")"); onEvent?() }
        func onResize(height: Int) { log.append("resize:\(height)"); onEvent?() }
        func onAction(actionId: String, pageId: String?) { log.append("action:\(actionId):\(pageId ?? "-")"); onEvent?() }
        func onPageView(pageId: String) { log.append("page:\(pageId)"); onEvent?() }
        func onCloseRequested() { log.append("close"); onEvent?() }
        func onEscapeRequested() { log.append("escape"); onEvent?() }
        func onRenderFailed(_ failure: IamRenderFailure, detail: String) { log.append("failed:\(failure.rawValue):\(detail)"); onEvent?() }
    }

    private let page = """
    <!doctype html><html><head><style>body{margin:0}#c{height:120px}</style></head>
    <body><div id="c"><button data-aoa-action="buy">Buy</button></div>
    <script>
      AppsOnAirIam.log('info', 'script ran ' + document.readyState);
      AppsOnAirIam.on('init', function (init) {
        AppsOnAirIam.log('info', 'init h=' + document.documentElement.getBoundingClientRect().height);
        AppsOnAirIam.rendered(undefined, { page_id: 'p1' });
      });
    </script></body></html>
    """

    /// Attaches `webView` to the shared test window so WebKit executes JavaScript,
    /// then loads `html` into it. Must be called on the main actor.
    private func load(_ html: String, listener: Listener, into web: IamWebView = IamWebView(),
                      env: IamRenderEnvironment = IamRenderEnvironment(viewportWidth: 320, viewportHeight: 600)) -> (IamWebView, IamRenderSession) {
        web.view.frame = CGRect(x: 0, y: 0, width: 320, height: 600)
        Self.testWindow.addSubview(web.view)
        // A cold WebKit start in the simulator can take longer than the 5 s production limit.
        let session = IamRenderSession(listener: listener, timeoutMs: 30_000)
        let initPayload = IamBridgeProtocol.initPayload(env, language: "en",
                                                        isPreview: false, position: "MODAL", sdkVersion: "test")
        web.load(IamHtmlDocument.prepare(html, bootstrap: IamBridgeScript.build(initPayload: initPayload), theme: "light"), session: session)
        return (web, session)
    }

    /// Attaches a bare WebView to the test window so prewarm navigation fires.
    private func attachToWindow(_ web: IamWebView) {
        web.view.frame = CGRect(x: 0, y: 0, width: 320, height: 600)
        Self.testWindow.addSubview(web.view)
    }

    private func waitFor(_ listener: Listener, timeout: TimeInterval = 30, _ done: @escaping ([String]) -> Bool) {
        let exp = expectation(description: "bridge")
        var fulfilled = false
        let check = {
            if !fulfilled && done(listener.log) { fulfilled = true; exp.fulfill() }
        }
        listener.onEvent = check
        check()
        wait(for: [exp], timeout: timeout)
    }

    private func waitUntil(timeout: TimeInterval = 30, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        return condition()
    }

    /// The blank page `reset()` loads must pass the navigation check: WebKit's `about:blank` URL
    /// parses differently from `URL(string:)`, and the old path check blocked it.
    func testResetBlanksThePage() {
        let listener = Listener()
        let (web, _) = load(page, listener: listener)
        waitFor(listener) { $0.contains { $0.hasPrefix("rendered:") } }
        web.reset()
        XCTAssertTrue(waitUntil(timeout: 10) { web.view.url?.absoluteString == "about:blank" },
                      "still showing \(web.view.url?.absoluteString ?? "nil")")
    }

    /// A closed message's WebView goes back to the pool even with nothing queued: a new WebView
    /// costs WebKit a content-process start, seconds when cold.
    func testClosedMessageWebViewIsKeptForTheNext() {
        let pool = IamWebViewPool.shared
        pool.trim("test")
        let listener = Listener()
        let renderer = IamHtmlRenderer(listener: listener)
        let first = renderer.render(html: page, env: IamRenderEnvironment(viewportWidth: 320, viewportHeight: 600),
                                    language: "en", position: "MODAL", isPreview: true)
        first.frame = CGRect(x: 0, y: 0, width: 320, height: 600)
        renderer.dismiss()
        XCTAssertTrue(pool.hasIdle, "kept")
        XCTAssertTrue(pool.acquire().view === first, "the next message reuses it")
        pool.trim("test")
    }

    /// A reused WebView (blanked by reset) renders the next message.
    func testReusedViewRendersNextMessage() {
        let first = Listener()
        let (web, _) = load(page, listener: first)
        waitFor(first) { $0.contains { $0.hasPrefix("rendered:") } }
        web.reset()
        let second = Listener()
        _ = load(page, listener: second, into: web)
        waitFor(second) { $0.contains { $0.hasPrefix("rendered:") } }
        XCTAssertFalse(second.log.contains { $0.hasPrefix("failed:") }, "\(second.log)")
    }

    /// A pre-warmed WebView (pool warm-up) loads its empty page, then renders a message normally.
    func testPrewarmedViewRendersMessage() {
        let web = IamWebView()
        attachToWindow(web)
        web.prewarm()
        XCTAssertTrue(waitUntil { web.view.url == IamWebView.prewarmURL && !web.view.isLoading }, "warm page loaded")
        let listener = Listener()
        _ = load(page, listener: listener, into: web)
        waitFor(listener) { $0.contains { $0.hasPrefix("rendered:") } }
        XCTAssertFalse(listener.log.contains { $0.hasPrefix("failed:") }, "\(listener.log)")
    }

    /// A message loaded while the warm page is still loading replaces it without a failure.
    func testMessageLoadedDuringPrewarmRenders() {
        let web = IamWebView()
        attachToWindow(web)
        web.prewarm()
        let listener = Listener()
        _ = load(page, listener: listener, into: web)
        waitFor(listener) { $0.contains { $0.hasPrefix("rendered:") } }
        XCTAssertFalse(listener.log.contains { $0.hasPrefix("failed:") }, "\(listener.log)")
    }

    func testMutedVideoMayAutoplayButSoundNeedsATap() {
        let web = IamWebView()
        XCTAssertEqual(web.view.configuration.mediaTypesRequiringUserActionForPlayback, .audio)
        web.destroy()
    }

    /// Runs once, whichever of the drawing and the time limit comes first.
    func testAfterPaintRunsOnce() {
        let listener = Listener()
        let (web, _) = load(page, listener: listener)
        waitFor(listener) { $0.contains { $0.hasPrefix("rendered") } }
        var painted = 0, late = 0
        web.afterPaint(timeoutMs: 30_000) { painted += 1 }
        XCTAssertEqual(painted, 0)
        XCTAssertTrue(waitUntil { painted > 0 }, "the page was never reported as drawn")
        web.afterPaint(timeoutMs: 0) { late += 1 }
        XCTAssertTrue(waitUntil { late > 0 })
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        XCTAssertEqual([painted, late], [1, 1])
        web.destroy()
        var afterDestroy = false
        web.afterPaint { afterDestroy = true }
        XCTAssertTrue(afterDestroy)
    }

    func testFocusTitleSkipsTheCloseButton() {
        let listener = Listener()
        let html = page.replacingOccurrences(of: "<body>", with: "<body><button aria-label='Close'>x</button><h1 id='title'>Hello</h1>")
        XCTAssertNotEqual(html, page)
        let (web, _) = load(html, listener: listener)
        waitFor(listener) { $0.contains { $0.hasPrefix("rendered:") } }
        web.focusTitle()
        var focused: String?
        web.view.evaluateJavaScript("document.activeElement.id") { r, _ in focused = r as? String }
        XCTAssertTrue(waitUntil { focused != nil })
        XCTAssertEqual(focused, "title")
        web.destroy()
    }

    func testEscapeKeyReachesTheSdk() {
        let listener = Listener()
        let (web, _) = load(page, listener: listener)
        waitFor(listener) { $0.contains { $0.hasPrefix("rendered:") } }
        web.view.evaluateJavaScript("document.body.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true }))")
        waitFor(listener) { $0.contains("escape") }
        web.destroy()
    }

    func testPageCannotTurnZoomOn() {
        let listener = Listener()
        let html = page.replacingOccurrences(of: "<head>", with: "<head><meta name='viewport' content='width=device-width, maximum-scale=5, user-scalable=yes'>")
        XCTAssertNotEqual(html, page)
        let (web, _) = load(html, listener: listener)
        waitFor(listener) { $0.contains { $0.hasPrefix("rendered:") } }
        var content: String?
        web.view.evaluateJavaScript("[...document.querySelectorAll('meta[name=viewport]')].pop().content") { r, _ in content = r as? String }
        XCTAssertTrue(waitUntil { content != nil })
        XCTAssertEqual(content, "width=device-width,maximum-scale=1,user-scalable=no")
        web.destroy()
    }

    /// A message replaced while it was still loading: the next one used to be blocked and time out.
    func testMessageLoadedWhileThePreviousOneWasLoadingRenders() {
        let web = IamWebView()
        attachToWindow(web)
        let first = Listener(), second = Listener()
        _ = load(page, listener: first, into: web)
        web.reset()
        attachToWindow(web)
        _ = load(page, listener: second, into: web)
        waitFor(second) { $0.contains { $0.hasPrefix("rendered:") } }
        XCTAssertFalse(second.log.contains { $0.hasPrefix("failed:") }, "\(second.log)")
        XCTAssertEqual(first.log, [])
        web.destroy()
    }

    func testRenderedHeightIsContentNotFrame_andTapReachesSdk() {
        let listener = Listener()
        let (web, _) = load(page, listener: listener)
        waitFor(listener) { $0.contains { $0.hasPrefix("rendered:") } }
        let rendered = listener.log.first { $0.hasPrefix("rendered:") }!
        let height = Int(rendered.split(separator: ":")[1])!
        XCTAssertEqual(height, 120, "content height, not the 600 pt frame: \(listener.log)")
        XCTAssertTrue(rendered.hasSuffix(":p1"))

        web.view.evaluateJavaScript("document.querySelector('[data-aoa-action]').click()", completionHandler: nil)
        waitFor(listener) { $0.contains("action:buy:p1") }

        // A page can't navigate the WebView away (item 43): the bridge keeps working afterwards.
        web.view.evaluateJavaScript("location.href = 'https://example.com/'; setTimeout(function(){ AppsOnAirIam.close() }, 300)",
                                    completionHandler: nil)
        waitFor(listener) { $0.contains("close") }
        XCTAssertEqual(web.view.url?.host, "iam.appsonair.invalid")
        web.destroy()
    }

    func testBridgeCannotBeReplaced() {
        let listener = Listener()
        let html = """
        <!doctype html><html><head></head><body><div style="height:50px"></div><script>
          try { window.AppsOnAirIam = { rendered: function(){} }; } catch (e) {}
          try { AppsOnAirIam._receive = null; } catch (e) {}
          AppsOnAirIam.rendered();
        </script></body></html>
        """
        let (web, _) = load(html, listener: listener)
        waitFor(listener) { $0.contains { $0.hasPrefix("rendered:") } }
        // 50 px of content plus the body's default 8 px margins.
        XCTAssertEqual(listener.log.first, "rendered:66:-")
        web.destroy()
    }

    func testViewportIsDeviceWidth() {
        let listener = Listener()
        let html = """
        <!doctype html><html><head></head><body><script>
          AppsOnAirIam.log('info', 'innerWidth=' + window.innerWidth + ' ready=' + document.readyState);
          AppsOnAirIam.rendered(window.innerWidth);
        </script></body></html>
        """
        let (web, _) = load(html, listener: listener)
        waitFor(listener) { $0.contains { $0.hasPrefix("rendered:") } }
        XCTAssertEqual(listener.log.first, "rendered:320:-", "not the 980 px desktop layout")
        web.destroy()
    }

    /// The safe area reaches CSS as `--aoa-safe-*` from the first paint and follows `insets`, so a
    /// page can keep its close button clear of a side status bar (iPhone Duo, landscape) without a script.
    func testSafeAreaIsCssVariables() {
        let listener = Listener()
        let html = """
        <!doctype html><html><head></head><body><script>
          function safe() {
            var c = getComputedStyle(document.documentElement);
            return ['top', 'right', 'bottom', 'left'].map(function (k) { return c.getPropertyValue('--aoa-safe-' + k).trim(); }).join(',');
          }
          AppsOnAirIam.on('init', function () { AppsOnAirIam.rendered(); AppsOnAirIam.pageView('init=' + safe()); });
          AppsOnAirIam.on('insets', function () { AppsOnAirIam.pageView('insets=' + safe()); });
        </script></body></html>
        """
        var env = IamRenderEnvironment(viewportWidth: 320, viewportHeight: 600)
        env.safeTop = 0; env.safeRight = 84; env.safeBottom = 34; env.safeLeft = 0
        let (web, _) = load(html, listener: listener, env: env)
        waitFor(listener) { $0.contains { $0.hasPrefix("page:init=") } }
        XCTAssertTrue(listener.log.contains("page:init=0px,84px,34px,0px"), "\(listener.log)")

        env.safeTop = 47; env.safeRight = 0
        web.send(IamBridgeProtocol.insets(env))
        waitFor(listener) { $0.contains { $0.hasPrefix("page:insets=") } }
        XCTAssertTrue(listener.log.contains("page:insets=47px,0px,34px,0px"), "\(listener.log)")
        web.destroy()
    }
}

/// The real presenter: SDK window, container, WebView, reveal and dismiss. Needs a window scene.
@MainActor
final class IamPresenterRuntimeTests: XCTestCase {

    func testRealPresenterShowsCountsAndCloses() throws {
        try XCTSkipIf(IamWindows.activeScene() == nil, "no active window scene in this test host")
        let events = RecordingEvents()
        let html = """
        <!doctype html><html><head></head><body style="margin:0"><div style="height:140px">
          <button id="x" data-aoa-action="close">Close</button></div>
          <script>AppsOnAirIam.on('init', function(){ AppsOnAirIam.rendered(undefined, { page_id: 'p1' }); });</script>
        </body></html>
        """
        let m = IamMessageParser.parse(IamJSON.object([
            "id": .string("rt"), "layout": .string("MODAL"), "html": .string(html),
            "actions": .array([.object(["id": .string("close"), "type": .string("CLOSE")])]),
        ])).message!
        let presenter = IamPresenter(message: m, listener: events, language: "en") { _ in
            IamSystemActionEffects(urlHandler: { nil }, presenterWindow: { nil })
        }
        XCTAssertTrue(presenter.show())
        let shown = expectation(description: "shown")
        let poll = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in
            MainActor.assumeIsolated { if events.log.contains("did:rt") { shown.fulfill() } }
        }
        wait(for: [shown], timeout: 30)
        poll.invalidate()
        XCTAssertEqual(events.log.prefix(3), ["will:rt", "did:rt", "page:p1"])
        XCTAssertNotNil(presenter.activeWindow)
        XCTAssertEqual(presenter.activeWindow?.isUserInteractionEnabled, true)

        presenter.dismiss(.closeButton)
        let closed = expectation(description: "closed")
        let poll2 = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { _ in
            MainActor.assumeIsolated { if events.log.contains("dismissed:rt:CLOSE_BUTTON") { closed.fulfill() } }
        }
        wait(for: [closed], timeout: 5)
        poll2.invalidate()
        XCTAssertNil(presenter.activeWindow)
    }

    /// The app's willDisplay pauses IAM, which dismisses the display from inside the callback:
    /// it must not be counted as shown (item 81).
    func testDismissFromWillDisplayIsNotCounted() throws {
        try XCTSkipIf(IamWindows.activeScene() == nil, "no active window scene in this test host")
        final class DismissingEvents: IamPresenterListener {
            var log: [String] = []
            weak var presenter: IamPresenter?
            func onWillDisplay(_ m: IamMessage) -> Bool { log.append("will"); presenter?.dismiss(.paused); return true }
            func onPrevented(_ m: IamMessage) { log.append("prevented") }
            func onDisplayed(_ m: IamMessage, timeToVisibleMs: Int?) { log.append("did") }
            func onClickRecorded(_ m: IamMessage, _ r: InAppClickResult) {}
            func onClick(_ m: IamMessage, _ r: InAppClickResult) {}
            func onPageView(_ m: IamMessage, pageId: String) { log.append("page") }
            func onWillDismiss(_ m: IamMessage, reason: InAppDismissReason) {}
            func onDismissed(_ m: IamMessage, reason: InAppDismissReason, wasDisplayed: Bool) { log.append("dismissed:\(wasDisplayed)") }
            func onError(_ m: IamMessage, code: PushError.Code, detail: String) {}
        }
        let events = DismissingEvents()
        let html = """
        <!doctype html><html><head></head><body><div style="height:100px">x</div>
          <script>AppsOnAirIam.on('init', function(){ AppsOnAirIam.rendered(undefined, { page_id: 'p1' }); });</script>
        </body></html>
        """
        let m = IamMessageParser.parse(IamJSON.object(["id": .string("re"), "layout": .string("MODAL"), "html": .string(html)])).message!
        let presenter = IamPresenter(message: m, listener: events, language: "en") { _ in
            IamSystemActionEffects(urlHandler: { nil }, presenterWindow: { nil })
        }
        events.presenter = presenter
        XCTAssertTrue(presenter.show())
        let done = expectation(description: "dismissed")
        let poll = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in
            MainActor.assumeIsolated { if events.log.contains(where: { $0.hasPrefix("dismissed") }) { done.fulfill() } }
        }
        wait(for: [done], timeout: 30)
        poll.invalidate()
        XCTAssertEqual(events.log, ["will", "dismissed:false"], "never counted, no page view")
        XCTAssertNil(presenter.activeWindow)
    }
}

import XCTest
@testable import AppsOnAir_AppPush

// MARK: - Bridge protocol (items 47, 49)

final class IamBridgeProtocolTests: XCTestCase {

    private func env(_ type: String, _ payload: String = "{}", v: String = "1") -> String {
        #"{"v":\#(v),"id":"j-1","type":"\#(type)","ts":1,"payload":\#(payload)}"#
    }

    func testEnvelopeChecks() {
        XCTAssertEqual(IamBridgeProtocol.parse(env("rendered", #"{"height":120.2,"page_id":"p1"}"#)),
                       .ok(.rendered(height: 121, pageId: "p1", pages: [], features: [])))
        if case .ok = IamBridgeProtocol.parse(env("close", v: "1.0")) { XCTFail("v must be the integer 1") }
        if case .ok = IamBridgeProtocol.parse(env("close", v: "\"1\"")) { XCTFail() }
        if case .ok = IamBridgeProtocol.parse(env("close", v: "2")) { XCTFail() }
        if case .ok = IamBridgeProtocol.parse(env("click", #"{"action_id":"a"}"#)) { XCTFail("aliases dropped") }
        if case .ok = IamBridgeProtocol.parse(env("rendered", #"{"height":0}"#)) { XCTFail() }
        let big = String(repeating: "é", count: 9_000) // 18 KB in UTF-8, 9 K characters
        if case .ok = IamBridgeProtocol.parse(env("log", #"{"message":"\#(big)"}"#)) { XCTFail("16 KB in UTF-8 bytes") }
        XCTAssertEqual(IamBridgeProtocol.parse(env("action", #"{"action_id":"a","page_id":"p"}"#)), .ok(.action(actionId: "a", pageId: "p")))
    }

    func testNativeEnvelopesAndInit() {
        let text = IamBridgeProtocol.goToPage("p2")
        let json = IamJSON.parse(text)!
        XCTAssertEqual(json["v"], .int(1))
        XCTAssertEqual(json["type"]?.string, "go_to_page")
        XCTAssertEqual(json["payload"]?["page_id"]?.string, "p2")
        XCTAssertNotNil(json["id"]?.string)
        let initPayload = IamBridgeProtocol.initPayload(IamRenderEnvironment(viewportWidth: 300), language: "fr", isPreview: true,
                                                        position: "MODAL", sdkVersion: "9.9")
        for key in ["sdk_version", "position", "viewport", "safe_area", "is_preview", "features", "language", "theme"] {
            XCTAssertNotNil(initPayload[key], key)
        }
        XCTAssertTrue(IamBridgeProtocol.deliveryScript(#"x"); alert(1); ("#).contains(#""x\"); alert(1); (""#))
    }

    func testRateLimit() {
        var l = IamBridgeRateLimiter()
        for _ in 0..<50 { XCTAssertTrue(l.tryAcquire(nowMs: 0)) }
        XCTAssertFalse(l.tryAcquire(nowMs: 999))
        XCTAssertTrue(l.tryAcquire(nowMs: 1000))
    }
}

// MARK: - Script and document (items 44, 45, 50)

final class IamHtmlDocumentTests: XCTestCase {

    @MainActor
    func testOnlyTheExpectedDocumentNavigates() {
        // item 79
        XCTAssertTrue(IamWebView.sameDocument(URL(string: "https://iam.appsonair.invalid/")!, IamHtmlDocument.baseURL))
        XCTAssertFalse(IamWebView.sameDocument(URL(string: "https://iam.appsonair.invalid/x")!, IamHtmlDocument.baseURL))
        XCTAssertFalse(IamWebView.sameDocument(URL(string: "https://evil.test/")!, IamHtmlDocument.baseURL))
        XCTAssertTrue(IamWebView.sameDocument(URL(string: "about:blank")!, IamWebView.blankURL))
        XCTAssertFalse(IamWebView.sameDocument(URL(string: "about:srcdoc")!, IamWebView.blankURL))
    }

    func testCspAndBootstrapFirstInHead() {
        let doc = IamHtmlDocument.prepare("<!doctype html><html lang=\"en\" data-aoa-theme=\"x\"><head><script>page()</script></head><body></body></html>",
                                          bootstrap: "BOOT", theme: "dark")
        let csp = doc.range(of: "Content-Security-Policy")!.lowerBound
        let boot = doc.range(of: "<script>BOOT</script>")!.lowerBound
        let page = doc.range(of: "page()")!.lowerBound
        XCTAssertLessThan(csp, boot)
        XCTAssertLessThan(boot, page)
        XCTAssertTrue(doc.contains("data-aoa-theme=\"dark\""))
        XCTAssertFalse(doc.contains("data-aoa-theme=\"x\""))
        XCTAssertTrue(doc.contains("color-scheme"))
        XCTAssertTrue(IamHtmlDocument.csp.contains("connect-src 'none'"))
    }

    func testOnlyAThemeAwarePageGetsDarkDefaults() {
        let plain = IamHtmlDocument.prepare("<p style=\"background:#fff\">hi</p>", bootstrap: "B", theme: "dark")
        XCTAssertTrue(plain.contains("<meta name=\"color-scheme\" content=\"light\">"))
        let aware = IamHtmlDocument.prepare("<style>@media (Prefers-Color-Scheme: dark) {}</style>", bootstrap: "B", theme: "dark")
        XCTAssertTrue(aware.contains("<meta name=\"color-scheme\" content=\"light dark\">"))
    }

    func testFragmentWrapped() {
        let doc = IamHtmlDocument.prepare("<div>hi</div>", bootstrap: "B", theme: "light")
        XCTAssertTrue(doc.hasPrefix("<!doctype html><html data-aoa-theme=\"light\"><head><meta name=\"viewport\""))
        XCTAssertTrue(doc.contains("width=device-width"))
        XCTAssertTrue(doc.contains("<body><div>hi</div></body>"))
        XCTAssertEqual(IamHtmlDocument.baseURL.host, "iam.appsonair.invalid")
    }

    func testBootstrapFrozenAndInitEmbedded() {
        let script = IamBridgeScript.build(initPayload: .object(["language": .string("</script>")]))
        XCTAssertTrue(script.contains("writable: false, configurable: false"))
        XCTAssertTrue(script.contains("Object.freeze(api)"))
        XCTAssertTrue(script.contains("DOMContentLoaded"))
        XCTAssertTrue(script.contains("data-onesignal-unique-label"))
        XCTAssertFalse(script.contains("</script>"), "init can't close the inline script")
        XCTAssertFalse(script.contains("__AOA_INIT__"))
    }
}

// MARK: - Render session (items 5, 49, 52)

@MainActor
final class IamRenderSessionTests: XCTestCase {

    final class Listener: IamRenderListener {
        var log: [String] = []
        var failure: IamRenderFailure?
        func onRendered(height: Int, pageId: String?) { log.append("rendered:\(height)") }
        func onResize(height: Int) { log.append("resize:\(height)") }
        func onAction(actionId: String, pageId: String?) { log.append("action:\(actionId)") }
        func onPageView(pageId: String) { log.append("page:\(pageId)") }
        func onCloseRequested() { log.append("close") }
        func onEscapeRequested() { log.append("escape") }
        func onRenderFailed(_ failure: IamRenderFailure, detail: String) { self.failure = failure }
    }

    var clock: FakeScheduler!
    var listener: Listener!
    var session: IamRenderSession!

    override func setUp() async throws {
        clock = FakeScheduler()
        listener = Listener()
        session = IamRenderSession(listener: listener, schedule: clock.schedule, clock: { [unowned self] in self.clock.now })
        session.start()
    }

    private func send(_ type: String, _ payload: String = "{}") {
        session.onPageMessage(#"{"v":1,"id":"x","type":"\#(type)","ts":1,"payload":\#(payload)}"#)
    }

    func testOnlyRenderedCountsBeforeRendered() {
        send("action", #"{"action_id":"a"}"#)
        send("close")
        XCTAssertTrue(listener.log.isEmpty)
        send("rendered", #"{"height":100,"page_id":"p1"}"#)
        send("rendered", #"{"height":150}"#)
        send("page_view", #"{"page_id":"p1"}"#)
        send("page_view", #"{"page_id":"p2"}"#)
        send("page_view", #"{"page_id":"p2"}"#)
        send("action", #"{"action_id":"a"}"#)
        send("close")
        XCTAssertEqual(listener.log, ["rendered:100", "resize:150", "page:p2", "action:a", "close"])
    }

    func testTimeout() {
        clock.advance(4_999)
        XCTAssertNil(listener.failure)
        clock.advance(1)
        XCTAssertEqual(listener.failure, .timeout)
        XCTAssertEqual(listener.failure?.errorCode, .iamRenderTimeout)
    }

    func testTooManyRejectedFails() {
        for _ in 0..<3 { session.onPageMessage("nope") }
        XCTAssertNil(listener.failure)
        session.onPageMessage("nope")
        XCTAssertEqual(listener.failure, .tooManyRejected)
        XCTAssertEqual(listener.failure?.errorCode, .iamRenderFailed)
    }

    func testFatalErrorBeforeRendered() {
        send("error", #"{"message":"boom","fatal":true}"#)
        XCTAssertEqual(listener.failure, .fatalError)
    }
}

// MARK: - URL rules and actions (items 59, 60)

final class IamUrlRulesTests: XCTestCase {

    func testRules() {
        func ok(_ t: InAppActionType, _ u: String) -> Bool { if case .allowed = IamUrlRules.check(t, u) { return true }; return false }
        XCTAssertTrue(ok(.openURL, "https://x.test/a"))
        XCTAssertTrue(ok(.openURL, " mailto:a@b.test "))
        XCTAssertTrue(ok(.openURL, "tel:123"))
        XCTAssertFalse(ok(.openURL, "JavaScript:alert(1)"), "scheme lower-cased first")
        XCTAssertFalse(ok(.deepLink, "DATA:text/html,x"))
        XCTAssertFalse(ok(.openURL, "myapp://x"), "OPEN_URL is web, mail and phone only")
        XCTAssertTrue(IamUrlRules.check(.deepLink, "MyApp://x", appSchemes: ["myapp"]) == .allowed(URL(string: "MyApp://x")!))
        // item 72: deep links never open another app.
        XCTAssertFalse(ok(.deepLink, "whatsapp://send"))
        XCTAssertFalse(ok(.deepLink, "itms-apps://x"))
        XCTAssertTrue(ok(.deepLink, "https://example.test/universal"))
        XCTAssertFalse(ok(.openURL, "https:///nohost"))
        XCTAssertFalse(ok(.openURL, "https://x.test/a b"))
        XCTAssertFalse(ok(.openURL, "https://x.test/" + String(repeating: "a", count: 2048)))
    }
}

@MainActor
final class IamActionExecutorTests: XCTestCase {

    class Host: IamActionHost {
        var isBusy = false
        var log: [String] = []
        func startDismiss(_ reason: InAppDismissReason) { log.append("dismiss:\(reason.rawValue)"); isBusy = true }
        func goToPage(_ pageId: String) { log.append("go:\(pageId)") }
        func nextPage() { log.append("next") }
        func recordClick(_ result: InAppClickResult) { log.append("record:\(result.actionId)") }
        func notifyClick(_ result: InAppClickResult) { log.append("notify:\(result.actionId)") }
        func reportError(_ code: PushError.Code, _ message: String) { log.append("error:\(code)") }
    }

    final class Effects: IamActionEffects {
        var log: [String] = []
        var handled = false
        var hasPurpose = true
        var opens = true
        func handleUrl(_ result: InAppClickResult) -> Bool { log.append("handler:\(result.actionId)"); return handled }
        func openInBrowser(_ url: URL, done: @escaping @MainActor (Bool) -> Void) { log.append("browser:\(url.absoluteString)"); done(opens) }
        func openInApp(_ url: URL) -> Bool { log.append("inapp:\(url.absoluteString)"); return true }
        func openDeepLink(_ url: URL, done: @escaping @MainActor (Bool) -> Void) { log.append("deeplink:\(url.absoluteString)"); done(opens) }
        func requestPushPermission() { log.append("push") }
        func requestLocationPermission(_ precision: IamLocationPrecision) -> String? { log.append("location"); return hasPurpose ? nil : "no purpose string" }
    }

    var now = 0
    var host: Host!
    var effects: Effects!

    private func executor(_ actions: String) -> IamActionExecutor {
        host = Host()
        effects = Effects()
        let m = IamFixtures.message(extra: #""pages":[{"id":"p1"},{"id":"p2"}],"actions":\#(actions)"#)
        return IamActionExecutor(message: m, host: host, effects: effects, clock: { [unowned self] in self.now }, appSchemes: ["myapp"])
    }

    func testOrder_recordNotifyDismissRun() {
        let x = executor(#"[{"id":"a","type":"OPEN_URL","url":"https://x.test","target":"IN_APP"}]"#)
        x.onAction("a", pageId: "p2")
        XCTAssertEqual(host.log, ["record:a", "notify:a", "dismiss:ACTION"])
        XCTAssertEqual(effects.log, ["handler:a", "inapp:https://x.test"])
    }

    func testUrlHandlerTakesIt() {
        let x = executor(#"[{"id":"a","type":"DEEP_LINK","url":"myapp://p"}]"#)
        effects.handled = true
        x.onAction("a", pageId: nil)
        XCTAssertEqual(effects.log, ["handler:a"])
    }

    func testIgnoredWhileBusyOrWithin500ms() {
        let x = executor(#"[{"id":"n","type":"NEXT_PAGE"}]"#)
        x.onAction("n", pageId: nil)
        now = 499
        x.onAction("n", pageId: nil)
        now = 500
        x.onAction("n", pageId: nil)
        XCTAssertEqual(host.log.filter { $0 == "next" }.count, 2)
        host.isBusy = true
        now = 2_000
        x.onAction("n", pageId: nil)
        XCTAssertEqual(host.log.filter { $0 == "next" }.count, 2)
    }

    func testUnknownIdAndBadUrlRejected() {
        let x = executor(#"[{"id":"bad","type":"OPEN_URL","url":"javascript:alert(1)"},{"id":"g","type":"GO_TO_PAGE","page_id":"zzz"}]"#)
        x.onAction("missing", pageId: nil)
        XCTAssertEqual(host.log, ["error:iamActionRejected"])
        now = 1_000
        x.onAction("bad", pageId: nil)
        XCTAssertEqual(host.log.suffix(4), ["record:bad", "notify:bad", "dismiss:ACTION", "error:iamActionRejected"])
        XCTAssertTrue(effects.log.isEmpty, "never opened, not even the handler")
    }

    func testGoToPageChecksPages() {
        let x = executor(#"[{"id":"g","type":"GO_TO_PAGE","page_id":"p2"},{"id":"h","type":"GO_TO_PAGE","page_id":"p9"}]"#)
        x.onAction("g", pageId: nil)
        now = 1_000
        x.onAction("h", pageId: nil)
        XCTAssertTrue(host.log.contains("go:p2"))
        XCTAssertFalse(host.log.contains("go:p9"))
        XCTAssertEqual(host.log.last, "error:iamActionRejected")
    }

    func testPrompts() {
        let x = executor(#"[{"id":"p","type":"PUSH_PROMPT"},{"id":"l","type":"LOCATION_PROMPT"}]"#)
        x.onAction("p", pageId: nil)
        XCTAssertEqual(effects.log, ["push"])
        XCTAssertTrue(host.log.contains("dismiss:ACTION"), "prompts always close")
        host.isBusy = false
        effects.hasPurpose = false
        now = 1_000
        x.onAction("l", pageId: nil)
        XCTAssertEqual(host.log.last, "error:iamActionRejected")
    }

    func testFailedOpenIsRejected() {
        // item 72
        let x = executor(#"[{"id":"d","type":"DEEP_LINK","url":"myapp://p","close":false},{"id":"o","type":"OPEN_URL","url":"https://x.test","close":false}]"#)
        effects.opens = false
        x.onAction("d", pageId: nil)
        now = 1_000
        x.onAction("o", pageId: nil)
        XCTAssertEqual(host.log.filter { $0 == "error:iamActionRejected" }.count, 2)
        XCTAssertEqual(effects.log.filter { $0.hasPrefix("deeplink:") || $0.hasPrefix("browser:") }.count, 2)
    }

    func testClickResultFields() {
        let m = IamFixtures.message(extra: #""actions":[{"id":"c","type":"CUSTOM","name":"buy","close":false,"data":{"sku":"x"}}]"#)
        final class Capture: Host { var result: InAppClickResult?; override func recordClick(_ r: InAppClickResult) { result = r } }
        let h = Capture()
        IamActionExecutor(message: m, host: h, effects: Effects()).onAction("c", pageId: "p1")
        XCTAssertEqual(h.result?.customName, "buy")
        XCTAssertEqual(h.result?.pageId, "p1")
        XCTAssertEqual(h.result?.closingMessage, false)
        XCTAssertEqual(h.result?.customData["sku"], .string("x"))
    }
}

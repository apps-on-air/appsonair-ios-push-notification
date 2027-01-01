import XCTest
@testable import AppsOnAir_AppPush

/// Scripted CDN: answers by "METHOD host", in order; records every call.
final class FakeCdnTransport: IamCdnTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var script: [String: [IamCdnResponse]] = [:]
    private(set) var calls: [String] = []

    func on(_ method: String, _ host: String, _ responses: IamCdnResponse...) {
        lock.lock(); script["\(method) \(host)", default: []] += responses; lock.unlock()
    }

    func execute(method: String, url: URL, maxBodyBytes: Int, timeout: TimeInterval?) async throws -> IamCdnResponse {
        try lock.withLock { try answer(method: method, url: url) }
    }

    private func answer(method: String, url: URL) throws -> IamCdnResponse {
        let hostKey = "\(method) \(url.host ?? "")"
        calls.append("\(hostKey)\(url.path)")
        let key = script["\(hostKey)\(url.path)"] != nil ? "\(hostKey)\(url.path)" : hostKey
        guard var list = script[key], !list.isEmpty else { throw URLError(.notConnectedToInternet) }
        let r = list.removeFirst()
        script[key] = list
        return r
    }
}

final class IamCdnFetcherTests: XCTestCase {

    let body = Data(#"{"v":1,"segments":[]}"#.utf8)
    let body2 = Data(#"{"v":1,"segments":[{"id":"x","rules":[]}]}"#.utf8)

    private func ok(_ data: Data?, etag: String? = nil, date: String? = nil) -> IamCdnResponse {
        var h: [String: String] = [:]
        if let etag { h["etag"] = etag }
        if let date { h["date"] = date }
        return IamCdnResponse(code: 200, headers: h, body: data)
    }

    private func setup() -> (FakeCdnTransport, IamFileStore, IamCdnFetcher) {
        let t = FakeCdnTransport()
        let store = IamFileStore(dir: IamFixtures.tempDir(), appId: "app")
        return (t, store, IamCdnFetcher(transport: t, store: store, appId: "app", clock: { 1_000 }))
    }

    func testValidatorsFromGetAndHeadMatchSameHostOnly() async {
        // item 18
        let (t, store, f) = setup()
        t.on("HEAD", "a.test", ok(nil, etag: "h1"))
        t.on("GET", "a.test", ok(body, etag: "g1"))
        guard case .updated(let file) = await f.fetch(.segments, domains: ["a.test"]) else { return XCTFail() }
        XCTAssertEqual(file.meta.etag, "g1", "never the HEAD's")
        XCTAssertEqual(store.load(.segments)?.meta.sha256, IamFileStore.sha256Hex(body))

        t.on("HEAD", "a.test", ok(nil, etag: "g1"))
        guard case .unchanged = await f.fetch(.segments, domains: ["a.test"]) else { return XCTFail() }

        // Same ETag on another host is not a match: GET, then sha256 says unchanged.
        t.on("HEAD", "b.test", ok(nil, etag: "g1"))
        t.on("GET", "b.test", ok(body, etag: "g1"))
        guard case .unchanged = await f.fetch(.segments, domains: ["b.test"]) else { return XCTFail() }
        XCTAssertTrue(t.calls.contains("GET b.test/app/segment/segments.json"))
    }

    func testPurgedBodyIsDownloadedAgain() async throws {
        // item 16: metadata left without its body must not count as "unchanged".
        let (t, store, f) = setup()
        t.on("HEAD", "a.test", ok(nil, etag: "e"))
        t.on("GET", "a.test", ok(body, etag: "e"))
        _ = await f.fetch(.segments, domains: ["a.test"])
        try FileManager.default.removeItem(at: store.dir!.appendingPathComponent("segments.json"))
        XCTAssertNil(store.load(.segments))
        t.on("HEAD", "a.test", ok(nil, etag: "e"))
        t.on("GET", "a.test", ok(body, etag: "e"))
        guard case .updated = await f.fetch(.segments, domains: ["a.test"]) else { return XCTFail("refetched") }
    }

    func testInvalidBodyNeverReplacesGoodCopy() async {
        // item 19
        let (t, store, f) = setup()
        t.on("HEAD", "a.test", ok(nil))
        t.on("GET", "a.test", ok(body))
        _ = await f.fetch(.segments, domains: ["a.test"])
        t.on("HEAD", "a.test", ok(nil, etag: "new"))
        t.on("GET", "a.test", ok(Data("{}".utf8), etag: "new"))
        guard case .failed = await f.fetch(.segments, domains: ["a.test"]) else { return XCTFail() }
        XCTAssertEqual(store.load(.segments)?.body, body)
    }

    func testHead405UsesGetOnThatHostFromThenOn() async {
        let (t, _, f) = setup()
        t.on("HEAD", "a.test", IamCdnResponse(code: 405, headers: [:], body: nil))
        t.on("GET", "a.test", ok(body), ok(body2))
        _ = await f.fetch(.segments, domains: ["a.test"])
        guard case .updated = await f.fetch(.segments, domains: ["a.test"]) else { return XCTFail() }
        XCTAssertEqual(t.calls.filter { $0.hasPrefix("HEAD") }.count, 1)
    }

    func testFallsThroughHostsAndReportsAllNotFound() async {
        let (t, _, f) = setup()
        t.on("HEAD", "a.test", IamCdnResponse(code: 404, headers: [:], body: nil))
        t.on("HEAD", "b.test", IamCdnResponse(code: 404, headers: [:], body: nil))
        guard case .failed(_, true) = await f.fetch(.messages(language: "fr"), domains: ["a.test", "B.TEST"]) else { return XCTFail() }
        t.on("HEAD", "a.test", IamCdnResponse(code: 500, headers: [:], body: nil))
        t.on("HEAD", "b.test", IamCdnResponse(code: 404, headers: [:], body: nil))
        guard case .failed(_, false) = await f.fetch(.messages(language: "fr"), domains: ["a.test", "b.test"]) else { return XCTFail() }
    }

    func testClockOffsetFromDateHeader() async {
        // item 21
        let (t, _, f) = setup()
        t.on("HEAD", "a.test", ok(nil, date: "Thu, 01 Jan 1970 00:00:11 GMT"))
        t.on("GET", "a.test", ok(body))
        _ = await f.fetch(.segments, domains: ["a.test"])
        let offset = await f.clockOffsetMs
        XCTAssertEqual(offset, 10_000)
    }

    func testFileStoreIgnoresOtherAppId() async {
        let (t, store, f) = setup()
        t.on("HEAD", "a.test", ok(nil))
        t.on("GET", "a.test", ok(body))
        _ = await f.fetch(.segments, domains: ["a.test"])
        XCTAssertNil(IamFileStore(dir: store.dir, appId: "other").load(.segments))
    }
}

@MainActor
final class IamControllerTests: XCTestCase {

    override func tearDown() async throws { IamController.shared.resetForTests() }

    private func start(_ t: FakeCdnTransport, dir: URL, language: String = "pt-BR", consent: Bool = true) -> IamController {
        let c = IamController.shared
        c.resetForTests()
        c.transport = t
        c.language = { language }
        c.consent = { consent }
        c.emitError = { _ in }
        c.start(appId: "app", dir: dir)
        return c
    }

    private func waitIdle(_ predicate: @escaping () -> Bool) async {
        for _ in 0..<200 where !predicate() { try? await Task.sleep(nanoseconds: 10_000_000) }
    }

    func testFirstLaunchFetchesNothingUntilTheBackendSendsCdnDomains() async {
        // No built-in CDN: the first fetch waits for cdnDomains; the language chain still applies (item 17).
        let t = FakeCdnTransport()
        let seg = Data(#"{"v":1,"segments":[]}"#.utf8)
        let msgs = Data(#"{"v":1,"messages":[]}"#.utf8)
        let host = "cdn1.test"
        t.on("HEAD", host + "/app/segment/segments.json", IamCdnResponse(code: 200, headers: [:], body: nil))
        t.on("GET", host + "/app/segment/segments.json", IamCdnResponse(code: 200, headers: [:], body: seg))
        t.on("HEAD", host + "/app/inapp/pt-br.json", IamCdnResponse(code: 404, headers: [:], body: nil))
        t.on("HEAD", host + "/app/inapp/pt.json", IamCdnResponse(code: 200, headers: [:], body: nil))
        t.on("GET", host + "/app/inapp/pt.json", IamCdnResponse(code: 200, headers: [:], body: msgs))
        let c = start(t, dir: IamFixtures.tempDir())
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertTrue(t.calls.isEmpty, "nothing fetched before the config")
        XCTAssertNil(c.snapshot.segments)

        c.applyConfig(["isInAppMessagingEnabled": .bool(true), "cdnDomains": .array([.string(host)])], source: "test")
        await waitIdle { c.snapshot.messages != nil && c.snapshot.segments != nil }
        XCTAssertTrue(t.calls.allSatisfy { $0.contains(host) })
        XCTAssertTrue(t.calls.contains("HEAD cdn1.test/app/inapp/pt-br.json"))
        XCTAssertEqual(c.snapshot.messagesLanguage, "pt")
    }

    func testEnabledConfigWithNoUsableDomainFetchesNothing() async {
        let t = FakeCdnTransport()
        let c = start(t, dir: IamFixtures.tempDir())
        c.applyConfig(["isInAppMessagingEnabled": .bool(true),
                       "cdnDomains": .array([.string("https://cdn1.test"), .string("")])], source: "test")
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertTrue(c.snapshot.config.isIAMEnabled)
        XCTAssertTrue(t.calls.isEmpty)
    }

    func testDomainWithAPathPrefixFetchesTheFilesUnderThatPath() async {
        let t = FakeCdnTransport()
        let seg = Data(#"{"v":1,"segments":[]}"#.utf8)
        let msgs = Data(#"{"v":1,"messages":[]}"#.utf8)
        t.on("HEAD", "cdn1.test/app-details/app/segment/segments.json", IamCdnResponse(code: 200, headers: [:], body: nil))
        t.on("GET", "cdn1.test/app-details/app/segment/segments.json", IamCdnResponse(code: 200, headers: [:], body: seg))
        t.on("HEAD", "cdn1.test/app-details/app/inapp/en.json", IamCdnResponse(code: 200, headers: [:], body: nil))
        t.on("GET", "cdn1.test/app-details/app/inapp/en.json", IamCdnResponse(code: 200, headers: [:], body: msgs))
        let c = start(t, dir: IamFixtures.tempDir(), language: "en")
        c.applyConfig(["isInAppMessagingEnabled": .bool(true), "cdnDomains": .array([.string("cdn1.test/app-details/")])], source: "test")
        XCTAssertEqual(c.snapshot.config.cdnDomains, ["cdn1.test/app-details"])
        await waitIdle { c.snapshot.messages != nil && c.snapshot.segments != nil }
        XCTAssertFalse(t.calls.isEmpty)
        XCTAssertTrue(t.calls.allSatisfy { $0.contains("cdn1.test/app-details/app/") }, "\(t.calls)")
    }

    func testUserLeftForgetsTheMessagesPickedForThem_onDiskToo() {
        let dir = IamFixtures.tempDir()
        let c = start(FakeCdnTransport(), dir: dir, consent: false)
        c.applyConfig(["isInAppMessagingEnabled": .bool(true), "cdnDomains": .array([.string("cdn1.test")]),
                       "isTestDevice": .bool(true), "specificPeopleMessageIds": .array([.string("m1")])], source: "test")
        XCTAssertEqual(c.snapshot.config.specificPeopleMessageIds, ["m1"])
        c.onUserLeft()
        XCTAssertTrue(c.snapshot.config.specificPeopleMessageIds.isEmpty)
        let saved = IamConfigStore(dir: dir, appId: "app").load()
        XCTAssertEqual(saved?.specificPeopleMessageIds, [])
        XCTAssertEqual(saved?.isTestDevice, true, "the rest stays")
        XCTAssertEqual(saved?.cdnDomains, ["cdn1.test"])
    }

    func testNoFetchWithoutConsent() async {
        let t = FakeCdnTransport()
        _ = start(t, dir: IamFixtures.tempDir(), consent: false)
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertTrue(t.calls.isEmpty)
    }

    func testConfigWithoutFlagIgnoredAndForeignConfigDropped() async {
        let dir = IamFixtures.tempDir()
        var other = IamSubscriptionConfig()
        other.isIAMEnabled = true
        other.cdnDomains = ["x.test"]
        other.receivedAtMs = 1
        IamConfigStore(dir: dir, appId: "someone-else").save(other)
        let c = start(FakeCdnTransport(), dir: dir, consent: false)
        XCTAssertFalse(c.snapshot.config.isIAMEnabled)
        c.applyConfig(["cdnDomains": .array([.string("y.test")])], source: "test")
        XCTAssertTrue(c.snapshot.config.cdnDomains.isEmpty)
        c.applyConfig(["isInAppMessagingEnabled": .bool(true), "cdnDomains": .array([.string("y.test")])], source: "test")
        XCTAssertEqual(c.snapshot.config.cdnDomains, ["y.test"])
        XCTAssertEqual(IamConfigStore(dir: dir, appId: "app").load()?.cdnDomains, ["y.test"])
    }
}

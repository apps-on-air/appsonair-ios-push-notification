import XCTest
@testable import AppsOnAir_AppPush

// MARK: - SubscriptionSyncTests
//
// Which requests leave for a series of user calls. The transport is a URLProtocol stub.

@MainActor
final class SubscriptionSyncTests: XCTestCase {

    private var service: AppPushService { .shared }

    override func setUp() async throws {
        resetService()
        service.isConfigured = true
        service.didRegisterSubscription = true
        service.storage.saveSubscriptionId("sub-1")
        service.storage.saveApnsToken("token-1")
        service.syncedPushToken = "token-1"
        AppsOnAirNetworkMonitor.connectedForTests = true
        SyncStub.install()
    }

    override func tearDown() async throws {
        await settle()
        SyncStub.uninstall()
        AppsOnAirNetworkMonitor.connectedForTests = nil
        resetService()
    }

    private func resetService() {
        service.isConfigured = false
        service.didRegisterSubscription = false
        service.subscriptionRequestInFlight = false
        service.pushTokenUpdateInFlight = false
        service.isReplacingSubscription = false
        service.pendingSubscriptionActions = []
        service.queuedSyncs = []
        service.tagBatch = nil
        service.aliasBatch = nil
        service.pendingTagRequests = 0
        service.unsentTags = [:]
        service.unsentAliases = [:]
        service.userDataQueue = []
        service.userDataRequestInFlight = false
        service.logoutAfterRegistration = false
        service.emails = []
        service.syncedExternalId = nil
        service.syncedPushToken = nil
        service.registrationRetries = 0
        service.tags = [:]
        service.aliases = [:]
        service.externalId = nil
        service.storage.clearSubscriptionId()
        service.storage.clearSession()
        for key in ["apnsToken", "tags", "aliases", "externalId", "isRegistrationRequired"] {
            UserDefaults.standard.removeObject(forKey: "com.appsonair.push.\(key)")
        }
    }

    /// Waits until nothing is queued or on the wire for 0.3 s (10 s at most).
    private func settle() async {
        var quiet = 0, seen = -1
        for _ in 0..<200 where quiet < 6 {
            try? await Task.sleep(nanoseconds: 50_000_000)
            let busy = service.userDataRequestInFlight || service.subscriptionRequestInFlight
                || service.pushTokenUpdateInFlight || service.pendingTagRequests > 0 || service.isReplacingSubscription
            quiet = busy || SyncStub.requests.count != seen ? 0 : quiet + 1
            seen = SyncStub.requests.count
        }
    }

    private var lines: [String] { SyncStub.requests.map { "\($0.method) \($0.path)" } }

    func testTagsAddedTogetherLeaveInOneRequest() async {
        for i in 1...5 { AppPushService.User.addTag(key: "k\(i)", value: "v") }
        await settle()
        XCTAssertEqual(lines, ["POST /v1/subscriptions/sub-1/tags"])
        XCTAssertEqual(SyncStub.requests[0].pairs, ["k1": "v", "k2": "v", "k3": "v", "k4": "v", "k5": "v"])
        XCTAssertEqual(service.pendingTagRequests, 0)
    }

    func testAddRemoveAddKeepsTheOrder() async {
        AppPushService.User.addTags(["a": "1", "b": "1"])
        AppPushService.User.removeTag("a")
        AppPushService.User.addTag(key: "a", value: "2")
        await settle()
        XCTAssertEqual(lines, ["POST /v1/subscriptions/sub-1/tags", "POST /v1/subscriptions/sub-1/tags/remove",
                               "POST /v1/subscriptions/sub-1/tags"])
        XCTAssertEqual(SyncStub.requests.compactMap(\.pairs), [["b": "1"], ["a": "2"]])
    }

    func testLoginSendsOneRequest_andTheSameUserNone() async {
        AppPushService.login("user-1")
        await settle()
        AppPushService.login("user-1")
        await settle()
        XCTAssertEqual(lines, ["PATCH /v1/subscriptions/sub-1"])
        AppPushService.login("user-2")
        await settle()
        XCTAssertEqual(lines.count, 2)
    }

    func testLoginRightAfterLogoutReachesTheNewSubscription() async {
        service.externalId = "user-1"
        SyncStub.newSubscriptionId = "sub-2"
        AppPushService.logout()
        AppPushService.login("user-2")
        await settle()
        // The registration carries the new user: no PATCH of its own.
        XCTAssertEqual(lines, ["DELETE /v1/subscriptions/sub-1", "POST /v1/subscriptions"])
        XCTAssertEqual(SyncStub.requests.last?.object?["external_id"] as? String, "user-2")
    }

    func testFailedLogoutDeleteKeepsTheSubscriptionAndSendsWhatWaited() async {
        SyncStub.failDelete = true
        AppPushService.logout()
        AppPushService.login("user-2")
        await settle()
        XCTAssertEqual(lines, ["DELETE /v1/subscriptions/sub-1", "PATCH /v1/subscriptions/sub-1"])
    }

    func testSwitchingUsersAndBackEndsOnTheLastOne() async {
        for user in ["A", "B", "A"] {
            AppPushService.login(user)
            try? await Task.sleep(nanoseconds: 5_000_000) // the next one overlaps this request
        }
        await settle()
        XCTAssertEqual(SyncStub.requests.last?.object?["external_id"] as? String, "A")
        XCTAssertEqual(service.syncedExternalId?.externalId, "A")
    }

    func testLogoutDropsWhatThePreviousUserQueued() async {
        SyncStub.newSubscriptionId = "sub-2"
        AppPushService.User.addTag(key: "a", value: "1")
        AppPushService.User.removeTag("b")
        AppPushService.User.addAlias(label: "crm", id: "1")
        AppPushService.User.addEmail("a@example.com")
        AppPushService.logout()
        AppPushService.User.addTag(key: "next", value: "1")
        await settle()
        XCTAssertEqual(lines, ["DELETE /v1/subscriptions/sub-1", "POST /v1/subscriptions", "POST /v1/subscriptions/sub-2/tags"])
        XCTAssertEqual(SyncStub.requests.last?.pairs, ["next": "1"])
    }

    func testLogoutDuringRegistrationReplacesItsSubscription() async {
        service.didRegisterSubscription = false
        AppPushService.registerSubscriptionIfReady(reason: .initialize)
        AppPushService.logout()
        SyncStub.newSubscriptionId = "sub-2"
        AppPushService.login("B")
        AppPushService.User.addTag(key: "plan", value: "pro")
        await settle()
        XCTAssertEqual(lines.first, "POST /v1/subscriptions")
        XCTAssertEqual(lines.dropFirst().first?.hasPrefix("DELETE "), true)
        XCTAssertEqual(lines.dropFirst(2), ["POST /v1/subscriptions", "POST /v1/subscriptions/sub-2/tags"])
        XCTAssertFalse(service.isReplacingSubscription)
        XCTAssertEqual(service.tags, ["plan": "pro"])
    }

    func testFailedTagJoinsTheNextRequest_unlessRefusedOrRemoved() async {
        SyncStub.tagStatus = 503
        AppPushService.User.addTags(["plan": "pro", "gone": "1"])
        await settle()
        AppPushService.User.removeTag("gone")
        await settle()
        SyncStub.tagStatus = 200
        AppPushService.User.addTag(key: "x", value: "1")
        await settle()
        XCTAssertEqual(SyncStub.requests.last?.pairs, ["plan": "pro", "x": "1"])
        SyncStub.tagStatus = 400
        AppPushService.User.addTag(key: "bad", value: "1")
        await settle()
        XCTAssertEqual(service.unsentTags, [:])
    }

    func testTagAddedBeforeRegistrationSurvivesItsResponse() async {
        service.didRegisterSubscription = false
        service.storage.clearSubscriptionId()
        AppPushService.User.addTag(key: "plan", value: "pro")
        AppPushService.registerSubscriptionIfReady(reason: .initialize)
        await settle()
        XCTAssertEqual(lines, ["POST /v1/subscriptions", "POST /v1/subscriptions/sub-1/tags"])
        XCTAssertEqual(service.tags, ["plan": "pro"])
    }

    func testRotatedTokenIsSentOnce() async {
        // Registration carried it: nothing more to send.
        service.didRegisterSubscription = false
        service.storage.saveApnsToken("token-2")
        AppPushService.registerSubscriptionIfReady(reason: .apnsToken)
        AppPushService.updatePushTokenIfRotated(reason: .apnsTokenRotated)
        await settle()
        XCTAssertEqual(lines, ["POST /v1/subscriptions"])
        // Rotated later: one PATCH.
        service.storage.saveApnsToken("token-3")
        AppPushService.updatePushTokenIfRotated(reason: .apnsTokenRotated)
        await settle()
        XCTAssertEqual(lines, ["POST /v1/subscriptions", "PATCH /v1/subscriptions/sub-1"])
    }

    func testFailedRegistrationIsRetried_butNotARefusedOne() async {
        service.didRegisterSubscription = false
        SyncStub.registerStatus = 400
        AppPushService.registerSubscriptionIfReady(reason: .initialize)
        await settle()
        XCTAssertEqual(service.registrationRetries, 0)
        SyncStub.registerStatus = 503
        SyncStub.retryAfter = "0"
        AppPushService.registerSubscriptionIfReady(reason: .initialize)
        await settle()
        XCTAssertEqual(service.registrationRetries, 3)
        XCTAssertEqual(lines.count, 5) // refused, failed, 3 retries
    }

    func testEndedSessionIsNotEndedAgain() async {
        service.storage.saveSession(id: "s-1")
        service.storage.endedSessionId = "s-1"
        AppsOnAirSessionManager.shared.endStaleSessionIfNeeded {}
        await settle()
        XCTAssertEqual(lines, [])
        service.storage.saveSession(id: "s-2")
        AppsOnAirSessionManager.shared.endStaleSessionIfNeeded {}
        await settle()
        XCTAssertEqual(lines, ["PATCH /v1/sessions/s-2"])
    }
}

// MARK: - Stub

private final class SyncStub: URLProtocol {
    struct Request {
        let method: String, path: String, json: Any?
        var object: [String: Any]? { json as? [String: Any] }
        var pairs: [String: String]? {
            (json as? [[String: String]])?.reduce(into: [:]) { $0[$1["key"] ?? ""] = $1["value"] }
        }
    }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var stored: [Request] = []
    static var requests: [Request] { lock.withLock { stored } }
    nonisolated(unsafe) static var newSubscriptionId = "sub-1"
    nonisolated(unsafe) static var failDelete = false
    nonisolated(unsafe) static var registerStatus = 200
    nonisolated(unsafe) static var retryAfter: String?
    nonisolated(unsafe) static var tagStatus = 200

    static func install() {
        lock.withLock { stored = [] }
        newSubscriptionId = "sub-1"; failDelete = false; registerStatus = 200; retryAfter = nil; tagStatus = 200
        URLProtocol.registerClass(SyncStub.self)
    }
    static func uninstall() { URLProtocol.unregisterClass(SyncStub.self) }

    override class func canInit(with request: URLRequest) -> Bool { request.url?.path.hasPrefix("/v1/") == true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        var data = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while case let n = stream.read(&buffer, maxLength: buffer.count), n > 0 { data.append(buffer, count: n) }
            stream.close()
        }
        let url = request.url!, method = request.httpMethod ?? ""
        Self.lock.withLock {
            Self.stored.append(Request(method: method, path: url.path, json: try? JSONSerialization.jsonObject(with: data)))
        }
        var status = 200, body = "{}"
        if url.path.hasSuffix("/tags") { status = Self.tagStatus }
        if method == "DELETE", Self.failDelete { status = 500 }
        if method == "POST", url.path == "/v1/subscriptions" {
            status = Self.registerStatus
            body = #"{"subscriptionId":"\#(Self.newSubscriptionId)","sessionId":"s","tags":{}}"#
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil,
                                       headerFields: Self.retryAfter.map { ["Retry-After": $0] })!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

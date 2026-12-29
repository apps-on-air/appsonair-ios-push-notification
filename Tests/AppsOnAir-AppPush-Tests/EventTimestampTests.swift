import XCTest
@testable import AppsOnAir_AppPush

// MARK: - EventTimestampTests
//
// An event recorded offline and flushed later was counted at flush time — the body carried
// no time of its own. It now sends the event's `timestamp` in epoch seconds, plus `device_id`.
// Mirrors Android's EventTimestampTest.kt (commit 98f8405).

@MainActor
final class EventTimestampTests: XCTestCase {

    // Unix timestamp of when the event "happened" (ms precision stored in PushEvent).
    private let eventTimeMs: TimeInterval = 1_700_000_123.456   // seconds with fraction
    private let eventTimeS:  Int          = 1_700_000_123        // truncated to seconds

    // Captured (endpoint, body) pairs from the fake transport.
    private var captured: [(path: String, body: [String: Any])] = []

    // MARK: - Helpers

    /// Build a minimal PushEvent with a fixed timestamp and deviceId.
    private func makeEvent(
        type: PushEventType,
        deviceId: String = "device-ios-1"
    ) -> PushEvent {
        PushEvent(
            type: type,
            notificationId: "notif-1",
            subscriptionId: "sub-1",
            actionId: type == .clicked ? "accept" : nil,
            timestamp: eventTimeMs,
            deviceId: deviceId,
            sendId: "send-1"
        )
    }

    /// Capture the request body that `AppsOnAirEventsAPI` would send for `event`.
    /// Uses a URLProtocol stub so no real network is touched.
    private func capture(event: PushEvent) async {
        captured.removeAll()
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            EventBodyCapture.install { [weak self] path, body in
                self?.captured.append((path, body))
                cont.resume()
            }
            switch event.type {
            case .opened:
                AppsOnAirEventsAPI.sendOpenedEvent(
                    notificationId: event.notificationId ?? "",
                    subscriptionId: event.subscriptionId ?? "",
                    deviceId: event.deviceId,
                    sendId: event.sendId ?? "",
                    timestamp: event.timestamp
                ) { _, _, _ in }
            case .clicked:
                AppsOnAirEventsAPI.sendClickedEvent(
                    notificationId: event.notificationId ?? "",
                    subscriptionId: event.subscriptionId ?? "",
                    deviceId: event.deviceId,
                    actionId: event.actionId ?? "",
                    sendId: event.sendId ?? "",
                    timestamp: event.timestamp
                ) { _, _, _ in }
            case .delivered:
                AppsOnAirEventsAPI.sendDeliveredEvent(
                    notificationId: event.notificationId ?? "",
                    subscriptionId: event.subscriptionId ?? "",
                    sendId: event.sendId ?? "",
                    timestamp: event.timestamp,
                    deviceId: event.deviceId
                ) { _, _, _ in }
            case .received:
                cont.resume()   // local only — no body to capture
            }
        }
        EventBodyCapture.uninstall()
    }

    // MARK: - Tests

    /// All three event types must send `timestamp` (epoch seconds) and `device_id`.
    func testEveryEventType_sendsItsOwnTimestampAndDeviceId() async {
        for type in [PushEventType.opened, .clicked, .delivered] {
            let event = makeEvent(type: type)
            await capture(event: event)

            guard let (path, body) = captured.first else {
                XCTFail("\(type): no body captured")
                continue
            }
            XCTAssertEqual(body["timestamp"] as? Int, eventTimeS,
                           "\(path): timestamp must be epoch seconds (truncated, not ms)")
            XCTAssertEqual(body["device_id"] as? String, "device-ios-1",
                           "\(path): device_id must match the event's deviceId")
        }
    }

    /// A blank deviceId must be omitted from the body entirely (matches Android behaviour).
    func testBlankDeviceId_isOmittedFromBody() async {
        for type in [PushEventType.opened, .clicked, .delivered] {
            let event = makeEvent(type: type, deviceId: "")
            await capture(event: event)

            guard let (path, body) = captured.first else {
                XCTFail("\(type): no body captured"); continue
            }
            XCTAssertNil(body["device_id"],
                         "\(path): device_id must be omitted when blank")
            XCTAssertEqual(body["timestamp"] as? Int, eventTimeS,
                           "\(path): timestamp must still be present when device_id is blank")
        }
    }

    /// `PushEvent`'s init captures the timestamp at creation, not at flush time.
    func testPushEvent_capturesTimestampAtCreation() {
        let before = Date().timeIntervalSince1970
        let event = PushEvent(type: .opened, notificationId: "notif-creation-1", subscriptionId: "sub-creation-1")
        let after  = Date().timeIntervalSince1970

        XCTAssertGreaterThanOrEqual(event.timestamp, before)
        XCTAssertLessThanOrEqual(event.timestamp, after)
    }

    /// Full-init preserves an externally supplied timestamp (NSE replay path).
    func testPushEvent_fullInit_preservesTimestamp() {
        let event = PushEvent(
            type: .delivered,
            notificationId: "notif-replay-1",
            subscriptionId: "sub-replay-1",
            actionId: nil,
            timestamp: eventTimeMs,
            deviceId: "device-replay-1",
            sendId: "send-replay-1"
        )
        XCTAssertEqual(event.timestamp, eventTimeMs)
        XCTAssertEqual(event.deviceId, "device-replay-1")
    }
}

// MARK: - EventBodyCapture (URLProtocol stub)

/// Intercepts URLSession requests made by AppsOnAirEventsAPI, decodes the JSON body,
/// extracts the last path component as the "path" key, and calls the handler.
private final class EventBodyCapture: URLProtocol {

    // nonisolated(unsafe) silences the Swift 6 Sendable warning for this test-only global.
    nonisolated(unsafe) private static var handler: ((String, [String: Any]) -> Void)?

    static func install(handler: @escaping (String, [String: Any]) -> Void) {
        self.handler = handler
        URLProtocol.registerClass(EventBodyCapture.self)
    }

    static func uninstall() {
        handler = nil
        URLProtocol.unregisterClass(EventBodyCapture.self)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let path = request.url?.lastPathComponent ?? ""
        var body: [String: Any] = [:]
        if let data = request.httpBody,
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            body = json
        }
        Self.handler?(path, body)

        // Return a minimal 200 so the caller doesn't treat it as a network error.
        let response = HTTPURLResponse(
            url: request.url ?? URL(string: "https://example.com")!,
            statusCode: 200,
            httpVersion: nil,
            headerFields: nil
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

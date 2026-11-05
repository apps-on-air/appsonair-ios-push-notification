import XCTest
import UserNotifications
@testable import AppsOnAir_AppPush

final class AppsOnAirPushTests: XCTestCase {

    // MARK: NotificationPermission

    func testPermissionMapsEveryAuthorizationStatus() {
        XCTAssertEqual(NotificationPermission(.notDetermined), .notDetermined)
        XCTAssertEqual(NotificationPermission(.denied), .denied)
        XCTAssertEqual(NotificationPermission(.authorized), .authorized)
        XCTAssertEqual(NotificationPermission(.provisional), .provisional)
        XCTAssertEqual(NotificationPermission(.ephemeral), .ephemeral)
    }

    func testPermissionUnknownFutureStatusFallsBackToNotDetermined() {
        // A status added by a future iOS SDK must not crash or count as granted.
        let unknown = UNAuthorizationStatus(rawValue: 999)!
        XCTAssertEqual(NotificationPermission(unknown), .notDetermined)
        XCTAssertFalse(NotificationPermission(unknown).isGranted)
    }

    func testPermissionIsGranted() {
        XCTAssertTrue(NotificationPermission.authorized.isGranted)
        XCTAssertTrue(NotificationPermission.provisional.isGranted)
        XCTAssertTrue(NotificationPermission.ephemeral.isGranted)
        XCTAssertFalse(NotificationPermission.denied.isGranted)
        XCTAssertFalse(NotificationPermission.notDetermined.isGranted)
    }

    // MARK: PushNotification payload parsing

    func testParsesFullPayload() {
        let userInfo: [AnyHashable: Any] = [
            "notification_id": "n1",
            "campaign_id": "c1",
            "send_id": "s1",
            "title": "Payload title",
            "body": "Payload body",
            "url": "https://example.com",
            "badge_increment": "2",
            "additional_data": ["k": "v"],
            "actions": [["id": "a1", "title": "Open"], ["title": "missing id"]],
            "attachments": [["id": "img", "url": "https://example.com/a.png"]]
        ]
        let push = PushNotification.from(userInfo: userInfo)

        XCTAssertEqual(push.id, "n1")
        XCTAssertEqual(push.campaignId, "c1")
        XCTAssertEqual(push.sendId, "s1")
        XCTAssertEqual(push.title, "Payload title")
        XCTAssertEqual(push.body, "Payload body")
        XCTAssertEqual(push.launchUrl, "https://example.com")
        XCTAssertEqual(push.badgeIncrement, 2)
        XCTAssertEqual(push.additionalData["k"] as? String, "v")
        XCTAssertEqual(push.actionButtons.map(\.id), ["a1"])
        XCTAssertEqual(push.attachments.first?.url, "https://example.com/a.png")
        XCTAssertEqual(push.attachments.first?.id, "img")
    }

    func testRenderedTextOverridesPayloadAndEmptyFallsBack() {
        let push = PushNotification.from(
            userInfo: ["title": "Payload", "body": "Payload body"],
            renderedTitle: "From NSE",
            renderedBody: ""
        )
        XCTAssertEqual(push.title, "From NSE")
        XCTAssertEqual(push.body, "Payload body")
    }

    func testImageUrlFallbackAndJSONStringAdditionalData() {
        let push = PushNotification.from(userInfo: [
            "image_url": "https://example.com/i.jpg",
            "additional_data": #"{"x":1}"#
        ])
        XCTAssertEqual(push.attachments.map(\.url), ["https://example.com/i.jpg"])
        XCTAssertEqual(push.additionalData["x"] as? Int, 1)
    }

    func testFromNotificationContent() {
        let content = UNMutableNotificationContent()
        content.title = "T"
        content.body = "B"
        content.userInfo = ["notification_id": "n2"]
        let push = PushNotification.from(content)
        XCTAssertEqual(push.id, "n2")
        XCTAssertEqual(push.title, "T")
        XCTAssertEqual(push.body, "B")
    }

    func testEmptyPayloadIsSafe() {
        let push = PushNotification.from(userInfo: [:])
        XCTAssertNil(push.id)
        XCTAssertNil(push.title)
        XCTAssertTrue(push.attachments.isEmpty)
        XCTAssertTrue(push.actionButtons.isEmpty)
        XCTAssertTrue(push.additionalData.isEmpty)
    }

    // MARK: LogLevel

    func testLogLevelParsing() {
        XCTAssertEqual(LogLevel(name: "Debug"), .debug)
        XCTAssertNil(LogLevel(name: "loud"))
        XCTAssertLessThan(LogLevel.error, LogLevel.verbose)
    }
}

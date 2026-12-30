import Foundation
import UIKit
import UserNotifications

// MARK: - AOAPush

/// ObjC-compatible facade for AppPushService.
///
/// Exposes all top-level SDK methods as a flat ObjC class.
/// Use in Objective-C: `[AOAPush initializeWithDebug:YES swizzle:YES]`
@objc(AOAPush)
public final class AOAPush: NSObject {

    private override init() {}

    // MARK: - Initialize (ObjC can't see Swift default parameters)
    // `initialize` is reserved by the ObjC runtime — NSObject subclasses cannot define
    // a Swift func named `initialize` at all (even with a renamed @objc selector).
    // Swift function names are `initializeSDK` / `initializeWithDebug` / `initializeWithDebugAndSwizzle`;
    // the @objc(...) attribute pins the ObjC-visible selector to the expected names.

    /// Initialize the SDK with default settings (debug=false, swizzle=true).
    /// ObjC: `[AOAPush initializeSDK]`
    @objc(initializeSDK) @MainActor
    public static func initializeSDK() {
        AppPushService.initialize(debug: false, swizzle: true)
    }

    /// Initialize the SDK with a debug flag (swizzle=true).
    /// ObjC: `[AOAPush initializeWithDebug:YES]`
    @objc(initializeWithDebug:) @MainActor
    public static func initializeWithDebug(_ debug: Bool) {
        AppPushService.initialize(debug: debug, swizzle: true)
    }

    /// Initialize the SDK with full control over debug and swizzle options.
    /// ObjC: `[AOAPush initializeWithDebug:YES swizzle:YES]`
    @objc(initializeWithDebug:swizzle:) @MainActor
    public static func initializeWithDebug(_ debug: Bool, swizzle: Bool) {
        AppPushService.initialize(debug: debug, swizzle: swizzle)
    }

    // MARK: - Listener

    /// Set the push event listener. Pass nil to remove the current listener.
    @objc @MainActor
    public static func setListener(_ listener: (any AOAPushListener)?) {
        let storage = AOABridgeStorage.shared
        guard let listener else {
            storage.pushListenerAdapter = nil
            AppPushService.setListener(nil)
            return
        }
        let bridge = AOAPushListenerBridge(listener)
        storage.pushListenerAdapter = bridge
        AppPushService.setListener(bridge)
    }

    // MARK: - Device / Subscription identity

    /// A stable unique ID for this device, stored in Keychain.
    @objc @MainActor
    public static var deviceId: String {
        AppPushService.deviceId
    }

    /// Backend-assigned subscription ID. Nil until the backend assigns one.
    @objc @MainActor
    public static var subscriptionId: String? {
        AppPushService.subscriptionId
    }

    /// Manually set the subscription ID received from your backend.
    @objc @MainActor
    public static func setSubscriptionId(_ id: String) {
        AppPushService.setSubscriptionId(id)
    }

    // MARK: - Test Device

    /// - Warning: Deprecated. Setting this has no effect. Register the device from the AppsOnAir console instead.
    @available(*, deprecated, message: "No longer sent to AppsOnAir. Setting it has no effect. Register the device as a test device from the AppsOnAir console instead.")
    @objc @MainActor
    public static var isTestDevice: Bool {
        get { AppPushService.isTestDevice }
        set { AppPushService.isTestDevice = newValue }
    }

    // MARK: - APNs Environment

    /// The APNs environment detected from the app's entitlements.
    @objc @MainActor
    public static var apnsEnvironment: AOAAPNsEnvironment {
        AppPushService.apnsEnvironment.aoaValue
    }

    // MARK: - Permission

    /// Request OS notification permission.
    @objc @MainActor
    public static func requestPermission() {
        AppPushService.requestPermission()
    }

    // MARK: - Login / Logout

    /// Link this device to an identified user.
    @objc @MainActor
    public static func login(_ externalId: String) {
        AppPushService.login(externalId)
    }

    /// Unlink this device from the identified user. Reverts to anonymous state.
    @objc @MainActor
    public static func logout() {
        AppPushService.logout()
    }

    // MARK: - Consent

    /// Whether explicit consent is required before the SDK sends data.
    @objc @MainActor
    public static var consentRequired: Bool {
        get { AppPushService.consentRequired }
        set { AppPushService.consentRequired = newValue }
    }

    /// Grant or revoke user consent. Relevant only when consentRequired is true.
    @objc @MainActor
    public static var consentGiven: Bool {
        get { AppPushService.consentGiven }
        set { AppPushService.consentGiven = newValue }
    }

    // MARK: - Async → callback bridging

    /// Check whether notification permission is currently granted.
    /// The result is delivered to `completion` on the main thread.
    @objc
    public static func isPermissionGranted(completion: @escaping @Sendable (Bool) -> Void) {
        Task { @MainActor in
            completion(await AppPushService.isPermissionGranted())
        }
    }

    // MARK: - Notification management

    /// Remove all delivered notifications from Notification Center.
    @objc @MainActor
    public static func clearAllNotifications() {
        AppPushService.clearAllNotifications()
    }

    // MARK: - Badge

    /// Whether the badge is automatically cleared when the app enters the foreground.
    @objc @MainActor
    public static var autoClearBadgeOnForeground: Bool {
        get { AppPushService.autoClearBadgeOnForeground }
        set { AppPushService.autoClearBadgeOnForeground = newValue }
    }

    /// The current running badge count tracked by the SDK.
    @objc @MainActor
    public static var badgeCount: Int {
        AppPushService.badgeCount
    }

    /// Set the app-icon badge count.
    @objc @MainActor
    public static func setBadgeCount(_ count: Int) {
        AppPushService.setBadgeCount(count)
    }

    /// Add `delta` to the current badge count. Returns the new count.
    @objc @MainActor
    @discardableResult
    public static func incrementBadgeCount(by delta: Int) -> Int {
        AppPushService.incrementBadgeCount(by: delta)
    }

    /// Clear the app-icon badge (sets count to 0).
    @objc @MainActor
    public static func clearBadgeCount() {
        AppPushService.clearBadgeCount()
    }

    // MARK: - Auto-register

    /// When true (default), the SDK calls `registerForRemoteNotifications()` automatically
    /// during `initialize()`. Set to false before `initialize()` to manage registration yourself.
    @objc @MainActor
    public static var autoRegisterForRemoteNotifications: Bool {
        get { AppPushService.autoRegisterForRemoteNotifications }
        set { AppPushService.autoRegisterForRemoteNotifications = newValue }
    }

    // MARK: - APNs handlers (for swizzle: false apps)

    /// Forward APNs device token data to the SDK.
    @objc @MainActor
    public static func handleAPNsToken(_ deviceToken: Data) {
        AppPushService.handleAPNsToken(deviceToken)
    }

    /// Forward APNs registration errors to the SDK.
    @objc @MainActor
    public static func handleAPNsRegistrationError(_ error: Error) {
        AppPushService.handleAPNsRegistrationError(error)
    }

    // MARK: - UNUserNotificationCenterDelegate forwarding (swizzle: false only)

    /// Forward `userNotificationCenter(_:willPresent:withCompletionHandler:)` to the SDK.
    /// Only needed when you initialize with `swizzle: false`.
    /// Returns the presentation options the SDK selects for the foreground notification.
    @objc @MainActor
    public static func handleWillPresent(notification: UNNotification) -> UNNotificationPresentationOptions {
        AppPushService.handleWillPresent(notification: notification)
    }

    /// Forward `userNotificationCenter(_:didReceive:withCompletionHandler:)` to the SDK.
    /// Only needed when you initialize with `swizzle: false`.
    @objc @MainActor
    public static func handleDidReceive(response: UNNotificationResponse) {
        AppPushService.handleDidReceive(response: response)
    }

    // MARK: - Silent Push

    /// ObjC-compatible silent push handler block.
    /// Set this before `initialize()` to receive silent pushes.
    ///
    /// The NSDictionary parameter is the APNs userInfo payload.
    @objc @MainActor
    public static var onSilentPushReceived: ((NSDictionary, @escaping (UIBackgroundFetchResult) -> Void) -> Void)? {
        get {
            guard let swiftHandler = AppPushService.onSilentPushReceived else { return nil }
            return { userInfo, completion in
                swiftHandler((userInfo as? [AnyHashable: Any]) ?? [:], completion)
            }
        }
        set {
            guard let newValue else {
                AppPushService.onSilentPushReceived = nil
                return
            }
            AppPushService.onSilentPushReceived = { userInfo, completion in
                newValue(userInfo as NSDictionary, completion)
            }
        }
    }

    /// Forward a silent push to the SDK for processing.
    @objc @MainActor
    public static func handleSilentPush(
        _ userInfo: NSDictionary,
        fetchCompletionHandler completion: @escaping (UIBackgroundFetchResult) -> Void
    ) {
        AppPushService.handleSilentPush(
            (userInfo as? [AnyHashable: Any]) ?? [:],
            fetchCompletionHandler: completion
        )
    }
}

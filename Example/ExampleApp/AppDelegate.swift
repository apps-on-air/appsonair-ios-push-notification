import UIKit
import CoreLocation
import AppsOnAir_AppPush

/// initialize() must run before any other SDK call, which is why it lives here rather than in
/// a view — application(_:didFinishLaunchingWithOptions:) is the one place guaranteed to run first.
///
/// There is no appId parameter: AppsOnAir Core reads "AppsonairAppId" from Info.plist.
///
/// The listeners are registered here too, not in a view: a notification tap that launches the
/// app is reported before any view exists. Everything they hear goes to the main screen's log.
class AppDelegate: NSObject, UIApplicationDelegate, PushListener, NotificationClickListener {

    private var log: EventLog { EventLog.main }
    private let inAppEvents = InAppEventLogger(log: .main)

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        // Set the log level BEFORE initialize() or the initialization logs themselves are lost.
        AppPushService.Debug.logLevel = .verbose
        BackendLog.start(into: log)

        // BGTaskScheduler handlers must be registered before launch finishes.
        AppsOnAirBackgroundSync.registerHandlers()

        // The SDK asks for location (a LOCATION_PROMPT action) only in an app that links
        // CoreLocation itself: it never links it. Using it here keeps it linked, and the log
        // shows where the permission stands before testing a location prompt.
        log.log("location permission: \(Self.describe(CLLocationManager().authorizationStatus))")

        // swizzle: true — the SDK captures the APNs token and notification taps itself.
        AppPushService.initialize(swizzle: true)

        // Register before anything else so no callback is missed.
        AppPushService.setListener(self)
        AppPushService.Notifications.addClickListener(self)
        AppPushService.InAppMessages.addLifecycleListener(inAppEvents)
        AppPushService.InAppMessages.addClickListener(inAppEvents)

        // Here, not in a view: a silent push can wake a killed app with no UI.
        AppPushService.onSilentPushReceived = { [log] userInfo, completion in
            print("[ExampleApp] Silent push received: \(userInfo)")
            log.log("silent: \(userInfo)")
            completion(.newData)
        }

        AppsOnAirBackgroundSync.scheduleIfNeeded()
        return true
    }

    // MARK: - NotificationClickListener

    func onClick(event: NotificationClickEvent) {
        // actionId is nil for a body tap, set for an action button.
        log.log("clicked: \(event.notification.title ?? "-") action=\(event.result.actionId ?? "nil")")
    }

    // MARK: - PushListener

    func onAPNsTokenUpdated(token: String, environment: APNsEnvironment) {
        log.log("token [\(environment.rawValue)]: \(token.prefix(24))…")
    }

    func onNotificationReceived(notification: PushNotification) {
        log.log("received: \(notification.title ?? "-") / \(notification.body ?? "-")")
    }

    func onNotificationOpened(notification: PushNotification) {
        log.log("opened: id=\(notification.id ?? "-")")
    }

    func onError(_ error: PushError) {
        log.log("ERROR [\(error.code)] \(error.message)")
    }
}

private extension AppDelegate {
    static func describe(_ status: CLAuthorizationStatus) -> String {
        switch status {
        case .notDetermined: return "not asked yet"
        case .denied: return "denied"
        case .restricted: return "restricted"
        case .authorizedWhenInUse: return "allowed while using"
        case .authorizedAlways: return "allowed always"
        @unknown default: return "unknown (\(status.rawValue))"
        }
    }
}

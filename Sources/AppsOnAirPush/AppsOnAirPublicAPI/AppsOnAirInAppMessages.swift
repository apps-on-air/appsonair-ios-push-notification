import Foundation

// MARK: - AppPushService.InAppMessages

extension AppPushService {

    /// In-app messaging controls. Main thread.
    @MainActor
    public enum InAppMessages {

        // MARK: Pause

        /// While true, no in-app message shows; the one on screen is dismissed with `.paused`
        /// and queued messages wait. Test previews still show.
        public static var paused: Bool {
            get { IamRuntime.shared.paused }
            set { IamRuntime.shared.paused = newValue }
        }

        // MARK: Triggers

        /// Sets a trigger messages can match on. `value` is a `String` (at most 512 characters),
        /// a number or a `Bool`; anything else is ignored with a warning.
        public static func addTrigger(_ key: String, value: Any) {
            IamRuntime.shared.triggers.add(key, value)
        }

        /// Sets several triggers at once; messages are evaluated once for all of them.
        public static func addTriggers(_ triggers: [String: Any]) {
            IamRuntime.shared.triggers.addAll(triggers)
        }

        public static func removeTrigger(_ key: String) {
            IamRuntime.shared.triggers.remove(key)
        }

        public static func removeTriggers(_ keys: [String]) {
            IamRuntime.shared.triggers.removeAll(keys)
        }

        public static func clearTriggers() {
            IamRuntime.shared.triggers.clear()
        }

        // MARK: Listeners

        /// Will/did display and will/did dismiss. Held strongly until removed.
        public static func addLifecycleListener(_ listener: InAppLifecycleListener) {
            IamRuntime.shared.addLifecycleListener(listener)
        }

        public static func removeLifecycleListener(_ listener: InAppLifecycleListener) {
            IamRuntime.shared.removeLifecycleListener(listener)
        }

        /// Taps on a message's actions. Held strongly until removed.
        public static func addClickListener(_ listener: InAppClickListener) {
            IamRuntime.shared.addClickListener(listener)
        }

        public static func removeClickListener(_ listener: InAppClickListener) {
            IamRuntime.shared.removeClickListener(listener)
        }

        /// Handles `OPEN_URL` and `DEEP_LINK` taps. Return `true` when the app opened the URL
        /// itself; `false` lets the SDK open it. Called only for URLs that pass the SDK's checks.
        public static func setUrlHandler(_ handler: ((InAppClickResult) -> Bool)?) {
            IamRuntime.shared.urlHandler = handler
        }

        /// Told whether location access was granted after a `LOCATION_PROMPT` action.
        public static func setLocationPermissionHandler(_ handler: ((Bool) -> Void)?) {
            IamRuntime.shared.locationPermissionHandler = handler
        }
    }
}

// MARK: - Listeners

/// In-app message lifecycle. Every method has an empty default. Main thread.
@MainActor
public protocol InAppLifecycleListener: AnyObject {
    /// The message is laid out and about to appear. Call `event.preventDefault()` to keep it
    /// from showing: it is then skipped for the rest of the session.
    func iamWillDisplay(event: InAppWillDisplayEvent)
    func iamDidDisplay(event: InAppDisplayEvent)
    func iamWillDismiss(event: InAppWillDismissEvent)
    func iamDidDismiss(event: InAppDidDismissEvent)
}

public extension InAppLifecycleListener {
    func iamWillDisplay(event: InAppWillDisplayEvent) {}
    func iamDidDisplay(event: InAppDisplayEvent) {}
    func iamWillDismiss(event: InAppWillDismissEvent) {}
    func iamDidDismiss(event: InAppDidDismissEvent) {}
}

/// Taps on in-app message actions. Main thread. Errors go to `PushListener.onError`.
@MainActor
public protocol InAppClickListener: AnyObject {
    func iamDidClick(event: InAppClickEvent)
}

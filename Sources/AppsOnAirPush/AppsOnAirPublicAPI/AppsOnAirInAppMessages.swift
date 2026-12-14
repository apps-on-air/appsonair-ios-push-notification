import Foundation

// MARK: - AppPushService.InAppMessages
//
// Public namespace for In-App Messaging controls.
// Mirrors the User / Notifications namespacing convention.

extension AppPushService {

    public enum InAppMessages {

        // MARK: - Pause / Resume

        /// Pause all in-app message display. Any currently shown message is dismissed
        /// with reason `.paused`. Queued messages are held until `resume()` is called.
        public static var paused: Bool {
            get { InAppController.shared.paused }
            set { newValue ? InAppController.shared.pause() : InAppController.shared.resume() }
        }

        // MARK: - Custom Triggers

        /// Fire a custom trigger. If any eligible message is waiting for this trigger
        /// it will be displayed (subject to frequency capping and display queue).
        ///
        /// - Parameters:
        ///   - name:  The trigger name defined in the message builder.
        ///   - value: Optional value to match against the trigger filter.
        public static func addTrigger(name: String, value: String = "") {
            guard !name.isEmpty else { return }
            InAppController.shared.addTrigger(name: name, value: value)
        }

        /// Remove a previously added custom trigger.
        public static func removeTrigger(name: String) {
            InAppController.shared.removeTrigger(name: name)
        }

        /// Remove all custom triggers.
        public static func clearTriggers() {
            InAppController.shared.clearTriggers()
        }

        // MARK: - Listeners

        /// Set a listener to receive IAM lifecycle events (will/did display, click, dismiss).
        public static func setListener(_ listener: InAppListener?) {
            InAppController.shared.listener = listener
        }

        /// Provide a custom handler for URLs opened from IAM messages.
        /// Return `true` if your app handled the URL; `false` to let the SDK open it.
        public static func setUrlHandler(_ handler: ((String) -> Bool)?) {
            InAppController.shared.urlHandler = handler
        }

        // MARK: - Preview (QA test devices)

        /// Fetch and display a specific IAM message by its preview ID.
        /// Bypasses all eligibility and trigger rules — intended for QA testing
        /// on test devices to verify a message's appearance before publishing.
        ///
        /// - Parameter previewId: The preview ID shown in the AppsOnAir dashboard.
        @MainActor
        public static func showPreview(previewId: String) {
            InAppController.shared.showPreview(previewId: previewId)
        }
    }
}

// MARK: - InAppListener

/// Protocol for receiving In-App Messaging lifecycle events.
/// All methods have default no-op implementations — only override what you need.
public protocol InAppListener: AnyObject {
    func iamWillDisplay(event: InAppWillDisplayEvent)
    func iamDidDisplay(event: InAppDisplayEvent)
    func iamWillDismiss(event: InAppDismissEvent)
    func iamDidDismiss(event: InAppDismissEvent)
    func iamDidClick(event: InAppClickEvent)
    func iamDidError(_ error: InAppError)
}

public extension InAppListener {
    func iamWillDisplay(event: InAppWillDisplayEvent) {}
    func iamDidDisplay(event: InAppDisplayEvent) {}
    func iamWillDismiss(event: InAppDismissEvent) {}
    func iamDidDismiss(event: InAppDismissEvent) {}
    func iamDidClick(event: InAppClickEvent) {}
    func iamDidError(_ error: InAppError) {}
}

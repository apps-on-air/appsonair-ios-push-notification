import Foundation

// MARK: - AOAInAppMessages
//
// Objective-C wrapper for AppPushService.InAppMessages.
// Mirrors the AOAPushUser / AOAPushNotifications ObjC bridging pattern.

@objc(AOAInAppMessages)
public final class AOAInAppMessages: NSObject {

    // Strongly retains the adapter so it is not deallocated while the listener is set.
    // InAppController.listener is weak, so without this the adapter would be released immediately.
    nonisolated(unsafe) private static var listenerAdapter: AOAIamListenerAdapter?

    // MARK: - Pause / Resume

    @objc public static var paused: Bool {
        get { AppPushService.InAppMessages.paused }
        set { AppPushService.InAppMessages.paused = newValue }
    }

    // MARK: - Custom Triggers

    @objc public static func addTrigger(_ name: String, value: String) {
        AppPushService.InAppMessages.addTrigger(name: name, value: value)
    }

    @objc public static func removeTrigger(_ name: String) {
        AppPushService.InAppMessages.removeTrigger(name: name)
    }

    @objc public static func clearTriggers() {
        AppPushService.InAppMessages.clearTriggers()
    }

    // MARK: - Preview (QA test devices)

    /// Fetch and display a specific IAM message by its preview ID.
    /// Bypasses eligibility and trigger rules — for QA testing on test devices.
    @objc @MainActor public static func showPreview(_ previewId: String) {
        AppPushService.InAppMessages.showPreview(previewId: previewId)
    }

    // MARK: - Listener

    /// Set an ObjC-compatible listener to receive IAM lifecycle events.
    @objc public static func setListener(_ listener: AOAIamListener?) {
        guard let listener else {
            listenerAdapter = nil
            AppPushService.InAppMessages.setListener(nil)
            return
        }
        let adapter = AOAIamListenerAdapter(listener)
        listenerAdapter = adapter
        AppPushService.InAppMessages.setListener(adapter)
    }
}

// MARK: - AOAIamListenerAdapter
//
// Internal bridge: wraps an AOAIamListener (ObjC) and conforms to InAppListener (Swift).

private final class AOAIamListenerAdapter: InAppListener {

    private weak var objcListener: AOAIamListener?

    init(_ listener: AOAIamListener) {
        self.objcListener = listener
    }

    func iamWillDisplay(event: InAppWillDisplayEvent) {
        objcListener?.iamWillDisplay?(event: AOAInAppWillDisplayEvent(event))
    }

    func iamDidDisplay(event: InAppDisplayEvent) {
        objcListener?.iamDidDisplay?(event: AOAInAppDisplayEvent(event))
    }

    func iamWillDismiss(event: InAppDismissEvent) {
        objcListener?.iamWillDismiss?(event: AOAInAppDismissEvent(event))
    }

    func iamDidDismiss(event: InAppDismissEvent) {
        objcListener?.iamDidDismiss?(event: AOAInAppDismissEvent(event))
    }

    func iamDidClick(event: InAppClickEvent) {
        objcListener?.iamDidClick?(event: AOAInAppClickEvent(event))
    }

    func iamDidError(_ error: InAppError) {
        objcListener?.iamDidError?(error.nsError)
    }
}

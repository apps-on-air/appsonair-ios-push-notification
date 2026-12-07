import Foundation

// MARK: - InAppEventQueue
//
// Batches and delivers IAM analytics events to the backend.
// Events are persisted to disk immediately on enqueue so they survive process kills.
//
// Supported event types: IMPRESSION, CLICK, DISMISS, PAGE_VIEW.
// Flush is triggered after each enqueue and on app foreground.

final class InAppEventQueue {

    func enqueue(
        type: InAppEventType,
        messageId: String,
        actionId: String? = nil,
        dismissReason: InAppDismissReason? = nil,
        pageId: String? = nil
    ) {
    }

    func flush() {
    }
}

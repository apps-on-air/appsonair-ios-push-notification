import Foundation

// MARK: - InAppTriggers
//
// In-memory trigger state and display queue.
//
// Trigger types:
//   • app_open  — fired automatically on cold start and each foreground return
//   • custom    — fired by host app via AppPushService.InAppMessages.addTrigger(name:value:)
//
// Display queue: one message at a time, 500 ms minimum gap between shows, deduped by ID.

final class InAppTriggers {

    private var fired: [String: String] = [:]   // name → value
    private var appOpenFired = false
    private var pending: [InAppMessage] = []
    private var isShowing = false
    private var lastShownAt: Date?
    private let minGap: TimeInterval = 0.5

    // MARK: - Trigger state

    func fireAppOpen() { appOpenFired = true }

    func addTrigger(name: String, value: String) { fired[name] = value }

    func removeTrigger(name: String) { fired.removeValue(forKey: name) }

    func clearAll() {
        fired.removeAll()
        appOpenFired = false
    }

    // MARK: - Matching

    /// Return messages from `messages` whose trigger condition is satisfied.
    func match(messages: [InAppMessage]) -> [InAppMessage] {
        return []
    }

    // MARK: - Display queue

    /// Add matched messages to the display queue (deduped by ID).
    /// Calls `present` for each in priority order, respecting the 500 ms gap.
    func enqueue(messages: [InAppMessage], present: @escaping (InAppMessage) -> Void) {
    }

    /// Called by the presenter when a message is dismissed.
    func notifyDismissed() {
        isShowing = false
        lastShownAt = Date()
    }
}

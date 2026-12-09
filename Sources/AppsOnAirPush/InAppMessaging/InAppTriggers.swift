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
        // TODO: I5 — Evaluate OR-of-AND trigger matrix for each message:
        //
        //   A message triggers when ANY outer group passes (OR);
        //   within a group ALL conditions must pass (AND).
        //
        //   Empty triggers array → treat as APP_OPEN (show once per session on app open).
        //
        //   Condition evaluation by kind:
        //     • APP_OPEN:      appOpenFired == true.
        //     • CUSTOM:        fired[trigger.property] satisfies (trigger.operator, trigger.value).
        //                      Operators: EQUAL, NOT_EQUAL, GREATER, GREATER_OR_EQUAL, LESS,
        //                      LESS_OR_EQUAL, EXISTS (key present), NOT_EXISTS, IN ([String] value).
        //     • SESSION_TIME:  current session duration in seconds >= trigger.value.intValue ?? 0.
        //                      Track session start in InAppController.onAppForeground().
        //     • MIN_TIME_SINCE: seconds since last display of this message >= trigger.value.intValue ?? 0.
        //                       Read lastShownAt from InAppEligibility; nil → always passes.
        //
        //   Sort result by message.priority descending before returning.
        //
        //   BE spec refs: inapp.schema.json (trigger oneOf), BE-SCOPE §0.1 (D4/D5 trigger flow).
        return []
    }

    // MARK: - Display queue

    /// Add matched messages to the display queue (deduped by ID).
    /// Calls `present` for each in priority order, respecting the 500 ms gap.
    func enqueue(messages: [InAppMessage], present: @escaping (InAppMessage) -> Void) {
        // TODO: I5 — Implement priority display queue:
        //   1. Append messages not already in `pending` (dedup by message.id).
        //   2. Sort `pending` by priority descending.
        //   3. If isShowing: return (a message is on screen; notifyDismissed() will drain the queue).
        //   4. If lastShownAt != nil && Date().timeIntervalSince(lastShownAt!) < minGap (0.5 s): wait.
        //   5. Pop the first message, set isShowing = true, call present(message).
        //   6. Repeat from step 3 after each dismiss (via notifyDismissed → evaluateAndDisplay in controller).
    }

    /// Called by the presenter when a message is dismissed.
    func notifyDismissed() {
        isShowing = false
        lastShownAt = Date()
    }
}

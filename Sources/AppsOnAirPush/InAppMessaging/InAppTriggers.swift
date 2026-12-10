import Foundation

// MARK: - InAppTriggers
//
// In-memory trigger state and display queue.
//
// Trigger kinds:
//   • APP_OPEN      — fires automatically on cold start and each foreground return.
//   • CUSTOM        — fired by host app via AppPushService.InAppMessages.addTrigger(name:value:).
//   • SESSION_TIME  — passes when current session duration >= threshold seconds.
//   • MIN_TIME_SINCE — passes when seconds since last display of this message >= threshold.
//
// A message triggers when ANY outer OR-group passes; within a group ALL conditions must pass.
// Empty triggers array → treated as [[ APP_OPEN ]] (show once per session on foreground).
//
// Display queue: one message at a time, 500 ms minimum gap between shows, deduped by ID.

final class InAppTriggers {

    // MARK: - State

    private var fired: [String: String] = [:]   // trigger name → value (from addTrigger)
    private var appOpenFired = false
    private var sessionStartedAt: Date = Date() // reset on each foreground; init = cold start

    // Display queue
    private var pending: [InAppMessage] = []
    private var isShowing = false
    private var lastShownAt: Date?
    private let minGap: TimeInterval = 0.5

    // MARK: - Trigger state

    func fireAppOpen() {
        appOpenFired = true
        sessionStartedAt = Date()
        // TODO: I9 — When session total time tracking is added, snapshot the session start
        //   here and in InAppController.start() so SESSION_TIME can measure elapsed seconds.
        //   Also update InAppEligibility.evaluate() to include sessionElapsed in session_total_time.
    }

    func addTrigger(name: String, value: String) { fired[name] = value }

    func removeTrigger(name: String) { fired.removeValue(forKey: name) }

    func clearAll() {
        fired.removeAll()
        appOpenFired = false
        // Note: sessionStartedAt is intentionally NOT reset here — the session is still running.
    }

    // MARK: - Matching

    /// Return messages from `messages` whose trigger condition is currently satisfied,
    /// sorted by priority descending.
    ///
    /// - Parameter lastShownAt: Closure returning the last display date for a message ID.
    ///   Used to evaluate MIN_TIME_SINCE triggers. Pass `eligibility.lastShownAt(for:)`.
    func match(messages: [InAppMessage], lastShownAt: (String) -> Date?) -> [InAppMessage] {
        let now = Date()
        let sessionDuration = now.timeIntervalSince(sessionStartedAt)

        let matched = messages
            .filter { matchesTriggers($0, sessionDuration: sessionDuration, lastShownAt: lastShownAt, now: now) }
            .sorted { $0.priority > $1.priority }

        // APP_OPEN fires once per foreground; reset so subsequent evaluate calls
        // (triggered by dismiss → re-evaluate) don't re-match the same messages.
        if matched.contains(where: { usesAppOpenTrigger($0) }) {
            appOpenFired = false
        }
        return matched
    }

    private func usesAppOpenTrigger(_ msg: InAppMessage) -> Bool {
        if msg.triggers.isEmpty { return true }  // empty triggers == APP_OPEN
        return msg.triggers.contains { group in group.contains { $0.kind == .appOpen } }
    }

    // MARK: - Trigger evaluation

    private func matchesTriggers(
        _ msg: InAppMessage,
        sessionDuration: TimeInterval,
        lastShownAt: (String) -> Date?,
        now: Date
    ) -> Bool {
        let groups = msg.triggers

        // Empty triggers array → behave as a single [[APP_OPEN]] group.
        if groups.isEmpty {
            return appOpenFired
        }

        // OR: message triggers if ANY group passes.
        return groups.contains { group in
            matchesGroup(group, messageId: msg.id, sessionDuration: sessionDuration,
                         lastShownAt: lastShownAt, now: now)
        }
    }

    /// AND: all conditions in the group must pass.
    private func matchesGroup(
        _ group: [InAppTrigger],
        messageId: String,
        sessionDuration: TimeInterval,
        lastShownAt: (String) -> Date?,
        now: Date
    ) -> Bool {
        group.allSatisfy { trigger in
            matchesTrigger(trigger, messageId: messageId, sessionDuration: sessionDuration,
                           lastShownAt: lastShownAt, now: now)
        }
    }

    private func matchesTrigger(
        _ trigger: InAppTrigger,
        messageId: String,
        sessionDuration: TimeInterval,
        lastShownAt: (String) -> Date?,
        now: Date
    ) -> Bool {
        switch trigger.kind {

        case .appOpen:
            return appOpenFired

        case .custom:
            return matchesCustomTrigger(trigger)

        case .sessionTime:
            // Value is minimum session duration in seconds.
            guard let threshold = trigger.value?.numericValue else { return false }
            // TODO: I9 — sessionDuration here measures time since the last foreground event
            //   (fireAppOpen). If the user stays in the app without backgrounding, this is
            //   the full session. If session continuity needs BE alignment (e.g. server-side
            //   session boundaries), revisit this calculation. BE spec ref: D9.
            return sessionDuration >= threshold

        case .minTimeSince:
            // Value is minimum seconds that must have elapsed since this message was last shown.
            guard let threshold = trigger.value?.numericValue else { return false }
            guard let last = lastShownAt(messageId) else {
                // Never shown → condition always passes.
                return true
            }
            return now.timeIntervalSince(last) >= threshold
        }
    }

    // MARK: - CUSTOM trigger operator evaluation

    private func matchesCustomTrigger(_ trigger: InAppTrigger) -> Bool {
        guard let property = trigger.property else { return false }
        let op = trigger.operator ?? "EQUAL"

        switch op {
        case "EXISTS":
            return fired[property] != nil
        case "NOT_EXISTS":
            return fired[property] == nil
        default:
            guard let firedValue = fired[property] else { return false }

            if op == "IN" {
                guard let arr = trigger.value?.arrayValue else { return false }
                return arr.contains(firedValue)
            }

            // Try numeric comparison first (fired values are strings, parse if possible).
            if let lhsNum = Double(firedValue), let rhsNum = trigger.value?.numericValue {
                return applyNumericOp(op, lhs: lhsNum, rhs: rhsNum)
            }

            // Fall back to string comparison.
            guard let rhsStr = trigger.value?.stringValue else { return false }
            switch op {
            case "EQUAL":     return firedValue == rhsStr
            case "NOT_EQUAL": return firedValue != rhsStr
            default:
                AppPushService.log("IAM trigger: unsupported string op '\(op)'", level: .warn)
                return false
            }
        }
    }

    private func applyNumericOp(_ op: String, lhs: Double, rhs: Double) -> Bool {
        switch op {
        case "EQUAL":            return lhs == rhs
        case "NOT_EQUAL":        return lhs != rhs
        case "GREATER":          return lhs > rhs
        case "GREATER_OR_EQUAL": return lhs >= rhs
        case "LESS":             return lhs < rhs
        case "LESS_OR_EQUAL":    return lhs <= rhs
        default:                 return false
        }
    }

    // MARK: - Display queue

    /// Add matched messages to the display queue (deduped by ID).
    /// Shows the highest-priority pending message if none is currently on screen.
    func enqueue(messages: [InAppMessage], present: @escaping @Sendable (InAppMessage) -> Void) {
        // Dedup: skip messages already in the queue.
        for msg in messages where !pending.contains(where: { $0.id == msg.id }) {
            pending.append(msg)
        }
        // Keep queue sorted by priority descending.
        pending.sort { $0.priority > $1.priority }

        guard !isShowing, let message = pending.first else { return }
        pending.removeFirst()
        isShowing = true

        // Consume custom triggers so the same CUSTOM-triggered message cannot
        // re-match without the host app calling addTrigger() again.
        fired.removeAll()

        // Enforce 500 ms minimum gap between consecutive shows.
        let delay: TimeInterval
        if let last = lastShownAt {
            delay = max(0, minGap - Date().timeIntervalSince(last))
        } else {
            delay = 0
        }

        // TODO: I8 — After present() is called (message is on screen), the presenter will
        //   call InAppController.notifyDisplay(messageId:), which should fire the
        //   IMPRESSION event via InAppEventQueue.enqueue(type: .impression, ...).
        //   BE spec ref: S2 POST /v1/in-app-messages/:id/impression.

        if delay > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { present(message) }
        } else {
            present(message)
        }
    }

    /// Called by the presenter when a message is dismissed.
    /// Unblocks the queue so the next pending message can be shown.
    func notifyDismissed() {
        isShowing = false
        lastShownAt = Date()
        // The InAppController re-calls evaluateAndDisplay() after this, which
        // calls enqueue() again — draining the next pending message if any.
    }
}

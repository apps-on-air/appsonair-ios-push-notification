import Foundation

// MARK: - Trigger store

/// The app's in-memory triggers (§4.4, §8.5): `addTrigger(s)`, `removeTrigger(s)`,
/// `clearTriggers`. Never saved: a new process starts with none. Each change bumps a sequence
/// number per key, so the engine can tell whether a key a message uses changed since that message
/// last showed ("re-triggered"). Main actor: the public API hops here.
@MainActor
final class IamTriggerStore {

    static let maxKeyChars = 128
    static let maxTextChars = 512

    private var values: [String: IamScalar] = [:]
    private var changedAt: [String: Int] = [:]
    private(set) var sequence = 0
    /// Told the keys that changed.
    var onChange: ((Set<String>) -> Void)?

    func snapshot() -> [String: IamScalar] { values }

    func add(_ key: String, _ value: Any) { addAll([key: value]) }

    /// Values must be text (≤ 512 chars), numbers or booleans; bad entries are skipped with a WARN.
    func addAll(_ triggers: [String: Any]) {
        var changed = Set<String>()
        for (key, raw) in triggers {
            guard let value = normalize(key, raw) else { continue }
            // Re-adding the same value is not a change (open decision 14; Android does the same).
            if values[key] == value { continue }
            values[key] = value
            sequence += 1
            changedAt[key] = sequence
            changed.insert(key)
        }
        notify(changed)
    }

    func remove(_ key: String) { removeAll([key]) }

    func removeAll(_ keys: [String]) {
        var changed = Set<String>()
        for key in keys where values.removeValue(forKey: key) != nil {
            sequence += 1
            changedAt[key] = sequence
            changed.insert(key)
        }
        notify(changed)
    }

    func clear() { removeAll(Array(values.keys)) }

    /// True when any of `keys` changed after `sequence` was read.
    func changed(since sequence: Int, keys: Set<String>) -> Bool {
        keys.contains { (changedAt[$0] ?? 0) > sequence }
    }

    private func normalize(_ key: String, _ raw: Any) -> IamScalar? {
        if key.trimmingCharacters(in: .whitespaces).isEmpty || key.count > Self.maxKeyChars {
            return reject(key, "key empty or longer than \(Self.maxKeyChars)")
        }
        guard let value = IamScalar(any: raw) else { return reject(key, "value must be text, a number or a boolean") }
        if case .string(let s) = value, s.count > Self.maxTextChars {
            return reject(key, "text longer than \(Self.maxTextChars)")
        }
        return value
    }

    private func reject(_ key: String, _ reason: String) -> IamScalar? {
        AppPushService.log("IAM: trigger \"\(key.prefix(64))\" ignored — \(reason).", level: .warn)
        return nil
    }

    private func notify(_ changed: Set<String>) {
        guard !changed.isEmpty else { return }
        onChange?(changed)
    }
}

// MARK: - Trigger evaluation

/// What the triggers are evaluated against at one moment.
struct IamTriggerContext: Sendable {
    var triggers: [String: IamScalar]
    /// Foreground time since the session started.
    var sessionElapsedMs: Int
    /// Since the last message (any) became visible; nil = none yet.
    var sinceLastShownMs: Int?
    /// This is the session's app-open check: messages with no triggers may match.
    var appOpen: Bool
}

/// `matched` now; else, when a timer could make it match, check again in `recheckInMs`.
struct IamTriggerResult: Sendable, Equatable {
    var matched: Bool
    var recheckInMs: Int? = nil
}

/// Pure trigger evaluation (§4.4, §8.5): OR between groups, AND inside a group. No triggers =
/// "on app open", matched only by the session's app-open check. SESSION_TIME and MIN_TIME_SINCE
/// count seconds with 0.3 s tolerance and honour their operator; an unmet `GREATER*` timer gives
/// a recheck time when every other condition of its group can be met by waiting.
enum IamTriggerEvaluator {

    static let timerToleranceMs = 300

    static func evaluate(_ delivery: IamDelivery, _ context: IamTriggerContext) -> IamTriggerResult {
        if delivery.isOnAppOpen { return IamTriggerResult(matched: context.appOpen) }
        var recheck: Int?
        for group in delivery.triggers {
            var allMet = true
            var waitMs = 0
            var waitable = true
            for condition in group where !holds(condition, context) {
                allMet = false
                if let wait = timeUntilHolds(condition, context) { waitMs = max(waitMs, wait) } else { waitable = false }
            }
            if allMet { return IamTriggerResult(matched: true) }
            if waitable { recheck = min(recheck ?? .max, waitMs) }
        }
        return IamTriggerResult(matched: false, recheckInMs: recheck)
    }

    static func holds(_ c: IamTriggerCondition, _ context: IamTriggerContext) -> Bool {
        switch c.kind {
        case .custom:
            return IamCompare.compare(c.op, expected: c.value, actual: c.property.flatMap { context.triggers[$0] })
        case .sessionTime:
            return timer(c, elapsedMs: context.sessionElapsedMs)
        case .minTimeSince:
            // Nothing shown yet counts as "a very long time ago".
            guard let since = context.sinceLastShownMs else { return c.op == .greater || c.op == .greaterOrEqual }
            return timer(c, elapsedMs: since)
        }
    }

    /// Milliseconds until an unmet timer condition holds by itself; nil = time won't fix it.
    private static func timeUntilHolds(_ c: IamTriggerCondition, _ context: IamTriggerContext) -> Int? {
        guard c.op == .greater || c.op == .greaterOrEqual, let seconds = c.timerSeconds else { return nil }
        let elapsed: Int
        switch c.kind {
        case .sessionTime: elapsed = context.sessionElapsedMs
        case .minTimeSince:
            guard let since = context.sinceLastShownMs else { return nil }
            elapsed = since
        case .custom: return nil
        }
        let thresholdMs = IamNum.ms(seconds: seconds)
        // GREATER needs strictly more: one millisecond past the tolerance line.
        let extra = c.op == .greater ? 1 : 0
        return max(0, thresholdMs - timerToleranceMs - elapsed + extra)
    }

    private static func timer(_ c: IamTriggerCondition, elapsedMs: Int) -> Bool {
        guard let seconds = c.timerSeconds else { return false }
        let thresholdMs = seconds * 1000
        let withTolerance = Double(elapsedMs + timerToleranceMs)
        let elapsed = Double(elapsedMs)
        switch c.op {
        case .greater: return withTolerance > thresholdMs
        case .greaterOrEqual: return withTolerance >= thresholdMs
        case .less: return elapsed < thresholdMs
        case .lessOrEqual: return elapsed <= thresholdMs
        default: return false
        }
    }
}

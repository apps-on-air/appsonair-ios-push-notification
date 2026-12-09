import Foundation

// MARK: - InAppEligibility
//
// Device-side eligibility evaluation and per-message display state.
//
// Eligibility checks (all must pass):
//   1. IAM enabled + consent given
//   2. CDN files fetched within 72 h
//   3. status == ACTIVE or SCHEDULED
//   4. start_at reached; end_at not passed
//   5. Platform list includes "ios" (or is empty)
//   6. All referenced segment IDs exist
//   7. Audience rules match this device
//   8. Frequency cap and redisplay rules allow another show

final class InAppEligibility {

    private let defaults = UserDefaults.standard

    // MARK: - Eligibility evaluation

    /// Return messages from `messages` that pass all eligibility checks.
    func evaluate(
        messages: [InAppMessage],
        segments: [InAppSegment],
        config: InAppSubscriptionConfig
    ) -> [InAppMessage] {
        // TODO: I4 — Implement all eligibility checks in order; a message fails at the first false:
        //
        //   Check 1 — Status: status == .active only (SCHEDULED messages stay hidden until start_at).
        //
        //   Check 2 — Schedule:
        //     • start_at: if present, ISO 8601 must be <= now.
        //     • end_at:   if present, ISO 8601 must be > now.
        //
        //   Check 3 — Platform: message.platforms is empty OR contains "IOS" (case-insensitive).
        //
        //   Check 4 — Bridge version: message.minBridgeVersion (default 1) <= SDK bridge version (1).
        //
        //   Check 5 — Audience:
        //     • .all         → pass.
        //     • .testDevices → config.isTestDevice must be true.
        //     • .specificPeople → message.id must be in config.specificPeopleMessageIds.
        //     • .segment     → device must match ALL segment_ids AND match NONE of excluded_segment_ids.
        //       Segment matching: OR-of-AND on InAppSegmentRule using matchesDevice(rule:config:segments:).
        //       Attributes: "tag" (config.subscriptionTags[key]), "session_count" (config.sessionCount),
        //       "session_total_time" (config.sessionTotalTime + current session seconds),
        //       "language" (Locale.current.languageCode), "app_version" (Bundle.main version string),
        //       "platform" ("IOS").
        //       Operators: EQUAL, NOT_EQUAL, GREATER, GREATER_OR_EQUAL, LESS, LESS_OR_EQUAL,
        //                  EXISTS, NOT_EXISTS, IN (value is [String]).
        //
        //   Check 6 — Redisplay / frequency cap (use InAppStorageKeys persisted counts):
        //     • nil or mode "EVERY_TIME" → always eligible.
        //     • mode "ONCE"              → wasDismissed(messageId:) must be false AND displayCount == 0.
        //     • mode "LIMITED"           → displayCount < redisplay.limit.
        //     • delay_seconds            → now - lastShownAt(messageId:) >= delay_seconds (or never shown).
        //
        //   BE spec refs: inapp.schema.json (message object), segments.schema.json (condition),
        //                 BE-SCOPE §3.8 (device-checkable attributes), D9 (session counters).
        return []
    }

    // MARK: - Display state (frequency capping)

    func displayCount(for messageId: String) -> Int {
        counts()[messageId] ?? 0
    }

    func lastShownAt(for messageId: String) -> Date? {
        guard let ts = timestamps()[messageId] else { return nil }
        return Date(timeIntervalSince1970: ts)
    }

    func wasDismissed(messageId: String) -> Bool {
        dismissed()[messageId] ?? false
    }

    func recordDisplay(messageId: String) {
        var displayCounts = counts()
        displayCounts[messageId] = (displayCounts[messageId] ?? 0) + 1
        save(displayCounts, key: InAppStorageKeys.displayCounts)

        var lastShownTimestamps = timestamps()
        lastShownTimestamps[messageId] = Date().timeIntervalSince1970
        save(lastShownTimestamps, key: InAppStorageKeys.lastShownAt)
    }

    func recordDismissal(messageId: String) {
        var dismissedMessages = dismissed()
        dismissedMessages[messageId] = true
        save(dismissedMessages, key: InAppStorageKeys.dismissedMessages)
    }

    // MARK: - Helpers

    private func counts() -> [String: Int] {
        load([String: Int].self, key: InAppStorageKeys.displayCounts) ?? [:]
    }

    private func timestamps() -> [String: Double] {
        load([String: Double].self, key: InAppStorageKeys.lastShownAt) ?? [:]
    }

    private func dismissed() -> [String: Bool] {
        load([String: Bool].self, key: InAppStorageKeys.dismissedMessages) ?? [:]
    }

    private func load<T: Decodable>(_ type: T.Type, key: String) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private func save<T: Encodable>(_ value: T, key: String) {
        if let data = try? JSONEncoder().encode(value) { defaults.set(data, forKey: key) }
    }
}

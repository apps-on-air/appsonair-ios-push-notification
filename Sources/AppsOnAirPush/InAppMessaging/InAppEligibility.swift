import Foundation

// MARK: - InAppEligibility
//
// Device-side eligibility evaluation and per-message display state.
//
// Eligibility checks (all must pass, in order):
//   1. Status == ACTIVE
//   2. Schedule: start_at reached; end_at not passed
//   3. Platform list includes "IOS" (or is empty = both)
//   4. min_bridge_version <= SDK bridge version
//   5. Audience: ALL / TEST_DEVICES / SPECIFIC_PEOPLE / SEGMENT rules
//   6. Redisplay / frequency cap

final class InAppEligibility {

    /// SDK-side bridge version. Must match the value sent in X-Iam-Bridge-Version header.
    // TODO: I9 — Read from a shared constant once the registration header is wired.
    private static let sdkBridgeVersion: Int = 1

    private let defaults = UserDefaults.standard

    // MARK: - ISO 8601 date parser

    private func parseDate(_ string: String) -> Date? {
        // ISO8601DateFormatter is not Sendable; create per-call (cheap, Foundation-cached internally).
        let dateFormatter = ISO8601DateFormatter()
        dateFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return dateFormatter.date(from: string)
    }

    // MARK: - Eligibility evaluation

    /// Return messages from `messages` that pass all eligibility checks.
    func evaluate(
        messages: [InAppMessage],
        segments: [InAppSegment],
        config: InAppSubscriptionConfig
    ) -> [InAppMessage] {
        // TODO: I9 — When S6 preview is implemented, messages received via
        //   GET /v1/in-app-messages/previews/:previewId bypass all checks below
        //   except bridge version. Add an `isPreview: Bool` flag and short-circuit here.

        let now = Date()
        let segmentMap = Dictionary(uniqueKeysWithValues: segments.map { ($0.id, $0) })

        return messages.filter { msg in
            passesStatus(msg)
                && passesSchedule(msg, now: now)
                && passesPlatform(msg)
                && passesBridgeVersion(msg)
                && passesAudience(msg, config: config, segmentMap: segmentMap)
                && passesRedisplay(msg, now: now)
        }
    }

    // MARK: - Check 1: Status

    private func passesStatus(_ msg: InAppMessage) -> Bool {
        // Only ACTIVE messages are shown on device.
        // SCHEDULED means start_at is in the future (check 2 handles that for messages
        // the backend left as SCHEDULED in the CDN file).
        msg.status == .active
    }

    // MARK: - Check 2: Schedule

    private func passesSchedule(_ msg: InAppMessage, now: Date) -> Bool {
        if let startAt = msg.startAt, let date = parseDate(startAt), date > now { return false }
        if let endAt   = msg.endAt,   let date = parseDate(endAt),   date <= now { return false }
        return true
    }

    // MARK: - Check 3: Platform

    private func passesPlatform(_ msg: InAppMessage) -> Bool {
        // Empty platforms = target all platforms (spec: "Omitted means both").
        guard !msg.platforms.isEmpty else { return true }
        return msg.platforms.contains { $0.uppercased() == "IOS" }
    }

    // MARK: - Check 4: Bridge version

    private func passesBridgeVersion(_ msg: InAppMessage) -> Bool {
        // TODO: I9 — When the BE starts sending X-Iam-Bridge-Version in
        //   the registration/session-start response, store it and read it here
        //   instead of the hardcoded constant. BE spec ref: B16, N5, §8.3.
        let required = msg.minBridgeVersion ?? 1
        return required <= Self.sdkBridgeVersion
    }

    // MARK: - Check 5: Audience

    private func passesAudience(
        _ msg: InAppMessage,
        config: InAppSubscriptionConfig,
        segmentMap: [String: InAppSegment]
    ) -> Bool {
        switch msg.audience.type {
        case .all:
            return true

        case .testDevices:
            // TODO: I9 — isTestDevice comes from the registration/session response.
            //   BE field: "isTestDevice". Stored in InAppSubscriptionConfig.isTestDevice.
            //   BE spec ref: D16, §3.6.
            return config.isTestDevice

        case .specificPeople:
            // TODO: I9 — specificPeopleMessageIds comes from the registration/session response.
            //   BE field: "specificPeopleMessageIds". Stored in config.specificPeopleMessageIds.
            //   BE spec ref: M33, M34, §3.6. No user/device IDs in public CDN files.
            return config.specificPeopleMessageIds.contains(msg.id)

        case .segment:
            // Must match ALL included segments AND match NONE of the excluded segments.
            for segId in msg.audience.segmentIds {
                guard let seg = segmentMap[segId], matchesSegment(seg, config: config) else {
                    return false
                }
            }
            for segId in msg.audience.excludedSegmentIds {
                if let seg = segmentMap[segId], matchesSegment(seg, config: config) {
                    return false
                }
            }
            return true
        }
    }

    // MARK: - Segment matching (OR-of-AND)

    private func matchesSegment(_ segment: InAppSegment, config: InAppSubscriptionConfig) -> Bool {
        // Outer array = OR groups; at least one group must fully match.
        segment.rules.contains { group in
            group.allSatisfy { rule in matchesRule(rule, config: config) }
        }
    }

    private func matchesRule(_ rule: InAppSegmentRule, config: InAppSubscriptionConfig) -> Bool {
        let op = rule.operator

        switch rule.attribute {
        case "tag":
            guard let key = rule.key else { return false }
            let tagValue = config.subscriptionTags[key]
            // TODO: I9 — Tags come from the "tags" key in the registration/session response
            //   (camelCase map). BE spec ref: D4, §8.3 config object.
            return applyOperator(op, lhsString: tagValue, rhs: rule.value)

        case "session_count":
            // TODO: I9 — sessionCount is sent by BE excluding the current session (D9).
            //   The current session's count is not added here because the SDK increments
            //   the session counter on its own after registration. If the BE changes D9,
            //   update this to include a local counter. BE spec ref: D9, §3.6.
            return applyOperator(op, lhsNumeric: Double(config.sessionCount), rhs: rule.value)

        case "session_total_time":
            // TODO: I9 — sessionTotalTime is sent by BE in whole seconds, excluding current
            //   session (D9). Current session elapsed time is tracked locally in InAppTriggers
            //   (sessionStartedAt). Add it here once InAppController passes it in.
            //   BE spec ref: D9, §3.6.
            return applyOperator(op, lhsNumeric: Double(config.sessionTotalTime), rhs: rule.value)

        case "language":
            let lang = Locale.current.languageCode ?? "en"
            return applyOperator(op, lhsString: lang, rhs: rule.value)

        case "app_version":
            let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
            // TODO: I4 — GREATER / LESS operators on version strings require semver-aware
            //   comparison ("1.10.0" > "1.9.0" fails with plain string compare). Implement
            //   semver parsing before enabling numeric operators for app_version.
            //   For now only EQUAL / NOT_EQUAL / IN are reliable.
            return applyOperator(op, lhsString: version, rhs: rule.value)

        case "platform":
            return applyOperator(op, lhsString: "IOS", rhs: rule.value)

        default:
            AppPushService.log("IAM eligibility: unknown segment attribute '\(rule.attribute)'", level: .warn)
            return false
        }
    }

    // MARK: - Operator evaluation

    private func applyOperator(_ op: String, lhsString: String?, rhs: InAppRuleValue?) -> Bool {
        switch op {
        case "EXISTS":     return lhsString != nil
        case "NOT_EXISTS": return lhsString == nil
        case "IN":
            guard let lhs = lhsString, let arr = rhs?.arrayValue else { return false }
            return arr.contains(lhs)
        default:
            guard let lhs = lhsString else { return false }
            // Try numeric path if the rule value is numeric
            if let lhsNum = Double(lhs), let rhsNum = rhs?.numericValue {
                return applyNumericOp(op, lhs: lhsNum, rhs: rhsNum)
            }
            guard let rhsStr = rhs?.stringValue else { return false }
            switch op {
            case "EQUAL":     return lhs == rhsStr
            case "NOT_EQUAL": return lhs != rhsStr
            default:          return false
            }
        }
    }

    private func applyOperator(_ op: String, lhsNumeric: Double?, rhs: InAppRuleValue?) -> Bool {
        switch op {
        case "EXISTS":     return true
        case "NOT_EXISTS": return false
        default:
            guard let lhs = lhsNumeric, let rhsNum = rhs?.numericValue else { return false }
            return applyNumericOp(op, lhs: lhs, rhs: rhsNum)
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

    // MARK: - Check 6: Redisplay / frequency cap

    private func passesRedisplay(_ msg: InAppMessage, now: Date) -> Bool {
        guard let redisplay = msg.redisplay else {
            // No redisplay rule → spec default is ONCE (not unlimited).
            return displayCount(for: msg.id) == 0
        }

        switch redisplay.mode {
        case "ONCE":
            // Show at most once regardless of dismissal path.
            return displayCount(for: msg.id) == 0

        case "LIMITED":
            guard let limit = redisplay.limit else { return true }
            guard displayCount(for: msg.id) < limit else { return false }
            // Also enforce inter-show delay if specified.
            return passesDelay(redisplay.delaySeconds, messageId: msg.id, now: now)

        case "EVERY_TIME":
            // Unlimited shows, but honour delay between consecutive shows.
            return passesDelay(redisplay.delaySeconds, messageId: msg.id, now: now)

        default:
            AppPushService.log("IAM eligibility: unknown redisplay mode '\(redisplay.mode)'", level: .warn)
            return true
        }
    }

    private func passesDelay(_ delaySeconds: Double?, messageId: String, now: Date) -> Bool {
        guard let delay = delaySeconds, let last = lastShownAt(for: messageId) else { return true }
        return now.timeIntervalSince(last) >= delay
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

    // MARK: - Persistence helpers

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

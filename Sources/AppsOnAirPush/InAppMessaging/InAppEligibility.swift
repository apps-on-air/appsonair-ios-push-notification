import Foundation

// MARK: - Snapshot

/// Everything IAM decides from, as one immutable value: the config and the two saved CDN files
/// (§8.4). Swapped whole, so a reader never sees a half-updated state.
struct IamSnapshot: Sendable, Equatable {
    var config = IamSubscriptionConfig()
    var segments: IamCachedCdnFile? = nil
    var messages: IamCachedCdnFile? = nil
    /// Language of `messages`: the first of the fallback chain that had a file.
    var messagesLanguage: String? = nil
    /// Server time minus device time from the last CDN `Date` header (item 21).
    var clockOffsetMs = 0

    static let staleLimitMs = 72 * 60 * 60 * 1000

    /// Both files were checked successfully within the last 72 h (M27).
    func isFresh(nowMs: Int) -> Bool {
        guard let segmentsFetchedMs = segments?.meta.fetchedAtMs, let messagesFetchedMs = messages?.meta.fetchedAtMs else { return false }
        return nowMs - min(segmentsFetchedMs, messagesFetchedMs) <= Self.staleLimitMs
    }
}

// MARK: - Display state

/// Display counters per install (§8.4, §8.5): how often and when each message became visible,
/// and when any did (for `MIN_TIME_SINCE`). One backup-excluded `state.json` in the IAM folder;
/// not changed by login, logout or a new subscription. Counted only when a message was actually
/// visible. Entries are pruned only after 90 days absent from every messages file, so a paused
/// message comes back with its counters (M8, M13, M23).
@MainActor
final class IamDisplayState {

    struct Entry: Equatable {
        var count: Int
        var lastShownMs: Int
        var clicked = false
        var lastPublishedMs: Int
    }

    static let pruneAfterMs = 90 * 24 * 60 * 60 * 1000
    private static let publishedRefreshMs = 24 * 60 * 60 * 1000

    private let url: URL?
    private var entries: [String: Entry] = [:]
    /// Wall-clock time the last message (any) became visible; nil = never on this install.
    private(set) var lastShownAnyMs: Int?

    static let legacyCountsKey = "com.appsonair.iam.displayCounts"
    static let legacyLastShownKey = "com.appsonair.iam.lastShownAt"

    /// `legacy`: where builds before `state.json` kept their counters (item 80). Read once,
    /// when no `state.json` exists yet, and deleted only once `state.json` was written (item 86):
    /// a failed write keeps them for the next launch.
    init(dir: URL?, legacy: UserDefaults? = .standard) {
        url = dir?.appendingPathComponent("state.json")
        if let url, let legacy {
            if FileManager.default.fileExists(atPath: url.path) {
                // state.json holds the counters: old keys left by an earlier failed write go.
                Self.removeLegacy(legacy)
            } else {
                migrate(from: legacy)
            }
        }
        load()
    }

    /// Set when migrated counters could not be written yet: the first save that succeeds
    /// removes the old keys (item 86).
    private var legacyPendingRemoval: UserDefaults?

    private static func removeLegacy(_ defaults: UserDefaults) {
        defaults.removeObject(forKey: legacyCountsKey)
        defaults.removeObject(forKey: legacyLastShownKey)
    }

    /// Old format: `[id: count]` and `[id: epoch seconds]`, each JSON-encoded `Data`.
    private func migrate(from defaults: UserDefaults) {
        let removeLegacy = { Self.removeLegacy(defaults) }
        let counts = defaults.data(forKey: Self.legacyCountsKey).flatMap { try? JSONDecoder().decode([String: Int].self, from: $0) } ?? [:]
        guard !counts.isEmpty else { return removeLegacy() }
        let shown = defaults.data(forKey: Self.legacyLastShownKey).flatMap { try? JSONDecoder().decode([String: Double].self, from: $0) } ?? [:]
        let now = iamWallClockMs()
        for (id, count) in counts where count > 0 {
            let last = shown[id].flatMap { IamNum.int($0 * 1000) } ?? now
            entries[id] = Entry(count: count, lastShownMs: last, lastPublishedMs: now)
        }
        lastShownAnyMs = entries.values.map(\.lastShownMs).max()
        legacyPendingRemoval = defaults
        guard save() else {
            AppPushService.log("IAM: could not write state.json — old display counters kept until it can be.", level: .warn)
            return
        }
        AppPushService.log("IAM: display counters of \(entries.count) message(s) moved to state.json.", level: .info)
    }

    subscript(id: String) -> Entry? { entries[id] }

    func recordShown(_ id: String, nowMs: Int) {
        let previous = entries[id]
        entries[id] = Entry(count: (previous?.count ?? 0) + 1, lastShownMs: nowMs, clicked: previous?.clicked ?? false, lastPublishedMs: nowMs)
        lastShownAnyMs = nowMs
        save()
    }

    /// Records a click; true when it is the first on this install.
    @discardableResult
    func markClicked(_ id: String) -> Bool {
        guard var entry = entries[id], !entry.clicked else { return false }
        entry.clicked = true
        entries[id] = entry
        save()
        return true
    }

    /// Whether redisplay allows another display now (§4.4).
    func allows(_ id: String, _ redisplay: IamRedisplay, nowMs: Int) -> Bool {
        guard let entry = entries[id] else { return true }
        let gapPassed = nowMs.subtractingReportingOverflow(entry.lastShownMs).partialValue >= IamNum.ms(seconds: redisplay.delaySeconds)
        switch redisplay.mode {
        case .once: return false
        case .everyTime: return gapPassed
        case .limited: return entry.count < redisplay.limit && gapPassed
        }
    }

    /// A messages file was loaded with `ids`. Counters of messages missing from it are kept.
    func notePublished(_ ids: Set<String>, nowMs: Int) {
        var changed = false
        for id in ids {
            guard var entry = entries[id], nowMs - entry.lastPublishedMs > Self.publishedRefreshMs else { continue }
            entry.lastPublishedMs = nowMs
            entries[id] = entry
            changed = true
        }
        let before = entries.count
        entries = entries.filter { nowMs - $0.value.lastPublishedMs <= Self.pruneAfterMs }
        if entries.count != before { changed = true }
        if changed { save() }
    }

    private func load() {
        guard let url, let data = try? Data(contentsOf: url) else { return }
        guard let json = IamJSON.parse(data)?.object else {
            AppPushService.log("IAM: display counters unreadable — starting fresh.", level: .warn)
            return
        }
        lastShownAnyMs = json["last_shown_any_ms"]?.int.flatMap { $0 > 0 ? $0 : nil }
        for (id, raw) in json["messages"]?.object ?? [:] {
            guard let count = raw["count"]?.int, let last = raw["last_shown_ms"]?.int else { continue }
            entries[id] = Entry(count: count, lastShownMs: last, clicked: raw["clicked"]?.bool ?? false,
                                lastPublishedMs: raw["last_published_ms"]?.int ?? last)
        }
    }

    @discardableResult
    private func save() -> Bool {
        guard let url else { return false }
        var messages: [String: IamJSON] = [:]
        for (id, e) in entries {
            messages[id] = .object([
                "count": .int(e.count), "last_shown_ms": .int(e.lastShownMs),
                "clicked": .bool(e.clicked), "last_published_ms": .int(e.lastPublishedMs),
            ])
        }
        var obj: [String: IamJSON] = ["v": .int(1), "messages": .object(messages)]
        if let any = lastShownAnyMs { obj["last_shown_any_ms"] = .int(any) }
        let written = IamStorage.write(IamJSON.object(obj).jsonData, to: url)
        if written, let legacy = legacyPendingRemoval {
            legacyPendingRemoval = nil
            Self.removeLegacy(legacy)
        }
        return written
    }
}

// MARK: - Eligibility

/// Times one eligibility check runs at.
struct IamClock: Sendable {
    /// Device wall clock, for the display counters and the 72 h limit.
    var deviceMs: Int
    /// Device clock corrected by the CDN `Date` offset, for `start_at` / `end_at`.
    var serverMs: Int
    /// Foreground time of the current session, added to `session_total_time`.
    var sessionElapsedMs = 0
}

/// The device facts segment rules read that are not in the snapshot.
struct IamDeviceFacts: Sendable {
    var tags: [String: String] = [:]
    var language = ""
    var appVersion = ""
}

/// Whether a message may show now, ignoring triggers (§8.4). Nil = yes; otherwise the reason.
@MainActor
protocol IamEligibility: AnyObject {
    func check(_ message: IamMessage, _ snapshot: IamSnapshot, _ clock: IamClock) -> String?
}

/// The full check of §8.4, in order: IAM on and consent → both files checked within 72 h →
/// schedule (server-corrected clock; ACTIVE and SCHEDULED alike, item 25) → platform → every
/// referenced segment exists (else skip, WARN once) → audience → redisplay.
///
/// Audiences (M32, M33): `ALL` minus excluded segments; `SEGMENT` when **any** included segment
/// matches and no excluded one does (an empty list matches no one); `SPECIFIC_PEOPLE` when the
/// message id is in `specificPeopleMessageIds`; `TEST_DEVICES` on a test device.
@MainActor
final class IamDeviceEligibility: IamEligibility {

    private let state: IamDisplayState
    private let consent: () -> Bool
    private let facts: () -> IamDeviceFacts
    private let warn: (String) -> Void

    private var segmentsFrom: IamCdnFileMeta?
    private var segments = IamSegments.empty
    private var warnedMissing = Set<String>()

    init(state: IamDisplayState, consent: @escaping () -> Bool, facts: @escaping () -> IamDeviceFacts = { IamDeviceFacts() },
         warn: @escaping (String) -> Void = { _ in }) {
        self.state = state
        self.consent = consent
        self.facts = facts
        self.warn = warn
    }

    func check(_ message: IamMessage, _ snapshot: IamSnapshot, _ clock: IamClock) -> String? {
        let d = message.delivery
        if !snapshot.config.isIAMEnabled { return "IAM is off" }
        if !consent() { return "no consent" }
        if !snapshot.isFresh(nowMs: clock.deviceMs) { return "files not checked within 72 h" }
        if let start = d.startAtMs, clock.serverMs < start { return "starts later" }
        if let end = d.endAtMs, clock.serverMs >= end { return "ended" }
        if !d.platforms.isEmpty && !d.platforms.contains(IamUserContext.platform) { return "not for iOS" }
        if let reason = audience(message, snapshot, clock) { return reason }
        if !state.allows(message.id, d.redisplay, nowMs: clock.deviceMs) { return "redisplay limit or delay" }
        return nil
    }

    private func audience(_ message: IamMessage, _ snapshot: IamSnapshot, _ clock: IamClock) -> String? {
        let a = message.delivery.audience
        let config = snapshot.config
        switch a.type {
        case .testDevices:
            return config.isTestDevice ? nil : "not a test device"
        case .specificPeople:
            return config.specificPeopleMessageIds.contains(message.id) ? nil : "not in the specific people list"
        case .all, .segment:
            let included = a.type == .segment ? a.segmentIds : []
            if a.type == .segment && included.isEmpty { return "no segment to match" }
            let all = segmentsOf(snapshot)
            let missing = (included + a.excludedSegmentIds).filter { all[$0] == nil }
            if !missing.isEmpty {
                if warnedMissing.insert("\(message.id):\(missing.joined(separator: ","))").inserted {
                    warn("in-app message \(message.id) skipped: segment \(missing.joined(separator: ", ")) is not in segments.json")
                }
                return "segment missing"
            }
            let user = userContext(snapshot, clock)
            func matches(_ id: String) -> Bool { all[id].map { IamSegmentEvaluator.matches($0, user) } ?? false }
            if !included.isEmpty && !included.contains(where: matches) { return "not in a segment" }
            if a.excludedSegmentIds.contains(where: matches) { return "in an excluded segment" }
            return nil
        }
    }

    private func segmentsOf(_ snapshot: IamSnapshot) -> IamSegments {
        let file = snapshot.segments
        if file?.meta != segmentsFrom || (file == nil) != (segmentsFrom == nil) {
            var problems: [String] = []
            segments = IamSegmentParser.parse(file?.json, problems: &problems)
            segmentsFrom = file?.meta
            warnedMissing.removeAll()
            if !problems.isEmpty { warn("segments file — \(problems.joined(separator: "; "))") }
        }
        return segments
    }

    private func userContext(_ snapshot: IamSnapshot, _ clock: IamClock) -> IamUserContext {
        let f = facts()
        var user = IamUserContext()
        user.tags = f.tags
        // The backend counts exclude the current session; the device adds it (D9, item 28).
        user.sessionCount = snapshot.config.sessionCount + 1
        user.sessionTotalTimeSec = snapshot.config.sessionTotalTimeSec + clock.sessionElapsedMs / 1000
        user.language = f.language
        user.appVersion = f.appVersion
        return user
    }
}

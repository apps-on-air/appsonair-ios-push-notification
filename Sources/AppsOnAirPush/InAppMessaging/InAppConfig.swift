import Foundation

// MARK: - Storage folder

/// Where IAM keeps its files: `Application Support/appsonair_iam/`, excluded from backup. The
/// config, CDN files, display counters and events belong to this install and must not be
/// restored onto another device, and must not be purged the way `Caches` is.
enum IamStorage {

    static let dirName = "appsonair_iam"

    /// Created on first use. Nil only if the file system refuses.
    static func directory(base: URL? = nil) -> URL? {
        let fm = FileManager.default
        guard let root = base ?? fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        var dir = root.appendingPathComponent(dirName, isDirectory: true)
        if !fm.fileExists(atPath: dir.path) {
            do {
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            } catch {
                AppPushService.log("IAM: cannot create \(dir.path) — \(error.localizedDescription)", level: .warn)
                return nil
            }
        }
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? dir.setResourceValues(values)
        return dir
    }

    /// Writes `data` atomically (temp file + rename). False on failure.
    @discardableResult
    static func write(_ data: Data, to url: URL) -> Bool {
        do {
            try data.write(to: url, options: [.atomic])
            return true
        } catch {
            AppPushService.log("IAM: cannot write \(url.lastPathComponent) — \(error.localizedDescription)", level: .warn)
            return false
        }
    }
}

// MARK: - Subscription config

/// The in-app messaging settings from the last registration or session start response (§4.5).
/// Immutable: a new response produces a new value that replaces this one whole.
struct IamSubscriptionConfig: Sendable, Equatable {
    /// False: show nothing, including saved messages (M23). Fails closed when never received.
    var isIAMEnabled = false
    var isPushEnabled = true
    /// CDN hosts in the backend's priority order, bare hostnames (M26).
    var cdnDomains: [String] = []
    /// Sessions so far, excluding the current one (D9).
    var sessionCount = 0
    /// Total time in app so far, in seconds, excluding the current session (D9).
    var sessionTotalTimeSec = 0
    var isTestDevice = false
    /// Ids of SPECIFIC_PEOPLE messages that include this device's user (M33).
    var specificPeopleMessageIds: Set<String> = []
    /// When this config was received, epoch ms; 0 when never received.
    var receivedAtMs = 0

    var isReceived: Bool { receivedAtMs > 0 }

    static let keyIamEnabled = "isInAppMessagingEnabled"
    static let keyPushEnabled = "isPushEnabled"
    static let keyCdnDomains = "cdnDomains"
    static let keySessionCount = "sessionCount"
    static let keySessionTotalTime = "sessionTotalTime"
    static let keyTestDevice = "isTestDevice"
    static let keySpecificPeople = "specificPeopleMessageIds"
    static let keyReceivedAt = "receivedAtMs"

    func toJSON() -> IamJSON {
        .object([
            Self.keyIamEnabled: .bool(isIAMEnabled),
            Self.keyPushEnabled: .bool(isPushEnabled),
            Self.keyCdnDomains: .array(cdnDomains.map { .string($0) }),
            Self.keySessionCount: .int(sessionCount),
            Self.keySessionTotalTime: .int(sessionTotalTimeSec),
            Self.keyTestDevice: .bool(isTestDevice),
            Self.keySpecificPeople: .array(specificPeopleMessageIds.sorted().map { .string($0) }),
            Self.keyReceivedAt: .int(receivedAtMs),
        ])
    }
}

/// Reads the IAM fields of a response strictly, one field at a time (§4.5). A field that is
/// missing, has the wrong JSON type, or holds no valid value keeps the previous value for that
/// field and is reported in `warnings`. Nothing is coerced: `"true"` is not a boolean.
enum SubscriptionConfigParser {

    struct Result: Sendable {
        let config: IamSubscriptionConfig
        let warnings: [String]
    }

    static let maxCdnDomains = 10
    static let maxSpecificPeopleIds = 1000

    // RFC 1123 hostname with at least one dot. No scheme, port, path, userinfo or IP literal.
    private static let hostname = try! NSRegularExpression(
        pattern: "^(?=.{1,253}$)(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\\.)+[a-z](?:[a-z0-9-]{0,61}[a-z0-9])?$"
    )

    static func isHostname(_ s: String) -> Bool {
        hostname.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }

    /// Without the flag the backend could not build the config (§8.3): keep the saved one.
    static func hasConfig(_ body: [String: IamJSON]) -> Bool { body[IamSubscriptionConfig.keyIamEnabled] != nil }

    static func parse(_ body: [String: IamJSON], previous: IamSubscriptionConfig, nowMs: Int) -> Result {
        var warnings: [String] = []
        typealias K = IamSubscriptionConfig

        func boolean(_ key: String, _ fallback: Bool) -> Bool {
            guard let v = body[key] else { warnings.append("\(key) missing"); return fallback }
            guard let b = v.bool else { warnings.append("\(key) is not a boolean (\(v.jsonString))"); return fallback }
            return b
        }
        func count(_ key: String, _ fallback: Int) -> Int {
            guard let v = body[key] else { warnings.append("\(key) missing"); return fallback }
            let n: Int?
            switch v {
            case .int(let i): n = i
            case .double(let d): n = (d.rounded() == d && d >= 0 && d <= 9.007199254740991e15) ? Int(d) : nil
            default: n = nil
            }
            guard let n, n >= 0 else { warnings.append("\(key) is not a non-negative integer (\(v.jsonString))"); return fallback }
            return n
        }

        var config = IamSubscriptionConfig()
        config.isIAMEnabled = boolean(K.keyIamEnabled, previous.isIAMEnabled)
        config.isPushEnabled = boolean(K.keyPushEnabled, previous.isPushEnabled)
        config.cdnDomains = parseDomains(body, &warnings) ?? previous.cdnDomains
        config.sessionCount = count(K.keySessionCount, previous.sessionCount)
        config.sessionTotalTimeSec = count(K.keySessionTotalTime, previous.sessionTotalTimeSec)
        config.isTestDevice = boolean(K.keyTestDevice, previous.isTestDevice)
        config.specificPeopleMessageIds = parseIds(body, &warnings) ?? previous.specificPeopleMessageIds
        config.receivedAtMs = nowMs
        return Result(config: config, warnings: warnings)
    }

    /// Valid hosts in order, lower case, deduped, at most 10; nil (keep previous) when missing,
    /// not an array, or none valid.
    private static func parseDomains(_ body: [String: IamJSON], _ warnings: inout [String]) -> [String]? {
        let key = IamSubscriptionConfig.keyCdnDomains
        guard let raw = body[key] else { warnings.append("\(key) missing"); return nil }
        guard let arr = raw.array else { warnings.append("\(key) is not an array"); return nil }
        var out: [String] = []
        for (i, item) in arr.enumerated() {
            guard let host = item.string?.trimmingCharacters(in: .whitespaces).lowercased(), isHostname(host) else {
                warnings.append("\(key)[\(i)] is not a valid host (\(item.jsonString)) — skipped")
                continue
            }
            if out.contains(host) { continue }
            if out.count == maxCdnDomains {
                warnings.append("\(key) has more than \(maxCdnDomains) hosts — the rest ignored")
                break
            }
            out.append(host)
        }
        if out.isEmpty { warnings.append("\(key) has no valid host"); return nil }
        return out
    }

    /// Non-blank string ids; nil (keep previous) when missing or not an array. An empty array is valid.
    private static func parseIds(_ body: [String: IamJSON], _ warnings: inout [String]) -> Set<String>? {
        let key = IamSubscriptionConfig.keySpecificPeople
        guard let raw = body[key] else { warnings.append("\(key) missing"); return nil }
        guard let arr = raw.array else { warnings.append("\(key) is not an array"); return nil }
        var out = Set<String>()
        for (i, item) in arr.enumerated() {
            guard let id = item.nonBlankString else { warnings.append("\(key)[\(i)] is not an id (\(item.jsonString)) — skipped"); continue }
            if out.count == maxSpecificPeopleIds {
                warnings.append("\(key) has more than \(maxSpecificPeopleIds) ids — the rest ignored")
                break
            }
            out.insert(id)
        }
        return out
    }

    /// Reads a config saved by `toJSON()`; nil when damaged.
    static func fromSaved(_ json: [String: IamJSON]) -> IamSubscriptionConfig? {
        typealias K = IamSubscriptionConfig
        guard let enabled = json[K.keyIamEnabled]?.bool,
              let push = json[K.keyPushEnabled]?.bool,
              let domains = json[K.keyCdnDomains]?.array,
              let count = json[K.keySessionCount]?.int,
              let total = json[K.keySessionTotalTime]?.int,
              let test = json[K.keyTestDevice]?.bool,
              let people = json[K.keySpecificPeople]?.array,
              let received = json[K.keyReceivedAt]?.int else { return nil }
        var c = IamSubscriptionConfig()
        c.isIAMEnabled = enabled
        c.isPushEnabled = push
        c.cdnDomains = domains.compactMap { $0.string }.filter(isHostname)
        c.sessionCount = count
        c.sessionTotalTimeSec = total
        c.isTestDevice = test
        c.specificPeopleMessageIds = Set(people.compactMap { $0.string })
        c.receivedAtMs = received
        return c
    }
}

// MARK: - Config store

/// Keeps the last config across launches as one file written atomically, so the flags, the
/// domains and the user context always change together. Tied to the app id: a build pointed at
/// another app never reuses this one's config.
struct IamConfigStore: Sendable {

    private static let fileName = "config.json"
    private static let keyAppId = "appId"
    private static let legacyKeys = [
        "com.appsonair.iam.isEnabled", "com.appsonair.iam.appId", "com.appsonair.iam.cdnDomains",
        "com.appsonair.iam.subscriptionTags", "com.appsonair.iam.sessionCount", "com.appsonair.iam.sessionTotalTime",
        "com.appsonair.iam.isTestDevice", "com.appsonair.iam.specificPeopleMessageIds",
        "com.appsonair.iam.segmentsFileMeta", "com.appsonair.iam.messagesFileMeta",
        // displayCounts / lastShownAt are removed by IamDisplayState once state.json holds them.
        "com.appsonair.iam.dismissedMessages", "com.appsonair.iam.pendingEvents",
        "com.appsonair.iam.activeDisplayIds",
    ]

    let dir: URL?
    let appId: String

    private var url: URL? { dir?.appendingPathComponent(Self.fileName) }

    func load() -> IamSubscriptionConfig? {
        guard let url, let data = try? Data(contentsOf: url) else { return nil }
        guard let json = IamJSON.parse(data)?.object else {
            AppPushService.log("IAM: saved config unreadable — ignored.", level: .warn)
            return nil
        }
        guard json[Self.keyAppId]?.string == appId else {
            AppPushService.log("IAM: saved config belongs to another app id — ignored.", level: .warn)
            return nil
        }
        guard let config = SubscriptionConfigParser.fromSaved(json) else {
            AppPushService.log("IAM: saved config damaged — ignored.", level: .warn)
            return nil
        }
        return config
    }

    /// A saved config exists and names another app id.
    func belongsToOtherApp() -> Bool {
        guard let url, let data = try? Data(contentsOf: url),
              let saved = IamJSON.parse(data)?.object?[Self.keyAppId]?.string else { return false }
        return saved != appId
    }

    func remove() {
        if let url { try? FileManager.default.removeItem(at: url) }
    }

    @discardableResult
    func save(_ config: IamSubscriptionConfig) -> Bool {
        guard let url, var obj = config.toJSON().object else { return false }
        obj[Self.keyAppId] = .string(appId)
        return IamStorage.write(IamJSON.object(obj).jsonData, to: url)
    }

    /// The UserDefaults keys used before the config moved to one file. Removed on start.
    static func removeLegacyDefaults(_ defaults: UserDefaults = .standard) {
        legacyKeys.forEach { defaults.removeObject(forKey: $0) }
    }
}

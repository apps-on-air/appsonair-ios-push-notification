import Foundation

// MARK: - Segments (segment/segments.json v1)

enum IamSegmentAttribute: String, Sendable {
    case tag = "tag"
    case sessionCount = "session_count"
    case sessionTotalTime = "session_total_time"
    case language = "language"
    case appVersion = "app_version"
    case platform = "platform"
}

/// One segment condition. `key` is the tag name (tag only).
struct IamSegmentCondition: Sendable, Equatable {
    let attribute: IamSegmentAttribute
    let op: IamOperator
    var key: String? = nil
    var value: IamRuleValue? = nil
}

/// One segment: OR between `rules` groups, AND inside a group.
struct IamSegment: Sendable, Equatable {
    let id: String
    let rules: [[IamSegmentCondition]]
}

/// Every readable segment of the saved file, by id.
struct IamSegments: Sendable {
    let byId: [String: IamSegment]
    subscript(id: String) -> IamSegment? { byId[id] }
    static let empty = IamSegments(byId: [:])
}

/// What segment rules are evaluated against at one moment.
struct IamUserContext: Sendable {
    /// The user's live tags, as set with `User.addTag(s)` (M28).
    var tags: [String: String] = [:]
    /// The backend's count plus the current session (D9).
    var sessionCount = 0
    /// Seconds: the backend's total plus the current session so far.
    var sessionTotalTimeSec = 0
    /// Lower case, `-` separated ("pt-br").
    var language = ""
    /// `CFBundleShortVersionString` of the host app.
    var appVersion = ""
    var platform = IamUserContext.platform

    static let platform = "IOS"
}

/// Reads `segment/segments.json`. A segment that can't be read in full is left out, so messages
/// that name it are skipped (fail closed) rather than shown to the wrong people.
enum IamSegmentParser {

    private static let maxGroups = 10
    private static let maxConditions = 10
    private static let maxInValues = 50

    static func parse(_ json: IamJSON?, problems: inout [String]) -> IamSegments {
        guard let arr = json?["segments"]?.array else { return .empty }
        var out: [String: IamSegment] = [:]
        for (i, item) in arr.enumerated() {
            guard let obj = item.object else { problems.append("segments[\(i)] is not an object"); continue }
            guard let id = obj["id"]?.nonBlankString else { problems.append("segments[\(i)]: id missing"); continue }
            guard let rules = parseRules(id, obj["rules"], problems: &problems) else { continue }
            if out[id] != nil { problems.append("segment \(id): duplicate dropped"); continue }
            out[id] = IamSegment(id: id, rules: rules)
        }
        return IamSegments(byId: out)
    }

    private static func parseRules(_ id: String, _ raw: IamJSON?, problems: inout [String]) -> [[IamSegmentCondition]]? {
        guard let groups = raw?.array else { problems.append("segment \(id): rules is not a list"); return nil }
        guard (1...maxGroups).contains(groups.count) else {
            problems.append("segment \(id): needs 1–\(maxGroups) rule groups"); return nil
        }
        var out: [[IamSegmentCondition]] = []
        for (g, rawGroup) in groups.enumerated() {
            guard let group = rawGroup.array, (1...maxConditions).contains(group.count) else {
                problems.append("segment \(id): rules[\(g)] needs 1–\(maxConditions) conditions"); return nil
            }
            var conditions: [IamSegmentCondition] = []
            for (c, rawCondition) in group.enumerated() {
                guard let condition = rawCondition.object.flatMap(parseCondition) else {
                    problems.append("segment \(id): rules[\(g)][\(c)] can't be read"); return nil
                }
                conditions.append(condition)
            }
            out.append(conditions)
        }
        return out
    }

    private static func parseCondition(_ json: [String: IamJSON]) -> IamSegmentCondition? {
        guard let attribute = json["attribute"]?.string.flatMap(IamSegmentAttribute.init(rawValue:)),
              let op = json["operator"]?.string.flatMap(IamOperator.init(rawValue:)) else { return nil }
        let key = json["key"]?.nonBlankString
        if (attribute == .tag) != (key != nil) { return nil }
        if op.isPresence && attribute != .tag { return nil }
        let value: IamRuleValue?
        switch IamDeliveryParser.ruleValue(json["value"], op: op, maxList: maxInValues) {
        case .invalid: return nil
        case .absent: value = nil
        case .value(let v): value = v
        }
        if case .list(let l) = value, l.isEmpty { return nil }
        if op.isPresence != (value == nil) { return nil }
        let isList: Bool = { if case .list = value { return true }; return false }()
        if (op == .in) != isList { return nil }
        return IamSegmentCondition(attribute: attribute, op: op, key: key, value: value)
    }
}

/// Pure segment evaluation: OR between groups, AND inside. Tags, session count and session time
/// compare like CUSTOM triggers ([IamCompare]). Language matches a whole tag or, for a value
/// without a region, any region of it ("es" matches "es-mx"; `_` reads as `-`). App versions
/// compare as dotted numbers ("1.10" > "1.9"). Platform compares without case.
enum IamSegmentEvaluator {

    static func matches(_ segment: IamSegment, _ user: IamUserContext) -> Bool {
        segment.rules.contains { group in group.allSatisfy { holds($0, user) } }
    }

    static func holds(_ c: IamSegmentCondition, _ user: IamUserContext) -> Bool {
        switch c.attribute {
        case .tag:
            return IamCompare.compare(c.op, expected: c.value, actual: c.key.flatMap { user.tags[$0] }.map { .string($0) })
        case .sessionCount:
            return IamCompare.compare(c.op, expected: c.value, actual: .number(Double(user.sessionCount)))
        case .sessionTotalTime:
            return IamCompare.compare(c.op, expected: c.value, actual: .number(Double(user.sessionTotalTimeSec)))
        case .language:
            return textLike(c) { languageMatches($0, device: user.language) }
        case .platform:
            return textLike(c) { $0.caseInsensitiveCompare(user.platform) == .orderedSame }
        case .appVersion:
            return appVersion(c, actual: user.appVersion)
        }
    }

    /// EQUAL / NOT_EQUAL / IN with `same`; ordering means nothing here.
    private static func textLike(_ c: IamSegmentCondition, _ same: (String) -> Bool) -> Bool {
        switch (c.op, c.value) {
        case (.equal, .scalar(.string(let s))?): return same(s)
        case (.notEqual, .scalar(.string(let s))?): return !same(s)
        case (.in, .list(let l)?): return l.contains { if case .string(let s) = $0 { return same(s) }; return false }
        default: return false
        }
    }

    static func languageMatches(_ expected: String, device: String) -> Bool {
        let want = expected.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "_", with: "-").lowercased()
        let have = device.replacingOccurrences(of: "_", with: "-").lowercased()
        if want.isEmpty || have.isEmpty { return false }
        if have == want { return true }
        return !want.contains("-") && have.split(separator: "-").first.map(String.init) == want
    }

    private static func appVersion(_ c: IamSegmentCondition, actual: String) -> Bool {
        if actual.trimmingCharacters(in: .whitespaces).isEmpty { return false }
        func cmp(_ s: IamScalar) -> Int? { versionText(s).flatMap { compareVersions(actual, $0) } }
        if c.op == .in {
            guard case .list(let l)? = c.value else { return false }
            return l.contains { cmp($0) == 0 }
        }
        guard case .scalar(let s)? = c.value, let r = cmp(s) else { return false }
        switch c.op {
        case .equal: return r == 0
        case .notEqual: return r != 0
        case .greater: return r > 0
        case .greaterOrEqual: return r >= 0
        case .less: return r < 0
        case .lessOrEqual: return r <= 0
        default: return false
        }
    }

    /// A console number 2 or 2.5 reads as "2" / "2.5".
    private static func versionText(_ v: IamScalar) -> String? {
        switch v {
        case .string(let s): return s
        case .number(let d): return IamCompare.text(of: .number(d))
        case .bool: return nil
        }
    }

    /// Dotted numeric versions part by part, missing parts as 0; a suffix after the numbers
    /// ("1.2.0-beta") is ignored. Nil when either side is not a dotted number, except that equal
    /// text is still equal.
    static func compareVersions(_ a: String, _ b: String) -> Int? {
        guard let pa = numericParts(a), let pb = numericParts(b) else {
            return a.trimmingCharacters(in: .whitespaces) == b.trimmingCharacters(in: .whitespaces) ? 0 : nil
        }
        for i in 0..<max(pa.count, pb.count) {
            let x = i < pa.count ? pa[i] : 0
            let y = i < pb.count ? pb[i] : 0
            if x != y { return x < y ? -1 : 1 }
        }
        return 0
    }

    private static let versionRegex = try! NSRegularExpression(pattern: "^\\s*v?(\\d+(?:\\.\\d+)*)")

    private static func numericParts(_ versionString: String) -> [Int]? {
        let range = NSRange(versionString.startIndex..., in: versionString)
        guard let match = versionRegex.firstMatch(in: versionString, range: range),
              let capturedRange = Range(match.range(at: 1), in: versionString) else { return nil }
        var out: [Int] = []
        for part in versionString[capturedRange].split(separator: ".") {
            guard let n = Int(part) else { return nil }
            out.append(n)
        }
        return out
    }
}

// MARK: - Shared comparison (triggers and segment rules)

/// `actual` against the console's `expected` value with `op`. Comparisons follow the console
/// value's type: a number compares numbers (text that parses as a number counts), a boolean
/// compares booleans (text "true" / "false" counts), anything else compares text. A missing value
/// only satisfies `NOT_EXISTS`. Ordering only makes sense between numbers.
enum IamCompare {

    static func compare(_ op: IamOperator, expected: IamRuleValue?, actual: IamScalar?) -> Bool {
        switch op {
        case .exists: return actual != nil
        case .notExists: return actual == nil
        default: break
        }
        guard let actual else { return false }
        if op == .in {
            guard case .list(let list)? = expected else { return false }
            return list.contains { equal($0, actual) }
        }
        guard case .scalar(let e)? = expected else { return false }
        switch op {
        case .equal: return equal(e, actual)
        case .notEqual: return !equal(e, actual)
        default:
            guard case .number(let x) = e, let a = number(actual) else { return false }
            switch op {
            case .greater: return a > x
            case .greaterOrEqual: return a >= x
            case .less: return a < x
            case .lessOrEqual: return a <= x
            default: return false
            }
        }
    }

    static func equal(_ expected: IamScalar, _ actual: IamScalar) -> Bool {
        switch expected {
        case .number(let x): return number(actual) == x
        case .bool(let b): return boolean(actual) == b
        case .string(let s): return text(of: actual) == s
        }
    }

    static func number(_ v: IamScalar) -> Double? {
        switch v {
        case .number(let d): return d
        case .string(let s): return Double(s.trimmingCharacters(in: .whitespaces))
        case .bool: return nil
        }
    }

    static func boolean(_ v: IamScalar) -> Bool? {
        switch v {
        case .bool(let b): return b
        case .string(let s):
            switch s.trimmingCharacters(in: .whitespaces).lowercased() {
            case "true": return true
            case "false": return false
            default: return nil
            }
        case .number: return nil
        }
    }

    /// Whole numbers as integers, so 3.0 equals "3".
    static func text(of v: IamScalar) -> String {
        switch v {
        case .string(let s): return s
        case .bool(let b): return b ? "true" : "false"
        case .number(let d):
            if d.rounded() == d && abs(d) < 1e15 { return String(Int(d)) }
            return String(d)
        }
    }
}

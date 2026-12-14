import Foundation

// MARK: - IamJSON
//
// A parsed JSON value that keeps the wire types apart: a boolean is never a number, an integer
// literal is never a double, and text is never coerced. IAM parsing is strict (inapp.schema.json,
// segments.schema.json, the Subscription config): a field of the wrong type is reported and
// skipped, never silently converted. Sendable, so files are parsed off the main thread.

enum IamJSON: Sendable, Equatable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([IamJSON])
    case object([String: IamJSON])

    // MARK: Parsing

    /// Parses UTF-8 JSON. Nil when the bytes are not JSON.
    static func parse(_ data: Data) -> IamJSON? {
        guard let any = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else { return nil }
        return from(any)
    }

    static func parse(_ text: String) -> IamJSON? {
        guard let data = text.data(using: .utf8) else { return nil }
        return parse(data)
    }

    /// Converts a Foundation JSON object (from JSONSerialization) into an IamJSON.
    static func from(_ any: Any?) -> IamJSON? {
        guard let any else { return .null }
        switch any {
        case is NSNull:
            return .null
        case let s as String:
            return .string(s)
        case let n as NSNumber:
            // JSONSerialization hands back NSNumber for booleans too: tell them apart by type id.
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return .bool(n.boolValue) }
            if CFNumberIsFloatType(n) {
                let d = n.doubleValue
                return d.isFinite ? .double(d) : nil
            }
            return .int(n.intValue)
        case let a as [Any]:
            var out: [IamJSON] = []
            out.reserveCapacity(a.count)
            for element in a {
                guard let v = from(element) else { return nil }
                out.append(v)
            }
            return .array(out)
        case let o as [String: Any]:
            var out: [String: IamJSON] = [:]
            for (k, element) in o {
                guard let v = from(element) else { return nil }
                out[k] = v
            }
            return .object(out)
        default:
            return nil
        }
    }

    // MARK: Accessors (no coercion)

    var object: [String: IamJSON]? { if case .object(let o) = self { return o }; return nil }
    var array: [IamJSON]? { if case .array(let a) = self { return a }; return nil }
    var string: String? { if case .string(let s) = self { return s }; return nil }
    var bool: Bool? { if case .bool(let b) = self { return b }; return nil }
    /// An integer literal only (`1`, not `1.0`, not `true`).
    var int: Int? { if case .int(let i) = self { return i }; return nil }
    /// Any number (integer or not), never a boolean.
    var number: Double? {
        switch self {
        case .int(let i): return Double(i)
        case .double(let d): return d
        default: return nil
        }
    }
    var isNull: Bool { if case .null = self { return true }; return false }

    subscript(key: String) -> IamJSON? { object?[key] }

    /// A non-blank string, or nil.
    var nonBlankString: String? {
        guard let s = string, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return s
    }

    // MARK: Encoding

    /// The Foundation object for JSONSerialization.
    var foundation: Any {
        switch self {
        case .null: return NSNull()
        case .bool(let b): return b
        case .int(let i): return i
        case .double(let d): return d
        case .string(let s): return s
        case .array(let a): return a.map { $0.foundation }
        case .object(let o): return o.mapValues { $0.foundation }
        }
    }

    /// Compact JSON text (keys sorted, so the output is stable).
    var jsonData: Data {
        if case .string = self { return (try? JSONSerialization.data(withJSONObject: foundation, options: [.fragmentsAllowed])) ?? Data() }
        return (try? JSONSerialization.data(withJSONObject: foundation, options: [.sortedKeys, .fragmentsAllowed])) ?? Data()
    }

    var jsonString: String { String(data: jsonData, encoding: .utf8) ?? "null" }
}

// MARK: - Scalars shared by triggers, segments and CUSTOM action data

/// Number conversions that can't trap on values from a file (item 69): `Int(Double)` crashes
/// out of range, and `Int` multiplication crashes on overflow. These clamp, as Kotlin saturates.
enum IamNum {
    static let maxSafe = 9_007_199_254_740_991

    /// Nil for NaN / infinity; otherwise truncated and clamped to ±2⁵³−1.
    static func int(_ d: Double) -> Int? {
        guard d.isFinite else { return nil }
        return Int(max(-Double(maxSafe), min(Double(maxSafe), d)))
    }

    /// `seconds × 1000`, saturating.
    static func ms(seconds: Int) -> Int {
        let (v, overflow) = seconds.multipliedReportingOverflow(by: 1000)
        return overflow ? (seconds < 0 ? Int.min : Int.max) : v
    }

    /// `seconds × 1000` for fractional seconds, clamped.
    static func ms(seconds: Double) -> Int { int(seconds * 1000) ?? (seconds < 0 ? -maxSafe : maxSafe) }
}

/// A text, number or boolean value: what a console rule or an app trigger holds.
enum IamScalar: Sendable, Equatable, Hashable {
    case string(String)
    case number(Double)
    case bool(Bool)

    init?(_ json: IamJSON) {
        switch json {
        case .string(let s): self = .string(s)
        case .bool(let b): self = .bool(b)
        case .int(let i): self = .number(Double(i))
        case .double(let d): self = .number(d)
        default: return nil
        }
    }

    /// A Swift value the app passed in (`addTrigger`), or nil when it is not a scalar.
    init?(any: Any) {
        switch any {
        case let s as String: self = .string(s)
        case let n as NSNumber:
            if CFGetTypeID(n) == CFBooleanGetTypeID() { self = .bool(n.boolValue) }
            else {
                let d = n.doubleValue
                guard d.isFinite else { return nil }
                self = .number(d)
            }
        case let b as Bool: self = .bool(b)
        case let i as Int: self = .number(Double(i))
        case let d as Double:
            guard d.isFinite else { return nil }
            self = .number(d)
        default: return nil
        }
    }

    /// The value as a Foundation object (for the app's click result and JSON bodies).
    var foundation: Any {
        switch self {
        case .string(let s): return s
        case .bool(let b): return b
        case .number(let d):
            if d.rounded() == d, abs(d) < 9_007_199_254_740_992 { return Int(d) }
            return d
        }
    }
}

/// Expected value of a rule: one scalar, or a list for `IN`.
enum IamRuleValue: Sendable, Equatable {
    case scalar(IamScalar)
    case list([IamScalar])
}

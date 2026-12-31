import Foundation
#if SWIFT_PACKAGE
import AppsOnAir_AppPush_Shared
#endif

// MARK: - Public types

/// What an action in an in-app message does.
public enum InAppActionType: String, Sendable, CaseIterable {
    case close          = "CLOSE"
    case openURL        = "OPEN_URL"
    case deepLink       = "DEEP_LINK"
    case pushPrompt     = "PUSH_PROMPT"
    case locationPrompt = "LOCATION_PROMPT"
    case nextPage       = "NEXT_PAGE"
    case goToPage       = "GO_TO_PAGE"
    case custom         = "CUSTOM"
}

/// Where an `OPEN_URL` action opens.
public enum InAppUrlTarget: String, Sendable {
    /// The system browser (default).
    case browser = "BROWSER"
    /// An in-app browser (`SFSafariViewController`).
    case inApp   = "IN_APP"
}

/// Why an in-app message closed.
public enum InAppDismissReason: String, Sendable {
    /// A tapped action closed it. Reported as the CLICK, never as a DISMISS event.
    case action      = "ACTION"
    case closeButton = "CLOSE_BUTTON"
    case swipe       = "SWIPE"
    case backdrop    = "BACKDROP"
    case backButton  = "BACK_BUTTON"
    case auto        = "AUTO"
    case paused      = "PAUSED"
    case expired     = "EXPIRED"
    case system      = "SYSTEM"
}

/// A value of a `CUSTOM` action's additional data.
public enum InAppRuleValue: Sendable, Equatable {
    case string(String)
    case int(Int)
    case double(Double)
    case bool(Bool)

    public var stringValue: String? { if case .string(let v) = self { return v }; return nil }
    public var intValue: Int? { if case .int(let v) = self { return v }; return nil }
    public var doubleValue: Double? {
        switch self {
        case .double(let v): return v
        case .int(let v): return Double(v)
        default: return nil
        }
    }
    public var boolValue: Bool? { if case .bool(let v) = self { return v }; return nil }

    init(_ scalar: IamScalar) {
        switch scalar {
        case .string(let s): self = .string(s)
        case .bool(let b): self = .bool(b)
        case .number(let d):
            if d.rounded() == d, abs(d) < 9_007_199_254_740_992 { self = .int(Int(d)) } else { self = .double(d) }
        }
    }
}

/// What the user tapped in an in-app message.
public struct InAppClickResult: Sendable {
    /// The action's id from the message.
    public let actionId: String
    public let actionType: InAppActionType
    /// `OPEN_URL` / `DEEP_LINK` only.
    public let url: String?
    /// `OPEN_URL` only.
    public let urlTarget: InAppUrlTarget?
    /// The page the tap happened on, for multi-page messages.
    public let pageId: String?
    /// `CUSTOM` only: the name set in the console.
    public let customName: String?
    /// `CUSTOM` only: the additional data set in the console.
    public let customData: [String: InAppRuleValue]
    /// The message closes because of this tap.
    public let closingMessage: Bool
}

public struct InAppDisplayEvent: Sendable {
    public let messageId: String
}

/// Sent when a message is laid out and about to appear. `preventDefault()` keeps it from
/// showing; it is then skipped for the rest of the session and counts nothing.
public final class InAppWillDisplayEvent: @unchecked Sendable {
    public let messageId: String
    private(set) public var isPreventDefault = false
    init(messageId: String) { self.messageId = messageId }
    public func preventDefault() { isPreventDefault = true }
}

/// Sent when a message's dismiss animation is starting. Reason tells you why.
public struct InAppWillDismissEvent: Sendable {
    public let messageId: String
    public let reason: InAppDismissReason
}

/// Sent when a message is fully gone from screen. Reason tells you why.
public struct InAppDidDismissEvent: Sendable {
    public let messageId: String
    public let reason: InAppDismissReason
}

public struct InAppClickEvent: Sendable {
    public let messageId: String
    public let result: InAppClickResult

    public var actionId: String                     { result.actionId }
    public var actionType: InAppActionType          { result.actionType }
    public var url: String?                         { result.url }
    public var urlTarget: InAppUrlTarget?           { result.urlTarget }
    public var pageId: String?                      { result.pageId }
    public var customName: String?                  { result.customName }
    public var customData: [String: InAppRuleValue] { result.customData }
    public var closingMessage: Bool                 { result.closingMessage }
}

// MARK: - Internal model

enum IamLayout: String, Sendable {
    case bannerTop    = "BANNER_TOP"
    case bannerBottom = "BANNER_BOTTOM"
    case modal        = "MODAL"
    case fullScreen   = "FULL_SCREEN"
    case html         = "HTML"
}

enum IamAnimation: String, Sendable {
    case slide = "SLIDE"
    case fade  = "FADE"
    case none  = "NONE"
}

enum IamLocationPrecision: String, Sendable {
    case approximate = "APPROXIMATE"
    case precise     = "PRECISE"
}

/// An RGBA colour (CSS order) from `overlay_color`.
struct IamColor: Sendable, Equatable {
    let red: Double, green: Double, blue: Double, alpha: Double
}

/// Container settings from `style` (§4.1, §4.5 defaults). `close_button` is drawn by the
/// template itself (D17); its tap arrives as the bridge's `close`.
struct IamStyle: Sendable, Equatable {
    var dismissible = true
    /// Tap on the backdrop closes a centred message (M22).
    var dismissOnOutsideClick = true
    var autoDismissSeconds: Int? = nil
    var animation: IamAnimation = .slide
    /// Nil = the layout's default (dim for MODAL, none for banners).
    var overlayColor: IamColor? = nil
    /// Position of a custom-HTML message (B2).
    var displayPosition: IamLayout = .modal
}

/// One entry of the message's `actions[]` (§4.3): what an action id named by the page does (M7).
struct IamAction: Sendable, Equatable {
    let id: String
    let type: InAppActionType
    var url: String? = nil
    var target: InAppUrlTarget = .browser
    var pageId: String? = nil
    var close = true
    var name: String? = nil
    var data: [String: IamScalar] = [:]
    var precision: IamLocationPrecision = .approximate
}

/// One message: what the renderer and container need, and when and to whom it shows.
struct IamMessage: Sendable, Equatable {
    let id: String
    let layout: IamLayout
    let style: IamStyle
    let html: String
    let pages: [String]
    let actions: [String: IamAction]
    var minBridgeVersion = 1
    var isPreview = false
    var delivery = IamDelivery()

    /// Where the container puts it: custom HTML follows `display_position`.
    var position: IamLayout { layout == .html ? style.displayPosition : layout }
}

enum IamStatus: String, Sendable { case active = "ACTIVE", scheduled = "SCHEDULED" }

enum IamAudienceType: String, Sendable {
    case all = "ALL", segment = "SEGMENT", specificPeople = "SPECIFIC_PEOPLE", testDevices = "TEST_DEVICES"
}

/// Who sees a message (§4.4, M32, M33).
struct IamAudience: Sendable, Equatable {
    var type: IamAudienceType = .all
    var segmentIds: [String] = []
    var excludedSegmentIds: [String] = []
}

enum IamRedisplayMode: String, Sendable { case once = "ONCE", everyTime = "EVERY_TIME", limited = "LIMITED" }

/// How often one install sees a message (§4.4).
struct IamRedisplay: Sendable, Equatable {
    var mode: IamRedisplayMode = .once
    /// LIMITED: 1–100 displays in all.
    var limit = 1
    var delaySeconds = 0
}

enum IamTriggerKind: String, Sendable { case custom = "CUSTOM", sessionTime = "SESSION_TIME", minTimeSince = "MIN_TIME_SINCE" }

enum IamOperator: String, Sendable, CaseIterable {
    case equal = "EQUAL", notEqual = "NOT_EQUAL"
    case greater = "GREATER", greaterOrEqual = "GREATER_OR_EQUAL"
    case less = "LESS", lessOrEqual = "LESS_OR_EQUAL"
    case exists = "EXISTS", notExists = "NOT_EXISTS"
    case `in` = "IN"

    var isPresence: Bool { self == .exists || self == .notExists }
}

/// One trigger condition (§4.4). Timers carry their threshold in seconds as `.scalar(.number)`.
struct IamTriggerCondition: Sendable, Equatable {
    let kind: IamTriggerKind
    let op: IamOperator
    var property: String? = nil
    var value: IamRuleValue? = nil

    var timerSeconds: Double? {
        if case .scalar(.number(let d)) = value { return d }
        return nil
    }
}

/// When and to whom a message may show.
struct IamDelivery: Sendable, Equatable {
    var status: IamStatus = .active
    /// Empty = every platform. Upper case.
    var platforms: Set<String> = []
    var audience = IamAudience()
    /// OR of AND groups; empty = on app open (once per session).
    var triggers: [[IamTriggerCondition]] = []
    var redisplay = IamRedisplay()
    var priority = 0
    /// Epoch ms, server time; nil = live now / never expires.
    var startAtMs: Int? = nil
    var endAtMs: Int? = nil

    var isOnAppOpen: Bool { triggers.isEmpty }

    /// Trigger keys any condition reads: a change to one of them re-triggers the message (§8.5).
    var triggerKeys: Set<String> { Set(triggers.joined().compactMap { $0.property }) }
}

// MARK: - Message parser

/// Reads one message from `inapp/{lang}.json` (inapp.schema.json v1). A message that can't be
/// shown (no id or HTML, unknown layout, HTML over 64 KB, a newer bridge, unreadable triggers or
/// schedule) is nil, with the reason. A bad action is dropped on its own: the rest still work.
enum IamMessageParser {

    static let maxHtmlBytes = 64 * 1024
    static let needsNewerBridge = "needs bridge"
    private static let maxDataKeys = 10
    private static let maxDataBytes = 2 * 1024
    private static let maxDataText = 512
    private static let maxSafeInteger = 9_007_199_254_740_991.0
    private static let dataKey = try! NSRegularExpression(pattern: "^[A-Za-z_][A-Za-z0-9_.-]{0,63}$")

    struct Result: Sendable {
        let message: IamMessage?
        let problems: [String]
    }

    static func parse(_ json: IamJSON) -> Result {
        var problems: [String] = []
        func fail(_ reason: String) -> Result { Result(message: nil, problems: problems + [reason]) }

        guard let obj = json.object else { return fail("message is not an object") }
        guard let id = obj["id"]?.nonBlankString else { return fail("id missing") }
        guard let layout = obj["layout"]?.string.flatMap(IamLayout.init(rawValue:)) else {
            return fail("\(id): unknown layout \(obj["layout"]?.jsonString ?? "null")")
        }
        guard let html = obj["html"]?.string else { return fail("\(id): html missing") }
        if html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return fail("\(id): html empty") }
        if html.utf8.count > maxHtmlBytes { return fail("\(id): html over \(maxHtmlBytes) bytes") }
        let minBridge = obj["min_bridge_version"]?.int ?? 1
        if minBridge > AppsOnAirIamBridge.version {
            return fail("\(id): \(needsNewerBridge) \(minBridge), this SDK speaks \(AppsOnAirIamBridge.version)")
        }

        let style = parseStyle(obj["style"]?.object, layout: layout)
        let pages = (obj["pages"]?.array ?? []).compactMap { $0["id"]?.nonBlankString }

        var actions: [String: IamAction] = [:]
        for (i, raw) in (obj["actions"]?.array ?? []).enumerated() {
            guard let action = raw.object.flatMap({ parseAction($0, problems: &problems) }) else {
                problems.append("\(id): actions[\(i)] dropped")
                continue
            }
            if actions[action.id] != nil {
                problems.append("\(id): duplicate action id \(action.id) dropped")
                continue
            }
            actions[action.id] = action
        }

        guard let delivery = IamDeliveryParser.parse(id: id, obj, problems: &problems) else {
            return Result(message: nil, problems: problems)
        }
        let message = IamMessage(
            id: id, layout: layout, style: style, html: html, pages: pages, actions: actions,
            minBridgeVersion: minBridge, isPreview: obj["is_preview"]?.bool == true, delivery: delivery
        )
        return Result(message: message, problems: problems)
    }

    private static func parseStyle(_ json: [String: IamJSON]?, layout: IamLayout) -> IamStyle {
        // Tap outside defaults on for a centred card only (open decision 6: by resolved position).
        guard let json else {
            return IamStyle(dismissOnOutsideClick: layout == .modal || layout == .html)
        }
        let position = displayPosition(json["display_position"])
        let resolved = layout == .html ? position : layout
        var style = IamStyle()
        style.dismissible = json["dismissible"]?.bool ?? true
        style.dismissOnOutsideClick = json["dismiss_on_outside_click"]?.bool ?? (resolved == .modal)
        if let n = json["auto_dismiss_seconds"]?.number, n >= 1, n <= 3600 { style.autoDismissSeconds = Int(n) }
        style.animation = json["animation"]?.string.flatMap(IamAnimation.init(rawValue:)) ?? .slide
        style.overlayColor = json["overlay_color"]?.string.flatMap(parseCssColor)
        style.displayPosition = position
        return style
    }

    /// Schema v1 positions TOP / CENTER / BOTTOM / FULL; anything else is a centred card.
    private static func displayPosition(_ raw: IamJSON?) -> IamLayout {
        switch raw?.string {
        case "TOP": return .bannerTop
        case "BOTTOM": return .bannerBottom
        case "FULL": return .fullScreen
        default: return .modal
        }
    }

    private static func parseAction(_ json: [String: IamJSON], problems: inout [String]) -> IamAction? {
        guard let id = json["id"]?.nonBlankString, id.count <= 128 else { return nil }
        guard let type = json["type"]?.string.flatMap(InAppActionType.init(rawValue:)) else {
            problems.append("action \(id): unknown type \(json["type"]?.jsonString ?? "null")")
            return nil
        }
        let url = json["url"]?.string
        let pageId = json["page_id"]?.string
        switch type {
        case .openURL, .deepLink:
            if url?.trimmingCharacters(in: .whitespaces).isEmpty ?? true { problems.append("action \(id): url missing"); return nil }
        case .goToPage:
            if pageId?.trimmingCharacters(in: .whitespaces).isEmpty ?? true { problems.append("action \(id): page_id missing"); return nil }
        case .custom:
            if json["name"]?.nonBlankString == nil { problems.append("action \(id): name missing"); return nil }
        default:
            break
        }
        let pageAction = type == .nextPage || type == .goToPage
        let prompt = type == .pushPrompt || type == .locationPrompt
        var action = IamAction(id: id, type: type)
        action.url = url
        action.target = json["target"]?.string.flatMap(InAppUrlTarget.init(rawValue:)) ?? .browser
        action.pageId = pageId
        // Page actions never close; prompts always do, so the dialog is never under the message (§4.3).
        action.close = pageAction ? false : (prompt ? true : (json["close"]?.bool ?? true))
        action.name = json["name"]?.string
        action.data = type == .custom ? parseData(id, json["data"], problems: &problems) : [:]
        action.precision = json["precision"]?.string.flatMap(IamLocationPrecision.init(rawValue:)) ?? .approximate
        return action
    }

    /// CUSTOM additional data (M22): ≤ 10 keys, valid names, `aoa_` reserved, scalars only, ≤ 2 KB. All or nothing.
    private static func parseData(_ actionId: String, _ raw: IamJSON?, problems: inout [String]) -> [String: IamScalar] {
        guard let raw, let obj = raw.object else { return [:] }
        func bad(_ reason: String, _ problems: inout [String]) -> [String: IamScalar] {
            problems.append("action \(actionId): data dropped (\(reason))")
            return [:]
        }
        if obj.count > maxDataKeys { return bad("more than \(maxDataKeys) keys", &problems) }
        if raw.jsonData.count > maxDataBytes { return bad("over \(maxDataBytes) bytes", &problems) }
        var out: [String: IamScalar] = [:]
        for (key, value) in obj {
            let range = NSRange(key.startIndex..., in: key)
            if dataKey.firstMatch(in: key, range: range) == nil || key.hasPrefix("aoa_") {
                return bad("key \"\(key)\" not allowed", &problems)
            }
            switch value {
            case .string(let s):
                if s.count > maxDataText { return bad("\"\(key)\" longer than \(maxDataText)", &problems) }
                out[key] = .string(s)
            case .bool(let b):
                out[key] = .bool(b)
            case .int(let i):
                if abs(Double(i)) > maxSafeInteger { return bad("\"\(key)\" out of range", &problems) }
                out[key] = .number(Double(i))
            case .double(let d):
                if !d.isFinite || abs(d) > maxSafeInteger { return bad("\"\(key)\" not a finite number in range", &problems) }
                out[key] = .number(d)
            default:
                return bad("\"\(key)\" is not a text, number or boolean", &problems)
            }
        }
        return out
    }

    /// CSS colours: #RGB, #RGBA, #RRGGBB, #RRGGBBAA (alpha last).
    static func parseCssColor(_ value: String) -> IamColor? {
        var hex = value.trimmingCharacters(in: .whitespaces)
        if hex.hasPrefix("#") { hex.removeFirst() }
        guard !hex.isEmpty, hex.allSatisfy({ $0.isHexDigit }) else { return nil }
        let full: String
        switch hex.count {
        case 3, 4: full = hex.map { "\($0)\($0)" }.joined()
        case 6, 8: full = hex
        default: return nil
        }
        guard let v = UInt64(full, radix: 16) else { return nil }
        let rgba = full.count == 8 ? v : (v << 8 | 0xFF)
        return IamColor(
            red: Double((rgba >> 24) & 0xFF) / 255, green: Double((rgba >> 16) & 0xFF) / 255,
            blue: Double((rgba >> 8) & 0xFF) / 255, alpha: Double(rgba & 0xFF) / 255
        )
    }

    /// Every readable message of a messages file, plus the problems found.
    static func parseFile(_ json: IamJSON?) -> (messages: [IamMessage], problems: [String]) {
        var messages: [IamMessage] = []
        var problems: [String] = []
        for item in json?["messages"]?.array ?? [] {
            let result = parse(item)
            problems += result.problems
            if let message = result.message { messages.append(message) }
        }
        return (messages, problems)
    }
}

// MARK: - Delivery parser

/// Reads the delivery fields of a message. A message whose audience, triggers, redisplay or
/// schedule can't be read is not shown: showing it at the wrong moment is worse than not at all.
enum IamDeliveryParser {

    static let maxGroups = 10
    static let maxConditions = 10
    private static let maxInValues = 100

    static func parse(id: String, _ json: [String: IamJSON], problems: inout [String]) -> IamDelivery? {
        var d = IamDelivery()
        if let raw = json["status"], !raw.isNull {
            guard let s = raw.string.flatMap(IamStatus.init(rawValue:)) else {
                problems.append("\(id): unknown status \(raw.jsonString)")
                return nil
            }
            d.status = s
        }
        d.platforms = Set((json["platforms"]?.array ?? []).compactMap { $0.string?.uppercased() })

        if let raw = json["audience"], !raw.isNull {
            guard let a = parseAudience(id, raw, problems: &problems) else { return nil }
            d.audience = a
        }
        guard let triggers = parseTriggers(id, json["triggers"], problems: &problems) else { return nil }
        d.triggers = triggers
        if let raw = json["redisplay"], !raw.isNull {
            guard let r = parseRedisplay(id, raw, problems: &problems) else { return nil }
            d.redisplay = r
        }
        if let raw = json["start_at"], !raw.isNull {
            guard let t = parseTime(raw) else { problems.append("\(id): start_at \(raw.jsonString) is not a time"); return nil }
            d.startAtMs = t
        }
        if let raw = json["end_at"], !raw.isNull {
            guard let t = parseTime(raw) else { problems.append("\(id): end_at \(raw.jsonString) is not a time"); return nil }
            d.endAtMs = t
        }
        d.priority = json["priority"]?.number.flatMap(IamNum.int) ?? 0
        return d
    }

    private static func parseAudience(_ id: String, _ raw: IamJSON, problems: inout [String]) -> IamAudience? {
        guard let obj = raw.object, let type = obj["type"]?.string.flatMap(IamAudienceType.init(rawValue:)) else {
            problems.append("\(id): unknown audience type \(raw["type"]?.jsonString ?? "null")")
            return nil
        }
        return IamAudience(type: type, segmentIds: strings(obj["segment_ids"]), excludedSegmentIds: strings(obj["excluded_segment_ids"]))
    }

    private static func parseRedisplay(_ id: String, _ raw: IamJSON, problems: inout [String]) -> IamRedisplay? {
        guard let obj = raw.object, let mode = obj["mode"]?.string.flatMap(IamRedisplayMode.init(rawValue:)) else {
            problems.append("\(id): unknown redisplay mode \(raw["mode"]?.jsonString ?? "null")")
            return nil
        }
        let limit = obj["limit"]?.number.flatMap(IamNum.int) ?? 1
        if mode == .limited && !(1...100).contains(limit) {
            problems.append("\(id): redisplay limit \(limit) outside 1–100")
            return nil
        }
        let delay = max(0, obj["delay_seconds"]?.number.flatMap(IamNum.int) ?? 0)
        return IamRedisplay(mode: mode, limit: mode == .limited ? limit : 1, delaySeconds: delay)
    }

    private static func parseTriggers(_ id: String, _ raw: IamJSON?, problems: inout [String]) -> [[IamTriggerCondition]]? {
        guard let raw, !raw.isNull else { return [] }
        guard let groups = raw.array else { problems.append("\(id): triggers is not a list"); return nil }
        if groups.count > maxGroups { problems.append("\(id): more than \(maxGroups) trigger groups"); return nil }
        var out: [[IamTriggerCondition]] = []
        for (g, rawGroup) in groups.enumerated() {
            guard let group = rawGroup.array else { problems.append("\(id): triggers[\(g)] is not a list"); return nil }
            if group.isEmpty { continue }
            if group.count > maxConditions { problems.append("\(id): more than \(maxConditions) conditions in triggers[\(g)]"); return nil }
            var conditions: [IamTriggerCondition] = []
            for (c, rawCondition) in group.enumerated() {
                guard let condition = rawCondition.object.flatMap(parseCondition) else {
                    problems.append("\(id): triggers[\(g)][\(c)] can't be read")
                    return nil
                }
                conditions.append(condition)
            }
            out.append(conditions)
        }
        // Every group was empty: a list was meant, but nothing can match it. Fail closed.
        if !groups.isEmpty && out.isEmpty { problems.append("\(id): triggers has only empty groups"); return nil }
        return out
    }

    private static let timerOperators: Set<IamOperator> = [.greater, .greaterOrEqual, .less, .lessOrEqual]

    private static func parseCondition(_ json: [String: IamJSON]) -> IamTriggerCondition? {
        guard let kind = json["kind"]?.string.flatMap(IamTriggerKind.init(rawValue:)) else { return nil }
        // Timers carry no operator in schema v1: "at least `value` seconds".
        let op: IamOperator
        if kind != .custom && json["operator"] == nil {
            op = .greaterOrEqual
        } else {
            guard let parsed = json["operator"]?.string.flatMap(IamOperator.init(rawValue:)) else { return nil }
            op = parsed
        }
        let property = json["property"]?.nonBlankString
        let value: IamRuleValue?
        switch ruleValue(json["value"], op: op, maxList: maxInValues) {
        case .invalid: return nil
        case .absent: value = nil
        case .value(let v): value = v
        }
        switch kind {
        case .custom:
            guard let property else { return nil }
            if !op.isPresence && value == nil { return nil }
            if op == .in {
                guard case .list = value else { return nil }
            }
            return IamTriggerCondition(kind: kind, op: op, property: property, value: value)
        case .sessionTime, .minTimeSince:
            guard case .scalar(.number(let seconds)) = value, seconds >= 0, timerOperators.contains(op) else { return nil }
            return IamTriggerCondition(kind: kind, op: op, property: nil, value: value)
        }
    }

    enum ParsedValue { case absent, invalid, value(IamRuleValue) }

    /// The `value` of a trigger or segment rule: a scalar, or (for IN only) a list of scalars.
    static func ruleValue(_ raw: IamJSON?, op: IamOperator, maxList: Int) -> ParsedValue {
        guard let raw, !raw.isNull else { return .absent }
        if let scalar = IamScalar(raw) { return .value(.scalar(scalar)) }
        if let list = raw.array {
            guard op == .in, list.count <= maxList else { return .invalid }
            var out: [IamScalar] = []
            for e in list {
                guard let s = IamScalar(e) else { return .invalid }
                out.append(s)
            }
            return .value(.list(out))
        }
        return .invalid
    }

    // MARK: Time

    /// ISO-8601 UTC with or without fractional seconds, or epoch milliseconds.
    static func parseTime(_ raw: IamJSON) -> Int? {
        if let n = raw.number { return n > 0 ? IamNum.int(n) : nil }
        guard let text = raw.string?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return nil }
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = withFraction.date(from: text) { return Int((d.timeIntervalSince1970 * 1000).rounded()) }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        if let d = plain.date(from: text) { return Int((d.timeIntervalSince1970 * 1000).rounded()) }
        return nil
    }

    static func strings(_ raw: IamJSON?) -> [String] {
        (raw?.array ?? []).compactMap { $0.nonBlankString }
    }
}

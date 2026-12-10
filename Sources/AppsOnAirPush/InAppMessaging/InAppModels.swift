import Foundation

// MARK: - InAppSubscriptionConfig (internal)

struct InAppSubscriptionConfig: Sendable {
    let isEnabled: Bool
    let appId: String
    let cdnDomains: [String]
    let subscriptionTags: [String: String]
    let sessionCount: Int
    let sessionTotalTime: Int
    let isTestDevice: Bool
    let specificPeopleMessageIds: [String]
}

// MARK: - InAppRuleValue
//
// Polymorphic scalar used in segment rules and trigger conditions.
// Handles String, Int, Double, Bool, and [String] (for the IN operator).

public enum InAppRuleValue: Codable, Sendable {
    case string(String)
    case int(Int)
    case double(Double)
    case bool(Bool)
    case stringArray([String])

    public init(from decoder: Decoder) throws {
        let singleValue = try decoder.singleValueContainer()
        // Attempt array before scalars so ["a","b"] is not decoded as String.
        if let decoded = try? singleValue.decode([String].self) { self = .stringArray(decoded); return }
        if let decoded = try? singleValue.decode(Bool.self)     { self = .bool(decoded);        return }
        if let decoded = try? singleValue.decode(Int.self)      { self = .int(decoded);         return }
        if let decoded = try? singleValue.decode(Double.self)   { self = .double(decoded);      return }
        if let decoded = try? singleValue.decode(String.self)   { self = .string(decoded);      return }
        throw DecodingError.typeMismatch(
            Self.self,
            .init(codingPath: decoder.codingPath, debugDescription: "Unsupported rule value type")
        )
    }

    public func encode(to encoder: Encoder) throws {
        var singleValue = encoder.singleValueContainer()
        switch self {
        case .string(let str):        try singleValue.encode(str)
        case .int(let num):           try singleValue.encode(num)
        case .double(let num):        try singleValue.encode(num)
        case .bool(let flag):         try singleValue.encode(flag)
        case .stringArray(let array): try singleValue.encode(array)
        }
    }

    public var stringValue:  String?   { if case .string(let str)        = self { return str };   return nil }
    public var intValue:     Int?      { if case .int(let num)           = self { return num };   return nil }
    public var doubleValue:  Double?   { if case .double(let num)        = self { return num };   return nil }
    public var boolValue:    Bool?     { if case .bool(let flag)         = self { return flag };  return nil }
    public var arrayValue:   [String]? { if case .stringArray(let array) = self { return array }; return nil }

    /// Numeric representation — Int preferred, Double fallback, Bool → 0/1.
    public var numericValue: Double? {
        switch self {
        case .int(let num):    return Double(num)
        case .double(let num): return num
        case .bool(let flag):  return flag ? 1 : 0
        default:               return nil
        }
    }
}

// MARK: - InAppMessageStatus

public enum InAppMessageStatus: String, Codable, Sendable {
    case active    = "ACTIVE"
    case scheduled = "SCHEDULED"
    case paused    = "PAUSED"
    case draft     = "DRAFT"
    case ended     = "ENDED"
}

// MARK: - InAppAudienceType

public enum InAppAudienceType: String, Codable, Sendable {
    case all            = "ALL"
    case segment        = "SEGMENT"
    case specificPeople = "SPECIFIC_PEOPLE"
    case testDevices    = "TEST_DEVICES"
}

// MARK: - InAppAudience

public struct InAppAudience: Codable, Sendable {
    public let type: InAppAudienceType
    /// Segment IDs the device must match (empty = no segment filter).
    public let segmentIds: [String]
    /// Segment IDs that exclude the device.
    public let excludedSegmentIds: [String]

    enum CodingKeys: String, CodingKey {
        case type
        case segmentIds         = "segment_ids"
        case excludedSegmentIds = "excluded_segment_ids"
    }

    public init(type: InAppAudienceType, segmentIds: [String], excludedSegmentIds: [String]) {
        self.type               = type
        self.segmentIds         = segmentIds
        self.excludedSegmentIds = excludedSegmentIds
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        type               = try container.decode(InAppAudienceType.self, forKey: .type)
        segmentIds         = (try? container.decode([String].self, forKey: .segmentIds))         ?? []
        excludedSegmentIds = (try? container.decode([String].self, forKey: .excludedSegmentIds)) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(type,               forKey: .type)
        try container.encode(segmentIds,         forKey: .segmentIds)
        try container.encode(excludedSegmentIds, forKey: .excludedSegmentIds)
    }
}

// MARK: - InAppTrigger
//
// One condition in an OR-of-AND trigger matrix.
// A message is shown when ANY top-level group passes (OR);
// within a group ALL conditions must pass (AND).

public enum InAppTriggerKind: String, Codable, Sendable {
    case appOpen      = "APP_OPEN"
    case custom       = "CUSTOM"
    case sessionTime  = "SESSION_TIME"   // value = minimum session duration in seconds
    case minTimeSince = "MIN_TIME_SINCE" // value = minimum seconds since last show
}

public struct InAppTrigger: Codable, Sendable {
    /// Trigger type.
    public let kind: InAppTriggerKind
    /// For CUSTOM: the event property name.
    public let property: String?
    /// For CUSTOM: comparison operator (e.g. "EQUAL").
    public let `operator`: String?
    /// For CUSTOM: the match value.
    /// For SESSION_TIME / MIN_TIME_SINCE: threshold in seconds (Int).
    public let value: InAppRuleValue?

    enum CodingKeys: String, CodingKey {
        case kind, property, value
        case `operator` = "operator"
    }
}

// MARK: - InAppRedisplay
//
// Controls how often the same message can be shown to a device.

public struct InAppRedisplay: Codable, Sendable {
    /// "ONCE" | "EVERY_TIME" | "LIMITED"
    public let mode: String
    /// Maximum shows. Only meaningful for mode == "LIMITED".
    public let limit: Int?
    /// Minimum seconds between consecutive shows.
    public let delaySeconds: Double?

    enum CodingKeys: String, CodingKey {
        case mode, limit
        case delaySeconds = "delay_seconds"
    }
}

// MARK: - InAppSegment
//
// Segment rules use an OR-of-AND structure:
//   rules[i] is one AND group — all rules inside must match.
//   The device passes the segment if ANY group matches.

public struct InAppSegmentRule: Codable, Sendable {
    /// Attribute: "tag", "session_count", "session_total_time", "language", "app_version", "platform"
    public let attribute: String
    /// Tag key — only present when attribute == "tag".
    public let key: String?
    /// Operator: EQUAL, NOT_EQUAL, GREATER, GREATER_OR_EQUAL, LESS, LESS_OR_EQUAL,
    ///           EXISTS, NOT_EXISTS, IN
    public let `operator`: String
    /// Match value. Absent for EXISTS / NOT_EXISTS operators.
    public let value: InAppRuleValue?

    enum CodingKeys: String, CodingKey {
        case attribute, key, value
        case `operator` = "operator"
    }
}

public struct InAppSegment: Codable, Sendable {
    public let id: String
    /// OR-of-AND rule groups (see InAppSegmentRule docs above).
    public let rules: [[InAppSegmentRule]]
}

// MARK: - InAppMessageLayout

public enum InAppMessageLayout: String, Codable, Sendable {
    case modal        = "MODAL"
    case bannerTop    = "BANNER_TOP"
    case bannerBottom = "BANNER_BOTTOM"
    case fullScreen   = "FULL_SCREEN"
    case html         = "HTML"
}

// MARK: - InAppMessageStyle

public struct InAppMessageStyle: Codable, Sendable {
    public let overlayColor: String?
    public let cornerRadius: Double?
    public let dismissible: Bool?
    public let dismissOnOutsideClick: Bool?
    public let closeButton: Bool?
    /// "SLIDE" | "FADE" | "NONE"
    public let animation: String?
    public let autoDismissSeconds: Double?
    /// "LIGHT" | "DARK" | "AUTO"
    public let themeMode: String?
    /// "TOP" | "CENTER" | "BOTTOM" | "FULL" (HTML layout only)
    public let displayPosition: String?
    /// Removes padding so content fills the full viewport (HTML layout only).
    public let fullBleed: Bool?

    enum CodingKeys: String, CodingKey {
        case overlayColor          = "overlay_color"
        case cornerRadius          = "corner_radius"
        case dismissible
        case dismissOnOutsideClick = "dismiss_on_outside_click"
        case closeButton           = "close_button"
        case animation
        case autoDismissSeconds    = "auto_dismiss_seconds"
        case themeMode             = "theme_mode"
        case displayPosition       = "display_position"
        case fullBleed             = "full_bleed"
    }
}

// MARK: - InAppPage

public struct InAppPage: Codable, Sendable {
    public let id: String
}

// MARK: - InAppAction

public enum InAppActionType: String, Codable, Sendable {
    case close           = "CLOSE"
    case nextPage        = "NEXT_PAGE"
    case goToPage        = "GO_TO_PAGE"
    case deepLink        = "DEEP_LINK"
    case openURL         = "OPEN_URL"
    case pushPrompt      = "PUSH_PROMPT"
    case locationPrompt  = "LOCATION_PROMPT"
    case custom          = "CUSTOM"
}

public struct InAppAction: Codable, Sendable {
    public let id: String
    public let type: InAppActionType
    /// URL for DEEP_LINK and OPEN_URL actions.
    public let url: String?
    /// "BROWSER" | "IN_APP" for OPEN_URL; nil = in-app.
    public let target: String?
    /// Target page ID for GO_TO_PAGE actions.
    public let pageId: String?
    /// Semantic name for CUSTOM actions.
    public let name: String?
    /// Key-value payload for CUSTOM actions (flat typed scalars, ≤ 10 keys).
    public let data: [String: InAppRuleValue]?
    /// Whether to close the message after this action fires.
    public let close: Bool?
    /// Location precision for LOCATION_PROMPT: "APPROXIMATE" | "PRECISE".
    public let precision: String?

    enum CodingKeys: String, CodingKey {
        case id, type, url, target, name, data, close, precision
        case pageId = "page_id"
    }
}

// MARK: - CDN file schemas
//
// Written by the backend, read by the SDK.
// Top-level version field is "v" (Int) in both files.

// MARK: - FailableDecodable
// Wraps any Decodable, silently catching per-element errors.
// Used to skip individual malformed array entries without discarding the whole array.
private struct FailableDecodable<Base: Decodable>: Decodable {
    let base: Base?
    init(from decoder: Decoder) throws { base = try? Base(from: decoder) }
}

public struct InAppSegmentsFile: Codable, Sendable {
    public let version: Int
    public let segments: [InAppSegment]

    enum CodingKeys: String, CodingKey {
        case version = "v"
        case segments
    }

    public init(from decoder: Decoder) throws {
        let c        = try decoder.container(keyedBy: CodingKeys.self)
        version      = (try? c.decode(Int.self, forKey: .version)) ?? 1
        let wrapped  = (try? c.decode([FailableDecodable<InAppSegment>].self, forKey: .segments)) ?? []
        segments     = wrapped.compactMap { $0.base }
    }
}

public struct InAppMessage: Codable, Sendable {
    public let id: String
    public let status: InAppMessageStatus
    public let audience: InAppAudience
    public let layout: InAppMessageLayout
    /// OR-of-AND trigger groups. Empty = show on app open (once per session).
    public let triggers: [[InAppTrigger]]
    public let redisplay: InAppRedisplay?
    public let priority: Int
    /// ISO 8601 UTC. nil = already active.
    public let startAt: String?
    /// ISO 8601 UTC. nil = no expiry.
    public let endAt: String?
    /// Minimum SDK bridge version required to render this message.
    public let minBridgeVersion: Int?
    public let templateVersion: Int?
    public let style: InAppMessageStyle?
    /// Rendered HTML content.
    public let html: String?
    /// Carousel pages (MODAL layout with 2+ pages).
    public let pages: [InAppPage]?
    /// Action definitions referenced by the HTML bridge.
    public let actions: [InAppAction]?
    /// Target platforms ("IOS", "ANDROID"). Absent/empty = all platforms.
    public let platforms: [String]
    /// Content language override — only present when it differs from the file language.
    public let language: String?

    enum CodingKeys: String, CodingKey {
        case id, status, audience, layout, triggers, redisplay
        case priority, style, html, pages, actions, platforms, language
        case startAt          = "start_at"
        case endAt            = "end_at"
        case minBridgeVersion = "min_bridge_version"
        case templateVersion  = "template_version"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id       = try container.decode(String.self,            forKey: .id)
        status   = try container.decode(InAppMessageStatus.self, forKey: .status)
        audience = try container.decode(InAppAudience.self,      forKey: .audience)
        layout   = try container.decode(InAppMessageLayout.self, forKey: .layout)
        triggers         = (try? container.decode([[InAppTrigger]].self,      forKey: .triggers)) ?? []
        redisplay        = try? container.decode(InAppRedisplay.self,         forKey: .redisplay)
        priority         = (try? container.decode(Int.self,                   forKey: .priority)) ?? 0
        startAt          = try? container.decode(String.self,                 forKey: .startAt)
        endAt            = try? container.decode(String.self,                 forKey: .endAt)
        minBridgeVersion = try? container.decode(Int.self,                    forKey: .minBridgeVersion)
        templateVersion  = try? container.decode(Int.self,                    forKey: .templateVersion)
        style            = try? container.decode(InAppMessageStyle.self,      forKey: .style)
        html             = try? container.decode(String.self,                 forKey: .html)
        pages            = try? container.decode([InAppPage].self,            forKey: .pages)
        actions          = try? container.decode([InAppAction].self,          forKey: .actions)
        platforms        = (try? container.decode([String].self,              forKey: .platforms)) ?? []
        language         = try? container.decode(String.self,                 forKey: .language)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id,       forKey: .id)
        try container.encode(status,   forKey: .status)
        try container.encode(audience, forKey: .audience)
        try container.encode(layout,   forKey: .layout)
        try container.encode(triggers, forKey: .triggers)
        try container.encodeIfPresent(redisplay,        forKey: .redisplay)
        try container.encode(priority,                  forKey: .priority)
        try container.encodeIfPresent(startAt,          forKey: .startAt)
        try container.encodeIfPresent(endAt,            forKey: .endAt)
        try container.encodeIfPresent(minBridgeVersion, forKey: .minBridgeVersion)
        try container.encodeIfPresent(templateVersion,  forKey: .templateVersion)
        try container.encodeIfPresent(style,            forKey: .style)
        try container.encodeIfPresent(html,             forKey: .html)
        try container.encodeIfPresent(pages,            forKey: .pages)
        try container.encodeIfPresent(actions,          forKey: .actions)
        try container.encode(platforms,                 forKey: .platforms)
        try container.encodeIfPresent(language,         forKey: .language)
    }
}

public struct InAppMessagesFile: Codable, Sendable {
    public let version: Int
    public let language: String
    public let messages: [InAppMessage]

    enum CodingKeys: String, CodingKey {
        case version = "v"
        case language, messages
    }

    public init(from decoder: Decoder) throws {
        let c       = try decoder.container(keyedBy: CodingKeys.self)
        version     = (try? c.decode(Int.self,    forKey: .version))  ?? 1
        language    = (try? c.decode(String.self, forKey: .language)) ?? "en"
        let wrapped = (try? c.decode([FailableDecodable<InAppMessage>].self, forKey: .messages)) ?? []
        messages    = wrapped.compactMap { $0.base }
    }
}

// MARK: - InAppCachedFile (on-disk metadata per CDN file)

struct InAppCachedFile: Codable, Sendable {
    let cdnDomain: String
    let etag: String?
    let lastModified: String?
    let fetchedAt: TimeInterval
    let bodyVersion: Int?
}

// MARK: - IAM event types

public enum InAppEventType: String, Sendable {
    case impression = "IMPRESSION"
    case click      = "CLICK"
    case dismiss    = "DISMISS"
    case pageView   = "PAGE_VIEW"

    /// URL path segment used in BE endpoints (e.g. "impression", "click").
    var endpointPath: String {
        switch self {
        case .impression: return "impression"
        case .click:      return "click"
        case .pageView:   return "page-view"
        case .dismiss:    return "dismiss"
        }
    }
}

public enum InAppDismissReason: String, Sendable {
    case closeButton = "CLOSE_BUTTON"
    case swipe       = "SWIPE"
    case backdrop    = "BACKDROP"
    case backButton  = "BACK_BUTTON"
    case auto        = "AUTO"
    case paused      = "PAUSED"
    case expired     = "EXPIRED"
    case system      = "SYSTEM"
}

// Internal payload for SDK → backend S2–S5 event API calls.
struct InAppEvent: Codable, Sendable {
    let subscriptionId: String?
    let sessionId: String?
    /// Unique per message display (UUID generated at impression time).
    let displayId: String
    let language: String
    let platform: String
    /// ISO 8601 UTC.
    let occurredAt: String
    // S3 click
    let actionId: String?
    // S3 click + S4 page-view
    let pageId: String?
    // S5 dismiss
    let dismissReason: String?

    enum CodingKeys: String, CodingKey {
        case language, platform
        case subscriptionId = "subscription_id"
        case sessionId      = "session_id"
        case displayId      = "display_id"
        case occurredAt     = "occurred_at"
        case actionId       = "action_id"
        case pageId         = "page_id"
        case dismissReason  = "reason"
    }
}

// MARK: - InAppError

public struct InAppError: Error, Sendable {
    public enum Code: String, Sendable {
        case iamNotEnabled      = "IAM_NOT_ENABLED"
        case fetchFailed        = "IAM_FETCH_FAILED"
        case renderTimeout      = "IAM_RENDER_TIMEOUT"
        case noEligibleMessages = "IAM_NO_ELIGIBLE_MESSAGES"
        case consentNotGiven    = "IAM_CONSENT_NOT_GIVEN"
        case previewNotFound    = "IAM_PREVIEW_NOT_FOUND"
    }
    public let code: Code
    public let message: String
}

// MARK: - Listener event payloads

public struct InAppDisplayEvent: Sendable {
    public let messageId: String
}

public final class InAppWillDisplayEvent: @unchecked Sendable {
    public let messageId: String
    private(set) public var isPreventDefault = false
    init(messageId: String) { self.messageId = messageId }
    public func preventDefault() { isPreventDefault = true }
}

public struct InAppDismissEvent: Sendable {
    public let messageId: String
    public let reason: InAppDismissReason
}

public struct InAppClickEvent: Sendable {
    public let messageId: String
    public let actionId: String
    /// The action type resolved from the message's actions array.
    public let actionType: InAppActionType
    /// URL for DEEP_LINK / OPEN_URL actions.
    public let url: String?
    /// Key-value payload for CUSTOM actions.
    public let customData: [String: InAppRuleValue]?
}

// MARK: - InAppPersistedEvent (I8: on-disk event waiting for delivery)

struct InAppPersistedEvent: Codable, Sendable {
    /// UUID assigned at creation; used for dedup on retry.
    let id: String
    /// The IAM message this event belongs to.
    let messageId: String
    /// Event type raw value ("IMPRESSION", "CLICK", …)
    let type: String
    /// Encoded event payload (snake_case JSON body).
    let event: InAppEvent
    /// Unix timestamp when first enqueued — events older than 7 days are dropped.
    let enqueuedAt: TimeInterval
    /// Number of delivery attempts made so far.
    var attempts: Int
    /// Unix timestamp after which the next retry is allowed (exponential back-off).
    var retryAfter: TimeInterval
}

// MARK: - InAppStorageKeys

enum InAppStorageKeys {
    static let isIAMEnabled             = "com.appsonair.iam.isEnabled"
    static let appId                    = "com.appsonair.iam.appId"
    static let cdnDomains               = "com.appsonair.iam.cdnDomains"
    static let subscriptionTags         = "com.appsonair.iam.subscriptionTags"
    static let sessionCount             = "com.appsonair.iam.sessionCount"
    static let sessionTotalTime         = "com.appsonair.iam.sessionTotalTime"
    static let isTestDevice             = "com.appsonair.iam.isTestDevice"
    static let specificPeopleMessageIds = "com.appsonair.iam.specificPeopleMessageIds"
    static let segmentsFileMeta         = "com.appsonair.iam.segmentsFileMeta"
    static let messagesFileMeta         = "com.appsonair.iam.messagesFileMeta"
    static let displayCounts            = "com.appsonair.iam.displayCounts"
    static let lastShownAt              = "com.appsonair.iam.lastShownAt"
    static let dismissedMessages        = "com.appsonair.iam.dismissedMessages"
    // I8: event queue
    static let pendingEvents            = "com.appsonair.iam.pendingEvents"
    static let activeDisplayIds         = "com.appsonair.iam.activeDisplayIds"
}

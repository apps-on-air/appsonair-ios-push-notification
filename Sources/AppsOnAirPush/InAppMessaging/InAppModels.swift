import Foundation

// MARK: - InAppSubscriptionConfig

struct InAppSubscriptionConfig: Sendable {
    let isEnabled: Bool
    let cdnDomains: [String]
    let subscriptionTags: [String: String]
    let sessionCount: Int
    let sessionTotalTime: Int
    let isTestDevice: Bool
    let specificPeopleMessageIds: [String]
}

// MARK: - InAppMessageStatus

public enum InAppMessageStatus: String, Codable, Sendable {
    case active    = "ACTIVE"
    case scheduled = "SCHEDULED"
    case draft     = "DRAFT"
    case expired   = "EXPIRED"
}

// MARK: - InAppAudienceType

public enum InAppAudienceType: String, Codable, Sendable {
    case all            = "ALL"
    case segment        = "SEGMENT"
    case specificPeople = "SPECIFIC_PEOPLE"
    case testDevices    = "TEST_DEVICES"
}

// MARK: - InAppTrigger

public enum InAppTriggerType: String, Codable, Sendable {
    case appOpen = "app_open"
    case custom  = "custom"
}

public struct InAppTrigger: Codable, Sendable {
    public let type: InAppTriggerType
    public let eventName: String?
    public let eventValue: String?
}

// MARK: - InAppFrequency

public struct InAppFrequency: Codable, Sendable {
    /// Maximum shows per install. nil = unlimited.
    public let maxDisplays: Int?
    /// Minimum seconds between shows. nil = no minimum.
    public let minIntervalSeconds: Double?
    /// Suppress once dismissed (any reason).
    public let suppressAfterDismiss: Bool
}

// MARK: - InAppSegment

public struct InAppSegmentRule: Codable, Sendable {
    public let attribute: String
    /// Operator: eq, neq, in, nin, gt, gte, lt, lte, exists, not_exists
    public let op: String
    public let value: String?
}

public struct InAppSegment: Codable, Sendable {
    public let id: String
    /// "AND" or "OR"
    public let combinator: String
    public let rules: [InAppSegmentRule]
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
    public let dismissOnOutsideClick: Bool?
    public let closeButton: Bool?
    public let animation: String?
    public let autoDismissSeconds: Double?
    public let themeMode: String?

    enum CodingKeys: String, CodingKey {
        case overlayColor           = "overlay_color"
        case cornerRadius           = "corner_radius"
        case dismissOnOutsideClick  = "dismiss_on_outside_click"
        case closeButton            = "close_button"
        case animation
        case autoDismissSeconds     = "auto_dismiss_seconds"
        case themeMode              = "theme_mode"
    }
}

// MARK: - CDN file schemas

public struct InAppSegmentsFile: Codable, Sendable {
    public let version: String
    public let updatedAt: String?
    public let segments: [InAppSegment]
}

public struct InAppMessage: Codable, Sendable {
    public let id: String
    public let status: InAppMessageStatus
    public let startAt: String
    public let endAt: String?
    public let platforms: [String]
    public let audienceType: InAppAudienceType
    public let segmentIds: [String]
    public let html: String
    public let trigger: InAppTrigger
    public let frequency: InAppFrequency
    public let theme: String
    public let language: String
    public let priority: Int
    public let layout: InAppMessageLayout?
    public let style: InAppMessageStyle?
}

public struct InAppMessagesFile: Codable, Sendable {
    public let version: String
    public let updatedAt: String?
    public let messages: [InAppMessage]
}

// MARK: - InAppCachedFile (on-disk metadata per CDN file)

struct InAppCachedFile: Codable, Sendable {
    let cdnDomain: String
    let etag: String?
    let lastModified: String?
    let fetchedAt: TimeInterval
    let bodyVersion: String?
}

// MARK: - IAM event types

public enum InAppEventType: String, Sendable {
    case impression = "IMPRESSION"
    case click      = "CLICK"
    case dismiss    = "DISMISS"
    case pageView   = "PAGE_VIEW"
}

public enum InAppDismissReason: String, Sendable {
    case action      = "ACTION"
    case closeButton = "CLOSE_BUTTON"
    case swipe       = "SWIPE"
    case backdrop    = "BACKDROP"
    case auto        = "AUTO"
    case paused      = "PAUSED"
    case expired     = "EXPIRED"
    case system      = "SYSTEM"
}

struct InAppEvent: Codable, Sendable {
    let type: String
    let messageId: String
    let subscriptionId: String?
    let deviceId: String
    let timestamp: TimeInterval
    let actionId: String?
    let dismissReason: String?
    let pageId: String?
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
    public let url: String?
}

// MARK: - InAppStorageKeys

enum InAppStorageKeys {
    static let isIAMEnabled             = "com.appsonair.iam.isEnabled"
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
}

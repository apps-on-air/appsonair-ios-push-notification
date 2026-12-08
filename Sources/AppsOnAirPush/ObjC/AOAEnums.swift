import Foundation

// MARK: - AOAAPNsEnvironment

/// ObjC-compatible wrapper for APNsEnvironment.
@objc(AOAAPNsEnvironment)
public enum AOAAPNsEnvironment: Int {
    case sandbox = 0
    case production = 1
}

extension APNsEnvironment {
    var aoaValue: AOAAPNsEnvironment {
        switch self {
        case .sandbox:    return .sandbox
        case .production: return .production
        }
    }
    init(_ aoa: AOAAPNsEnvironment) {
        switch aoa {
        case .sandbox:    self = .sandbox
        case .production: self = .production
        @unknown default: self = .production
        }
    }
}

// MARK: - AOANotificationPermission

/// ObjC-compatible wrapper for NotificationPermission.
@objc(AOANotificationPermission)
public enum AOANotificationPermission: Int {
    case notDetermined = 0
    case denied        = 1
    case authorized    = 2
    case provisional   = 3
    case ephemeral     = 4
}

extension NotificationPermission {
    var aoaValue: AOANotificationPermission {
        switch self {
        case .notDetermined: return .notDetermined
        case .denied:        return .denied
        case .authorized:    return .authorized
        case .provisional:   return .provisional
        case .ephemeral:     return .ephemeral
        }
    }
}

// MARK: - AOALogLevel

/// ObjC-compatible wrapper for LogLevel.
@objc(AOALogLevel)
public enum AOALogLevel: Int {
    case none    = 0
    case fatal   = 1
    case error   = 2
    case warn    = 3
    case info    = 4
    case debug   = 5
    case verbose = 6
}

extension LogLevel {
    var aoaValue: AOALogLevel {
        switch self {
        case .none:    return .none
        case .fatal:   return .fatal
        case .error:   return .error
        case .warn:    return .warn
        case .info:    return .info
        case .debug:   return .debug
        case .verbose: return .verbose
        }
    }
    init(_ aoa: AOALogLevel) {
        switch aoa {
        case .none:    self = .none
        case .fatal:   self = .fatal
        case .error:   self = .error
        case .warn:    self = .warn
        case .info:    self = .info
        case .debug:   self = .debug
        case .verbose: self = .verbose
        @unknown default: self = .none
        }
    }
}

// MARK: - AOAPushErrorCode

/// ObjC-compatible wrapper for PushError.Code.
@objc(AOAPushErrorCode)
public enum AOAPushErrorCode: Int {
    case notInitialized        = 0
    case permissionDenied      = 1
    case apnsRegistrationFailed = 2
    case unknown               = 3
    case apnsCallbackNotReceived = 4
}

// MARK: - AOAInAppDismissReason

/// ObjC-compatible wrapper for InAppDismissReason.
@objc(AOAInAppDismissReason)
public enum AOAInAppDismissReason: Int {
    case closeButton = 0
    case swipe       = 1
    case backdrop    = 2
    case backButton  = 3
    case auto        = 4
    case paused      = 5
    case expired     = 6
    case system      = 7
}

extension InAppDismissReason {
    var aoaValue: AOAInAppDismissReason {
        switch self {
        case .closeButton: return .closeButton
        case .swipe:       return .swipe
        case .backdrop:    return .backdrop
        case .backButton:  return .backButton
        case .auto:        return .auto
        case .paused:      return .paused
        case .expired:     return .expired
        case .system:      return .system
        }
    }
}

// MARK: - AOAInAppErrorCode

/// ObjC-compatible wrapper for InAppError.Code.
@objc(AOAInAppErrorCode)
public enum AOAInAppErrorCode: Int {
    case iamNotEnabled       = 0
    case fetchFailed         = 1
    case renderTimeout       = 2
    case noEligibleMessages  = 3
    case consentNotGiven     = 4
    case previewNotFound     = 5
}

extension InAppError {
    /// Convert to NSError for ObjC consumption.
    var nsError: NSError {
        let code: AOAInAppErrorCode
        switch self.code {
        case .iamNotEnabled:      code = .iamNotEnabled
        case .fetchFailed:        code = .fetchFailed
        case .renderTimeout:      code = .renderTimeout
        case .noEligibleMessages: code = .noEligibleMessages
        case .consentNotGiven:    code = .consentNotGiven
        case .previewNotFound:    code = .previewNotFound
        }
        return NSError(
            domain: "AOAInAppErrorDomain",
            code: code.rawValue,
            userInfo: [NSLocalizedDescriptionKey: message]
        )
    }
}

// MARK: -

extension PushError {
    /// Convert to NSError for ObjC consumption.
    var nsError: NSError {
        let code: AOAPushErrorCode
        switch self.code {
        case .notInitialized:        code = .notInitialized
        case .permissionDenied:      code = .permissionDenied
        case .apnsRegistrationFailed: code = .apnsRegistrationFailed
        case .apnsCallbackNotReceived: code = .apnsCallbackNotReceived
        case .unknown:               code = .unknown
        }
        return NSError(
            domain: "AOAPushErrorDomain",
            code: code.rawValue,
            userInfo: [NSLocalizedDescriptionKey: message]
        )
    }
}

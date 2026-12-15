import Foundation

// MARK: - AOAPushDebug

/// ObjC-compatible facade for AppPushService.Debug.
@objc(AOAPushDebug)
public final class AOAPushDebug: NSObject {

    private override init() {}

    /// Current logging verbosity level.
    /// Set to AOALogLevelVerbose before `initialize` for full SDK logs.
    @objc
    public static var logLevel: AOALogLevel {
        get { AppPushService.Debug.logLevel.aoaValue }
        set { AppPushService.Debug.logLevel = LogLevel(newValue) }
    }

    /// Shows an in-app message built by the app as a test preview.
    /// See `AppPushService.Debug.showInAppMessage(_:)`. Callable from any thread: off the main
    /// thread it waits for the main thread, so don't call it from a thread the main thread waits on.
    @objc @discardableResult
    public static func showInAppMessage(_ messageJson: String) -> Bool {
        if Thread.isMainThread {
            return MainActor.assumeIsolated { AppPushService.Debug.showInAppMessage(messageJson) }
        }
        return DispatchQueue.main.sync { MainActor.assumeIsolated { AppPushService.Debug.showInAppMessage(messageJson) } }
    }

}

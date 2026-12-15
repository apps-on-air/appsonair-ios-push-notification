import Foundation

// MARK: - AppPushService.Debug namespace

extension AppPushService {

    /// Debug logging configuration.
    /// Call AppPushService.Debug.logLevel = .verbose before initialize() for full logs.
    public enum Debug {

        /// Current logging verbosity. Default is .warn, so errors and warnings always reach the
        /// console: a failure before JS (or any listener) starts would otherwise be invisible.
        /// Set to .verbose during development for full SDK output, or .none to silence it.
        /// The Info.plist key `AppsOnAirLogLevel` (none|fatal|error|warn|info|debug|verbose)
        /// sets it without code, read when initialize() runs.
        /// nonisolated(unsafe): logLevel is a simple write-once-on-startup setting.
        /// It is always set before the SDK begins async work, so no data race occurs in practice.
        public nonisolated(unsafe) static var logLevel: LogLevel = .warn

        /// Set the logging verbosity level.
        /// - Parameter level: .none, .fatal, .error, .warn, .info, .debug, or .verbose
        public static func setLogLevel(_ level: LogLevel) {
            logLevel = level
        }

        /// Shows an in-app message built by the app, for trying out templates and layouts
        /// without the console. `messageJson` is one entry of the `inapp/{lang}.json` `messages`
        /// array (`id`, `layout`, `html`, optional `style`, `pages`, `actions`).
        ///
        /// It is shown as a test preview: triggers, audience, schedule, frequency, `paused` and
        /// the IAM switch are ignored, no analytics are sent and nothing is counted. Lifecycle
        /// and click listeners are still told. Call after initialize(). For development only.
        ///
        /// - Returns: false when the JSON is not a valid message (the reason is logged) or the
        ///   SDK is not initialized.
        @MainActor
        @discardableResult
        public static func showInAppMessage(_ messageJson: String) -> Bool {
            IamRuntime.shared.showLocalPreview(messageJson)
        }
    }
}

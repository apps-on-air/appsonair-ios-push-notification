import Foundation

// MARK: - AOAInAppMessages
//
// Objective-C wrapper for AppPushService.InAppMessages. Listeners are held strongly until
// removed, as on the Swift side.

@objc(AOAInAppMessages)
public final class AOAInAppMessages: NSObject {

    // Main actor only; reached through `onMain`.
    @MainActor private static var lifecycleAdapters: [AOAInAppLifecycleAdapter] = []
    @MainActor private static var clickAdapters: [AOAInAppClickAdapter] = []

    /// Runs `work` on the main thread: at once when already there, else queued (item 80). Callers
    /// on other threads used to trap under Swift 6 isolation checks.
    private static func onMain(_ work: @escaping @MainActor () -> Void) {
        if Thread.isMainThread { MainActor.assumeIsolated(work) } else { DispatchQueue.main.async { work() } }
    }

    /// Reads on the main thread. Off it, this waits for the main thread (item 86): don't read
    /// from a thread the main thread is itself waiting on, or both stop.
    private static func readOnMain<T: Sendable>(_ work: @MainActor () -> T) -> T {
        if Thread.isMainThread { return MainActor.assumeIsolated(work) }
        return DispatchQueue.main.sync { MainActor.assumeIsolated(work) }
    }

    // MARK: Pause

    /// Readable and settable from any thread. Setting is queued to the main thread; reading off
    /// it waits for the main thread, so don't read it from a thread the main thread waits on.
    @objc public static var paused: Bool {
        get { readOnMain { AppPushService.InAppMessages.paused } }
        set { onMain { AppPushService.InAppMessages.paused = newValue } }
    }

    // MARK: Triggers

    /// `value`: NSString (at most 512 characters) or NSNumber (numbers and booleans).
    @objc public static func addTrigger(_ key: String, value: Any) {
        nonisolated(unsafe) let value = value
        onMain { AppPushService.InAppMessages.addTrigger(key, value: value) }
    }

    @objc public static func addTriggers(_ triggers: [String: Any]) {
        nonisolated(unsafe) let triggers = triggers
        onMain { AppPushService.InAppMessages.addTriggers(triggers) }
    }

    @objc public static func removeTrigger(_ key: String) {
        onMain { AppPushService.InAppMessages.removeTrigger(key) }
    }

    @objc public static func removeTriggers(_ keys: [String]) {
        onMain { AppPushService.InAppMessages.removeTriggers(keys) }
    }

    @objc public static func clearTriggers() {
        onMain { AppPushService.InAppMessages.clearTriggers() }
    }

    // MARK: Listeners

    @objc public static func addLifecycleListener(_ listener: AOAInAppLifecycleListener) {
        nonisolated(unsafe) let listener = listener
        onMain {
            guard !lifecycleAdapters.contains(where: { $0.target === listener }) else { return }
            let adapter = AOAInAppLifecycleAdapter(listener)
            lifecycleAdapters.append(adapter)
            AppPushService.InAppMessages.addLifecycleListener(adapter)
        }
    }

    @objc public static func removeLifecycleListener(_ listener: AOAInAppLifecycleListener) {
        nonisolated(unsafe) let listener = listener
        onMain {
            guard let i = lifecycleAdapters.firstIndex(where: { $0.target === listener }) else { return }
            AppPushService.InAppMessages.removeLifecycleListener(lifecycleAdapters.remove(at: i))
        }
    }

    @objc public static func addClickListener(_ listener: AOAInAppClickListener) {
        nonisolated(unsafe) let listener = listener
        onMain {
            guard !clickAdapters.contains(where: { $0.target === listener }) else { return }
            let adapter = AOAInAppClickAdapter(listener)
            clickAdapters.append(adapter)
            AppPushService.InAppMessages.addClickListener(adapter)
        }
    }

    @objc public static func removeClickListener(_ listener: AOAInAppClickListener) {
        nonisolated(unsafe) let listener = listener
        onMain {
            guard let i = clickAdapters.firstIndex(where: { $0.target === listener }) else { return }
            AppPushService.InAppMessages.removeClickListener(clickAdapters.remove(at: i))
        }
    }

    /// Return YES when the app opened the URL itself. Called on the main thread.
    @objc public static func setUrlHandler(_ handler: ((AOAInAppClickResult) -> Bool)?) {
        nonisolated(unsafe) let handler = handler
        onMain {
            guard let handler else { return AppPushService.InAppMessages.setUrlHandler(nil) }
            AppPushService.InAppMessages.setUrlHandler { handler(AOAInAppClickResult($0)) }
        }
    }

    /// Called on the main thread.
    @objc public static func setLocationPermissionHandler(_ handler: ((Bool) -> Void)?) {
        nonisolated(unsafe) let handler = handler
        onMain { AppPushService.InAppMessages.setLocationPermissionHandler(handler) }
    }
}

// MARK: - Adapters

@MainActor
private final class AOAInAppLifecycleAdapter: InAppLifecycleListener {
    let target: AOAInAppLifecycleListener
    init(_ target: AOAInAppLifecycleListener) { self.target = target }

    func iamWillDisplay(event: InAppWillDisplayEvent) { target.iamWillDisplay?(event: AOAInAppWillDisplayEvent(event)) }
    func iamDidDisplay(event: InAppDisplayEvent) { target.iamDidDisplay?(event: AOAInAppDisplayEvent(event)) }
    func iamWillDismiss(event: InAppWillDismissEvent) { target.iamWillDismiss?(event: AOAInAppWillDismissEvent(event)) }
    func iamDidDismiss(event: InAppDidDismissEvent) { target.iamDidDismiss?(event: AOAInAppDidDismissEvent(event)) }
}

@MainActor
private final class AOAInAppClickAdapter: InAppClickListener {
    let target: AOAInAppClickListener
    init(_ target: AOAInAppClickListener) { self.target = target }

    func iamDidClick(event: InAppClickEvent) { target.iamDidClick(event: AOAInAppClickEvent(event)) }
}

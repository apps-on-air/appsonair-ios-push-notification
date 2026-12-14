import Foundation

// MARK: - AOAInAppMessages
//
// Objective-C wrapper for AppPushService.InAppMessages. Listeners are held strongly until
// removed, as on the Swift side.

@objc(AOAInAppMessages)
@MainActor
public final class AOAInAppMessages: NSObject {

    private static var lifecycleAdapters: [AOAInAppLifecycleAdapter] = []
    private static var clickAdapters: [AOAInAppClickAdapter] = []

    // MARK: Pause

    @objc public static var paused: Bool {
        get { AppPushService.InAppMessages.paused }
        set { AppPushService.InAppMessages.paused = newValue }
    }

    // MARK: Triggers

    /// `value`: NSString (at most 512 characters) or NSNumber (numbers and booleans).
    @objc public static func addTrigger(_ key: String, value: Any) {
        AppPushService.InAppMessages.addTrigger(key, value: value)
    }

    @objc public static func addTriggers(_ triggers: [String: Any]) {
        AppPushService.InAppMessages.addTriggers(triggers)
    }

    @objc public static func removeTrigger(_ key: String) {
        AppPushService.InAppMessages.removeTrigger(key)
    }

    @objc public static func removeTriggers(_ keys: [String]) {
        AppPushService.InAppMessages.removeTriggers(keys)
    }

    @objc public static func clearTriggers() {
        AppPushService.InAppMessages.clearTriggers()
    }

    // MARK: Listeners

    @objc public static func addLifecycleListener(_ listener: AOAInAppLifecycleListener) {
        guard !lifecycleAdapters.contains(where: { $0.target === listener }) else { return }
        let adapter = AOAInAppLifecycleAdapter(listener)
        lifecycleAdapters.append(adapter)
        AppPushService.InAppMessages.addLifecycleListener(adapter)
    }

    @objc public static func removeLifecycleListener(_ listener: AOAInAppLifecycleListener) {
        guard let i = lifecycleAdapters.firstIndex(where: { $0.target === listener }) else { return }
        AppPushService.InAppMessages.removeLifecycleListener(lifecycleAdapters.remove(at: i))
    }

    @objc public static func addClickListener(_ listener: AOAInAppClickListener) {
        guard !clickAdapters.contains(where: { $0.target === listener }) else { return }
        let adapter = AOAInAppClickAdapter(listener)
        clickAdapters.append(adapter)
        AppPushService.InAppMessages.addClickListener(adapter)
    }

    @objc public static func removeClickListener(_ listener: AOAInAppClickListener) {
        guard let i = clickAdapters.firstIndex(where: { $0.target === listener }) else { return }
        AppPushService.InAppMessages.removeClickListener(clickAdapters.remove(at: i))
    }

    /// Return YES when the app opened the URL itself.
    @objc public static func setUrlHandler(_ handler: ((AOAInAppClickResult) -> Bool)?) {
        guard let handler else { return AppPushService.InAppMessages.setUrlHandler(nil) }
        AppPushService.InAppMessages.setUrlHandler { handler(AOAInAppClickResult($0)) }
    }

    @objc public static func setLocationPermissionHandler(_ handler: ((Bool) -> Void)?) {
        AppPushService.InAppMessages.setLocationPermissionHandler(handler)
    }
}

// MARK: - Adapters

@MainActor
private final class AOAInAppLifecycleAdapter: InAppLifecycleListener {
    let target: AOAInAppLifecycleListener
    init(_ target: AOAInAppLifecycleListener) { self.target = target }

    func iamWillDisplay(event: InAppWillDisplayEvent) { target.iamWillDisplay?(event: AOAInAppWillDisplayEvent(event)) }
    func iamDidDisplay(event: InAppDisplayEvent) { target.iamDidDisplay?(event: AOAInAppDisplayEvent(event)) }
    func iamWillDismiss(event: InAppDismissEvent) { target.iamWillDismiss?(event: AOAInAppDismissEvent(event)) }
    func iamDidDismiss(event: InAppDismissEvent) { target.iamDidDismiss?(event: AOAInAppDismissEvent(event)) }
}

@MainActor
private final class AOAInAppClickAdapter: InAppClickListener {
    let target: AOAInAppClickListener
    init(_ target: AOAInAppClickListener) { self.target = target }

    func iamDidClick(event: InAppClickEvent) { target.iamDidClick(event: AOAInAppClickEvent(event)) }
}

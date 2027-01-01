@_spi(AppsOnAirInternal) import AppsOnAir_Core
import Foundation
import UIKit
import UserNotifications
#if SWIFT_PACKAGE
import AppsOnAir_AppPush_Shared
#endif

// MARK: - AppPushService

@MainActor
public final class AppPushService: NSObject {

    public static let shared = AppPushService()

    internal var isConfigured = false
    /// Pending "no APNs callback" report; see registerForRemoteNotificationsWithWatchdog().
    private var apnsWatchdog: DispatchWorkItem?
    private var didReportMissingAPNsCallback = false
    internal let storage = PushStorage()
    /// Shared AppsOnAir_Core handle. Owns app-id resolution (from Info.plist) and
    /// network-reachability monitoring; also the source for AppsOnAirDeviceInfo.
    internal let core = AppsOnAirCoreServices()
    private weak var listener: PushListener?

    // MARK: - App config (set by configure())

    internal var _appId: String = ""
    internal var _appGroupId: String? = nil

    // MARK: - Persisted user state (loaded from UserDefaults in init)

    internal var tags: [String: String] = [:]
    /// Bumped on every local tag edit, so a response that was in flight meanwhile can't
    /// overwrite it (IAM item 13).
    internal var tagEdits = 0
    internal var language: String = Locale.current.languageCode ?? "en"
    internal var externalId: String? = nil
    internal var isOptedOut: Bool = false
    internal var aliases: [String: String] = [:]
    internal var emails: [String] = []

    // MARK: - Listener / observer collections

    internal var foregroundListeners: [NotificationLifecycleListener] = []
    internal var clickListeners: [NotificationClickListener] = []
    internal var permissionObservers: [NotificationPermissionObserver] = []
    internal var pushSubscriptionObservers: [PushSubscriptionObserver] = []
    internal var userStateObservers: [UserStateObserver] = []
    internal var previousPermission: Bool? = nil

    /// Last push-subscription snapshot broadcast to observers. Used by
    /// `firePushSubscriptionChange()` to suppress no-op notifications.
    internal var lastPushSubscriptionState: PushSubscriptionState? = nil

    /// Set once after an entitlement-missing APNs error (code 3000) has been
    /// reported, so a misconfigured app does not emit it on every cold launch.
    internal var didReportEntitlementError = false

    /// Notifications already processed by `handleWillPresent` / `handleDidReceive` this
    /// process, keyed by `deliveryKey(for:)`. One delivery can reach the SDK twice: once
    /// through the SDK's hook on a host-owned notification delegate (Notifee, a Flutter
    /// plugin, the AppDelegate) and again when that delegate forwards it manually. The
    /// second call is a no-op so events and callbacks fire exactly once.
    internal var presentedNotifications: [String: UNNotificationPresentationOptions] = [:]
    internal var handledResponses: Set<String> = []
    /// Insertion order for the two caches above, so they stay bounded.
    internal var handledDeliveryOrder: [String] = []

    /// Set true after the backend has accepted this device's subscription
    /// (`POST /v1/subscriptions` → 2xx). The SDK registers exactly once per
    /// launch: the trigger is `initialize()` + an available push token.
    internal var didRegisterSubscription = false
    /// True while the one allowed `/v1/subscriptions` request is on the wire, so
    /// overlapping triggers (initialize / token / connectivity) don't double-POST.
    internal var subscriptionRequestInFlight = false

    /// True while a token-rotation `PATCH /v1/subscriptions/<id>` is on the wire,
    /// so a burst of APNs token callbacks doesn't fire overlapping PATCHes.
    internal var pushTokenUpdateInFlight = false

    /// Sync calls waiting on this launch's `subscriptionId` — appended by
    /// `runOnceSubscriptionReady` whenever `updateSubscriptionEnabledIfReady`,
    /// `syncExternalIdIfReady`, and the other `…IfReady` orchestrators below are
    /// invoked before `POST /v1/subscriptions` has returned one (e.g. the user
    /// answers the OS permission prompt, or calls `login()`, while registration
    /// is still on the wire). Drained, in the order queued, by
    /// `registerSubscriptionIfReady` the moment it assigns a `subscriptionId`, so
    /// none of these calls is silently dropped by the race.
    internal var pendingSubscriptionActions: [() -> Void] = []

    /// Syncs waiting for their turn that read their value when they run. A second change of
    /// the same kind meanwhile needs no request of its own.
    internal var queuedSyncs: Set<SyncKind> = []
    /// Tags / aliases added since the last request left, sent together in one POST.
    internal var tagBatch: KeyValueBatch?
    internal var aliasBatch: KeyValueBatch?
    /// Tags / aliases whose POST failed for now: they join the next one.
    internal var unsentTags: [String: String] = [:]
    internal var unsentAliases: [String: String] = [:]
    /// Tag requests not answered yet: a response's tags must not replace the local ones.
    internal var pendingTagRequests = 0
    /// User data requests (tags, aliases, email, user id) go out one at a time, in order.
    internal var userDataQueue: [(_ done: @escaping () -> Void) -> Void] = []
    internal var userDataRequestInFlight = false
    /// Goes up on `logout()`: what the previous user queued is dropped, not sent for the next one.
    internal var userGeneration = 0
    /// The user id the backend accepted this launch, and for which subscription.
    internal var syncedExternalId: (subscriptionId: String, externalId: String)?
    /// The push token the backend holds, from this launch's registration or a token PATCH.
    internal var syncedPushToken: String?
    /// True from `logout()` until its subscription is replaced (or the DELETE failed). Other
    /// syncs wait, so a `login()` right after lands on the new subscription, not the deleted one.
    internal var isReplacingSubscription = false
    /// `logout()` came while a registration was on the wire: its subscription is replaced after it.
    internal var logoutAfterRegistration = false
    /// Retries of a failed registration, this launch.
    internal var registrationRetries = 0
    internal static let registrationRetryDelays: [TimeInterval] = [5, 15, 45]
    private static let maxRetryAfter: TimeInterval = 300

    internal enum SyncKind { case enabled, externalId, optIn, language }

    /// Key/value pairs that leave in one request.
    internal final class KeyValueBatch {
        var values: [String: String] = [:]
    }

    /// Last-known OS notification authorization status. Refreshed on `initialize()`,
    /// on every app foreground, and after each permission request. Backs the
    /// synchronous `Notifications.permission` / `.permissionNative` / `.canRequestPermission`.
    internal var cachedAuthorizationStatus: UNAuthorizationStatus = .notDetermined

    /// In-memory mirror of `UNUserNotificationCenter.current()`'s registered categories,
    /// seeded once at `initialize()` (see `seedNotificationCategories()`) and kept current
    /// as `handleWillPresent` adds action-button categories from incoming payloads. Lets
    /// registration stay a synchronous merge-and-set instead of an async round trip on
    /// every foreground notification.
    internal var knownNotificationCategories: Set<UNNotificationCategory> = []

    private override init() {
        super.init()
        // Load persisted user state
        externalId = UserDefaults.standard.string(forKey: "com.appsonair.push.externalId")
        isOptedOut = UserDefaults.standard.bool(forKey: "com.appsonair.push.isOptedOut")
        language = UserDefaults.standard.string(forKey: "com.appsonair.push.language")
                   ?? (Locale.current.languageCode ?? "en")
        if let data = UserDefaults.standard.data(forKey: "com.appsonair.push.tags"),
           let decoded = try? JSONDecoder().decode([String: String].self, from: data) {
            tags = decoded
        }
        if let data = UserDefaults.standard.data(forKey: "com.appsonair.push.aliases"),
           let decoded = try? JSONDecoder().decode([String: String].self, from: data) {
            aliases = decoded
        }
        if let data = UserDefaults.standard.data(forKey: "com.appsonair.push.emails"),
           let decoded = try? JSONDecoder().decode([String].self, from: data) {
            emails = decoded
        }
    }

    // MARK: - Public API

    /// Call once at app launch before anything else.
    /// Renamed from `configure()` to align with Android (`AppPushService.initialize`).
    ///
    /// The app ID is resolved by AppsOnAir_Core from your app target's Info.plist.
    /// Add an `AppsonairAppId` (or legacy `AppsOnAirAPIKey`) String entry:
    /// `<key>AppsonairAppId</key><string>your-app-id</string>`
    /// In DEBUG builds a missing entry traps — AppsOnAir_Core calls `exit(-1)`.
    ///
    /// The App Group used to share data with the Notification Service Extension
    /// (delivery receipts, running badge counts) is read from the project itself,
    /// so there is no argument for it. See `resolveAppGroupId()`:
    ///   1. an `AppsOnAirAppGroup` String in the app's Info.plist;
    ///   2. the convention `group.<main-app-bundle-id>.appsonair`.
    /// The resolved ID still has to be a real App Group enabled on both the app and NSE
    /// targets, or the shared `UserDefaults` suite is unavailable and NSE features
    /// degrade silently.
    ///
    /// - Parameters:
    ///   - debug:   Print SDK logs to console. Keep false in production.
    ///   - swizzle: true (default) — SDK captures APNs token automatically, no AppDelegate code needed.
    ///              false — call handleAPNsToken() manually from your AppDelegate.
    public static func initialize(
        debug: Bool = false,
        swizzle: Bool = true
    ) {
        // Guard against double-initialization — calling initialize() more than once
        // would register duplicate NotificationCenter observers (session lifecycle,
        // permission cache refresh, badge auto-clear) causing every foreground/background
        // event to fire handlers multiple times.
        guard !shared.isConfigured else {
            log("initialize() called more than once — ignored. Call it exactly once at app launch.", level: .warn)
            return
        }

        // Launch-time logging without code: Info.plist "AppsOnAirLogLevel". Applied before
        // anything else here, so the APNs and registration steps that follow are logged too.
        if let raw = Bundle.main.object(forInfoDictionaryKey: "AppsOnAirLogLevel") as? String {
            if let level = LogLevel(name: raw) {
                AppPushService.Debug.logLevel = level
            } else {
                log("Info.plist AppsOnAirLogLevel \"\(raw)\" is not one of none, fatal, error, warn, info, debug, verbose — ignored.", level: .warn)
            }
        }

        // AppsOnAir_Core reads the app ID from Info.plist ("AppsonairAppId" /
        // "AppsOnAirAPIKey") and starts network-reachability monitoring.
        // DEBUG builds trap here (exit(-1)) when the key is missing.
        shared.core.initialize()
        let appId = shared.core.appId
        guard !appId.isEmpty else {
            log("initialize() failed — add an 'AppsonairAppId' String entry to your app's Info.plist.", level: .error)
            return
        }
        // Legacy debug flag — raises logLevel to .debug, never lowers a more verbose setting
        if debug && AppPushService.Debug.logLevel < .debug {
            AppPushService.Debug.logLevel = .debug
        }
        shared._appId = appId
        shared._appGroupId = resolveAppGroupId()
        shared.isConfigured = true

        // Write shared data to App Group so the Notification Service Extension can read it.
        // NSE runs in a separate process and cannot link AppsOnAir_Core, so it needs a
        // copy of deviceId here. In-process code reads AppPushService.deviceId directly.
        if let groupId = shared._appGroupId, let groupDefaults = UserDefaults(suiteName: groupId) {
            groupDefaults.set(appId,    forKey: AppsOnAirStorageKeys.AppGroup.appId)
            groupDefaults.set(deviceId, forKey: AppsOnAirStorageKeys.AppGroup.deviceId)
            groupDefaults.set(groupId,  forKey: AppsOnAirStorageKeys.AppGroup.appGroupId)
            if let sid = subscriptionId {
                groupDefaults.set(sid, forKey: AppsOnAirStorageKeys.AppGroup.subscriptionId)
            }
            groupDefaults.synchronize()
            log("App Group '\(groupId)' configured for NSE delivery receipts.", level: .debug)
        } else if let groupId = shared._appGroupId {
            log("App Group '\(groupId)' resolved but its UserDefaults suite is unavailable — " +
                "enable the App Group capability on the app target. NSE features are disabled.", level: .warn)
        }

        log("SDK ready. appId=\(appId) deviceId=\(deviceId)", level: .debug)

        // Seed the SDK's category cache with whatever the host app already registered
        // (async — no completion needed) so the first action-button payload merges
        // instead of clobbering the host's own categories. See `registerActionCategoryIfNeeded`.
        UNUserNotificationCenter.current().getNotificationCategories { categories in
            let box = CategoriesBox(categories: categories)
            Task { @MainActor in
                AppPushService.shared.knownNotificationCategories = box.categories
            }
        }

        // Start the network reachability listener unconditionally so that when the device
        // goes offline and reconnects, the event queue is flushed immediately — regardless
        // of whether any runWhenConnected actions are pending. Without this, the reconnect
        // flush only fires when runWhenConnected is called while offline, which is not
        // guaranteed if the device was online for every call at launch.
        AppsOnAirNetworkMonitor.startMonitoring()

        // Start session tracking — observes UIApplication foreground/background lifecycle
        // and drives the Session Tracking API (Start/End Session) per its contract.
        AppsOnAirSessionManager.shared.start()

        // In-app messaging: loads the saved config and files so messages can show before the
        // registration response arrives; creates no WebView.
        IamRuntime.shared.start(appId: appId)

        // Fetch the shared device/app metadata snapshot from AppsOnAir_Core.
        // Asynchronous — registrationPayload() falls back to Bundle/UIDevice until it lands.
        AppsOnAirDeviceInfo.prime()
        // Run the jailbreak heuristic off the main thread — it does a sandboxed
        // file write that can visibly stall the main thread if run inline during
        // subscriptionBody()'s construction (i.e. at launch, alongside the
        // permission prompt). isJailbroken reads false until this lands.
        AppsOnAirDeviceInfo.primeJailbreakCheck()

        // Prime the notification-permission cache and keep it fresh on every foreground
        // so Notifications.permission / .canRequestPermission can be read synchronously.
        refreshPermissionCache()
        NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { _ in
            Task { @MainActor in
                AppPushService.refreshPermissionCache()
                AppPushService.clearBadgeOnForegroundIfEnabled()
            }
        }
        // Cold launch: clear the badge the app was launched with.
        clearBadgeOnForegroundIfEnabled()

        // AOA: Swizzler intercepts APNs callbacks automatically — no AppDelegate code needed
        if swizzle {
            PushAppDelegateSwizzler.swizzle()
        }

        // AOA: register with APNs on every
        // launch, independent of notification permission.
        // `registerForRemoteNotifications()` shows no UI and only needs the
        // aps-environment entitlement; iOS returns a device token even when
        // permission is .notDetermined or .denied. Permission governs whether a
        // notification is *displayed*, not whether a token is issued.
        if autoRegisterForRemoteNotifications {
            #if targetEnvironment(simulator)
            let mockToken = "SIMULATOR-\(deviceId)"
            shared.storage.saveApnsToken(mockToken)
            log("Simulator — no real APNs. Stored mock token so the /subscriptions flow can run.", level: .debug)
            firePushSubscriptionChange()
            shared.listener?.onAPNsTokenUpdated(token: mockToken, environment: .sandbox)
            #else
            registerForRemoteNotificationsWithWatchdog()
            #endif
        } else {
            log("autoRegisterForRemoteNotifications disabled — token acquired only after requestPermission().", level: .debug)
        }

        // AOA: register this device's subscription with the backend — ONCE per
        // launch. No-ops here until a push token exists; handleAPNsToken() calls
        // this again the moment the token arrives. The POST itself is gated on
        // connectivity via AppsOnAirNetworkMonitor.
        registerSubscriptionIfReady(reason: .initialize)
    }

    /// Register a listener to receive push events and errors.
    public static func setListener(_ listener: PushListener?) {
        shared.listener = listener
    }

    /// The per-install device identifier — the single source of truth for
    /// `device_id` everywhere in the SDK.
    ///
    /// Sourced from AppsOnAir_Core (`AppsOnAirCoreServices.deviceId`) so the whole
    /// AppsOnAir SDK family reports the same value for a given install. Core resolves
    /// it from `UserDefaults`, falling back to the identifier-for-vendor (IDFV) and
    /// then a freshly generated UUID. It is **not** Keychain-backed: a reinstall,
    /// "clear data", or a restore onto a new device yields a new ID, and the backend
    /// then treats the install as a new device / subscription. Stable only for the
    /// life of one install.
    ///
    /// `nonisolated` and synchronous: Core resolves it from `UserDefaults` only,
    /// with no dependency on `initialize()`, so non-`@MainActor` callers
    /// (`PushEvent.init`, `AppsOnAirEventQueue`) can read it directly instead of a
    /// cached copy. The App Group mirror written by `initialize()` exists solely for
    /// the Notification Service Extension, which runs in another process and cannot
    /// link AppsOnAir_Core.
    public nonisolated static var deviceId: String {
        AppsOnAirCoreServices.deviceId
    }

    /// Backend-assigned subscription ID for this device.
    /// Set automatically by the SDK after a successful POST /v1/subscriptions response.
    /// Nil until the first successful registration.
    public static var subscriptionId: String? {
        get { shared.storage.subscriptionId }
        set {
            guard let id = newValue else { return }
            shared.storage.saveSubscriptionId(id)
            // Mirror to App Group so the Notification Service Extension can include it in receipts.
            if let groupId = shared._appGroupId,
               let groupDefaults = UserDefaults(suiteName: groupId) {
                groupDefaults.set(id, forKey: AppsOnAirStorageKeys.AppGroup.subscriptionId)
                groupDefaults.synchronize()
            }
            log("Subscription ID set: \(id)", level: .debug)
        }
    }

    /// Manually set the subscription ID. For internal SDK use only — the SDK sets
    /// this automatically from the POST /v1/subscriptions response. Only call this
    /// if your integration bypasses the SDK's registration flow.
    public static func setSubscriptionId(_ id: String) {
        guard !id.isEmpty else {
            log("setSubscriptionId() failed — id cannot be empty.", level: .error)
            return
        }
        subscriptionId = id
        IamRuntime.shared.onSubscriptionIdChanged()
    }

    /// - Warning: Deprecated. The test-device flag is set by the AppsOnAir backend when you
    ///   register a device in the console. Setting this property locally has no effect —
    ///   it is no longer sent to AppsOnAir. This property will be removed in a future release.
    @available(*, deprecated, message: "No longer sent to AppsOnAir. Setting it has no effect. Register the device as a test device from the AppsOnAir console instead.")
    public static var isTestDevice: Bool {
        get { UserDefaults.standard.bool(forKey: "com.appsonair.push.isTestDevice") }
        set {
            UserDefaults.standard.set(newValue, forKey: "com.appsonair.push.isTestDevice")
            log("isTestDevice is deprecated and no longer sent. Setting it has no effect.", level: .warn)
        }
    }

    /// Reads aps-environment directly from the app's embedded entitlements.
    /// This is 100% accurate — no extra APNs calls needed.
    /// Defaults to .production if entitlement cannot be read (safe for App Store builds).
    public static var apnsEnvironment: APNsEnvironment {
        // App Store / TestFlight builds do not include embedded.mobileprovision
        guard let path = Bundle.main.path(forResource: "embedded", ofType: "mobileprovision"),
              let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
              // Profile is UTF-8 with binary sections — isoLatin1 reads it safely
              let content = String(data: data, encoding: .isoLatin1),
              content.contains("aps-environment") else {
            return .production
        }
        // development = sandbox (debug/Xcode/Ad-hoc), production = App Store/TestFlight
        return content.contains("<string>development</string>") ? .sandbox : .production
    }

    // MARK: - Subscription / opt-in state

    /// Whether the SDK registers with APNs automatically at launch, so a
    /// device token (and a subscription record) is acquired regardless of
    /// notification permission.
    ///
    /// `true` (default). Set `<key>AppsOnAirDisableAutoRegister</key><true/>` in
    /// the app's Info.plist to opt out and only register after `requestPermission()`.
    public static var autoRegisterForRemoteNotifications: Bool = {
        !(Bundle.main.object(forInfoDictionaryKey: "AppsOnAirDisableAutoRegister") as? Bool ?? false)
    }()

    /// The `enabled` flag reported to the backend `/subscriptions` endpoint.
    ///
    /// `true` only when the device has an APNs token, the user has not called
    /// `User.pushSubscription.optOut()`, **and** the OS currently grants
    /// notification permission. A device with a token but denied/undetermined
    /// permission is still a valid subscription (it can take silent pushes) — it
    /// just reports `enabled = false`.
    public static var isOptedIn: Bool {
        guard let token = shared.storage.getApnsToken(), !token.isEmpty else { return false }
        return !shared.isOptedOut && Notifications.permission
    }

    /// Broadcast a push-subscription change to observers registered through
    /// `AppPushService.User.pushSubscription.addObserver(_:)`. Fires when the APNs
    /// token first arrives or refreshes, when the backend returns a
    /// `subscriptionId`, and when notification permission flips. No-ops when
    /// neither the token nor the opt-in state actually changed.
    internal static func firePushSubscriptionChange() {
        let current = PushSubscriptionState(token: shared.storage.getApnsToken(), optedIn: isOptedIn)
        let previous = shared.lastPushSubscriptionState ?? current
        shared.lastPushSubscriptionState = current
        guard previous.token != current.token || previous.optedIn != current.optedIn else { return }
        let change = PushSubscriptionChangedState(previous: previous, current: current)
        shared.pushSubscriptionObservers.forEach { $0.onPushSubscriptionDidChange(state: change) }
    }

    /// Register this device's push subscription with the backend — ONCE per app
    /// launch. The trigger is `initialize()` + an available push token:
    ///
    ///   • called at the end of `initialize()` (token may already be cached), and
    ///   • called again from `handleAPNsToken()` the moment the token arrives.
    ///
    /// It no-ops if already registered, if a request is in flight, before
    /// `initialize()`, or while there is no push token. The actual POST is
    /// deferred to `AppsOnAirNetworkMonitor.runWhenConnected` so it only leaves
    /// the device when AppsOnAir_Core reports connectivity. Once connected,
    /// `AppsOnAirSessionManager.endStaleSessionIfNeeded` closes any session left
    /// open from a previous run (killed/crashed while backgrounded) before the
    /// POST fires, so a reopen never registers on top of a still-open session.
    /// The raw URLSession result is parsed here — `AppsOnAirSubscriptionAPI`
    /// only does transport.
    internal static func registerSubscriptionIfReady(reason: AppsOnAirSyncReason) {
        guard shared.isConfigured else { return }
        guard !shared.didRegisterSubscription else {
            log("subscription already registered this launch — skip (\(reason))", level: .debug)
            return
        }
        guard !shared.subscriptionRequestInFlight else {
            log("subscription request already in flight — skip (\(reason))", level: .debug)
            return
        }
        guard !shared.isReplacingSubscription || reason == .logout else {
            log("logout is replacing the subscription — skip (\(reason))", level: .debug)
            return
        }
        guard let token = shared.storage.getApnsToken(), !token.isEmpty else {
            log("no push token yet — subscription deferred (\(reason))", level: .info)
            return
        }

        log("subscription ready to register (\(reason)) — waiting for connectivity", level: .debug)
        AppsOnAirNetworkMonitor.runWhenConnected {
            // State may have changed while queued for connectivity.
            guard !shared.didRegisterSubscription, !shared.subscriptionRequestInFlight,
                  !shared.isReplacingSubscription || reason == .logout else { return }
            shared.subscriptionRequestInFlight = true

            // On reopen, a sessionId can survive from a previous run that was
            // killed/crashed while backgrounded (its End Session PATCH never
            // landed). Close it before registering and opening a new session.
            AppsOnAirSessionManager.shared.endStaleSessionIfNeeded {
                log("POST /v1/subscriptions (\(reason))", level: .debug)
                let tagEditsAtStart = shared.tagEdits
                let sentToken = shared.storage.getApnsToken()
                let sentExternalId = shared.externalId

                AppsOnAirSubscriptionAPI.registerDevice { data, response, error in
                    shared.subscriptionRequestInFlight = false
                    let status = (response as? HTTPURLResponse)?.statusCode ?? -1
                    let replaceNow = shared.logoutAfterRegistration
                    shared.logoutAfterRegistration = false

                    if replaceNow, error != nil || !(200..<300).contains(status) {
                        shared.isReplacingSubscription = false
                        if subscriptionId != nil { deleteSubscriptionOnLogout(); return }
                    }
                    if let error {
                        log("/v1/subscriptions error (\(reason)): \(error.localizedDescription)", level: .error)
                        retryRegistration(after: nil)
                        return
                    }
                    let bodyText = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                    log("/v1/subscriptions HTTP \(status) (\(reason)): \(bodyText)", level: .debug)

                    guard (200..<300).contains(status) else {
                        log("/v1/subscriptions non-2xx — not marking registered", level: .error)
                        if status == 408 || status == 429 || status >= 500 {
                            let header = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Retry-After")
                            retryRegistration(after: header.flatMap(TimeInterval.init))
                        }
                        return
                    }

                    // Success — this is the one registration for this launch.
                    shared.didRegisterSubscription = true
                    shared.registrationRetries = 0
                    shared.syncedPushToken = sentToken
                    shared.storage.markRegistrationComplete()

                    guard let data,
                          let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                        log("/v1/subscriptions 2xx but response body was not JSON", level: .warn)
                        return
                    }
                    let sid = (json["subscriptionId"] as? String)
                        ?? (json["subscription_id"] as? String)
                        ?? ((json["data"] as? [String: Any])?["subscriptionId"] as? String)
                    if let sid, !sid.isEmpty {
                        log("/v1/subscriptions subscriptionId=\(sid)", level: .info)
                        setSubscriptionId(sid)              // persists + mirrors to App Group
                        firePushSubscriptionChange()
                        // Run any sync calls that raced this registration — e.g. a
                        // permission grant/denial, login()/logout(), a tag change, or
                        // a language override that fired before this POST returned —
                        // in the order they were queued.
                        shared.isReplacingSubscription = false
                        if replaceNow {
                            deleteSubscriptionOnLogout()
                            return
                        }
                        // The registration carried the user too.
                        shared.syncedExternalId = sentExternalId.map { (sid, $0) }
                        resendUnsentUserData()
                        drainPendingSubscriptionActions()

                        // Registering already counts as a session start (Session Tracking
                        // API contract) — adopt the sessionId returned alongside it.
                        if let sessionId = json["sessionId"] as? String, !sessionId.isEmpty {
                            AppsOnAirSessionManager.shared.adopt(sessionId: sessionId)
                        }

                        // IAM config and the subscription's tags come back with it (items 11, 13).
                        applyIamResponse(json, source: "subscription response", tagEditsAtStart: tagEditsAtStart, externalIdAtStart: sentExternalId)
                    } else {
                        log("/v1/subscriptions 2xx but no subscriptionId in response", level: .warn)
                    }
                }
            }
        }
    }

    /// Tries a failed registration again after 5, 15 and 45 s (or the server's `Retry-After`),
    /// as on Android. After that, the next session or launch tries.
    private static func retryRegistration(after retryAfter: TimeInterval?) {
        guard shared.registrationRetries < registrationRetryDelays.count else {
            log("/v1/subscriptions retries used up — next try on a new session.", level: .warn)
            return
        }
        let delay = min(max(0, retryAfter ?? registrationRetryDelays[shared.registrationRetries]), maxRetryAfter)
        shared.registrationRetries += 1
        log("/v1/subscriptions retry \(shared.registrationRetries)/\(registrationRetryDelays.count) in \(delay)s", level: .info)
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            registerSubscriptionIfReady(reason: .retry)
        }
    }

    /// Sends the tags and aliases whose request failed, or that were added before `initialize()`.
    internal static func resendUnsentUserData() {
        if !shared.unsentTags.isEmpty { syncTagsIfReady(added: [:], reason: .retry) }
        if !shared.unsentAliases.isEmpty { syncAliasesIfReady(added: [:], reason: .retry) }
    }

    private static func drainPendingSubscriptionActions() {
        guard !shared.pendingSubscriptionActions.isEmpty else { return }
        let queued = shared.pendingSubscriptionActions
        shared.pendingSubscriptionActions.removeAll()
        log("flushing \(queued.count) queued subscription sync call(s)", level: .debug)
        queued.forEach { $0() }
    }

    /// Runs `action` on the next main-actor turn, once the subscription is ready and the device
    /// online. Changes of the same kind made before then are covered by that one request, so
    /// `action` must read the value it sends.
    private static func syncOnce(_ kind: SyncKind, reason: AppsOnAirSyncReason, _ action: @escaping () -> Void) {
        guard shared.isConfigured, shared.queuedSyncs.insert(kind).inserted else { return }
        syncNextTurn(reason: reason) {
            shared.queuedSyncs.remove(kind)
            action()
        }
    }

    private static func syncNextTurn(reason: AppsOnAirSyncReason, _ action: @escaping () -> Void) {
        guard shared.isConfigured else { return }
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                runOnceSubscriptionReady(reason: reason) { AppsOnAirNetworkMonitor.runWhenConnected { action() } }
            }
        }
    }

    /// `syncNextTurn` for what belongs to the user: one request at a time, in the order the calls
    /// were made, and none for a user who logged out meanwhile. `send` must call `done` once.
    private static func syncUserData(reason: AppsOnAirSyncReason, _ send: @escaping (_ done: @escaping () -> Void) -> Void) {
        let generation = shared.userGeneration
        syncNextTurn(reason: reason) {
            shared.userDataQueue.append { done in
                generation == shared.userGeneration ? send(done) : done()
            }
            sendNextUserData()
        }
    }

    private static func sendNextUserData() {
        guard !shared.userDataRequestInFlight, !shared.userDataQueue.isEmpty else { return }
        shared.userDataRequestInFlight = true
        shared.userDataQueue.removeFirst()({
            shared.userDataRequestInFlight = false
            sendNextUserData()
        })
    }

    /// Run `action` now if a `subscriptionId` already exists; otherwise append it
    /// to `pendingSubscriptionActions` to run, in the order queued, the moment
    /// `registerSubscriptionIfReady` succeeds and assigns one. Centralizes the
    /// "wait for registration, don't drop" behavior shared by every `…IfReady`
    /// sync orchestrator below.
    private static func runOnceSubscriptionReady(reason: AppsOnAirSyncReason, _ action: @escaping () -> Void) {
        guard shared.isConfigured else { return }
        guard !shared.isReplacingSubscription, let sid = subscriptionId, !sid.isEmpty else {
            log("no subscriptionId yet — queued until registration completes (\(reason))")
            shared.pendingSubscriptionActions.append(action)
            return
        }
        action()
    }

    /// PATCH the backend subscription's `enabled` flag so it matches the current
    /// notification-permission status — `true` when granted, `false` otherwise.
    ///
    /// Same deferral as `registerSubscriptionIfReady()`: the request is handed to
    /// `AppsOnAirNetworkMonitor.runWhenConnected` and only leaves the device once
    /// AppsOnAir_Core reports connectivity. No-ops before `initialize()`. While
    /// there is no `subscriptionId` yet, the call is queued (`runOnceSubscriptionReady`)
    /// and runs the moment `registerSubscriptionIfReady` assigns one — e.g. the user
    /// answers the permission prompt before `POST /v1/subscriptions` returns. The
    /// permission value is re-read inside the connectivity closure so a late send
    /// reflects reality.
    internal static func updateSubscriptionEnabledIfReady(reason: AppsOnAirSyncReason) {
        syncOnce(.enabled, reason: reason) {
            let enabled = Notifications.permission
            log("PATCH /v1/subscriptions enabled=\(enabled) (\(reason))")
            AppsOnAirSubscriptionAPI.updateSubscription(enabled: enabled) { _, response, error in
                logOutcome("enabled PATCH", reason, response, error)
            }
        }
    }

    /// PATCH the backend subscription with a rotated APNs push token (iOS reissues tokens after
    /// restore-from-backup, some OS upgrades, and app reinstalls), unless this launch's
    /// registration already carried it. Before that registration has finished, it waits for it.
    /// The token is read when the request leaves, so a late send has the newest one.
    internal static func updatePushTokenIfRotated(reason: AppsOnAirSyncReason) {
        guard shared.isConfigured else { return }
        // This launch's registration has not finished: it carries the new token, or, if it left
        // with the old one, this runs after it. Never next to it, where the old token could win.
        guard shared.didRegisterSubscription else {
            shared.pendingSubscriptionActions.append { updatePushTokenIfRotated(reason: reason) }
            return
        }
        guard !shared.pushTokenUpdateInFlight else { return }  // it re-checks when it lands
        runOnceSubscriptionReady(reason: reason) {
            AppsOnAirNetworkMonitor.runWhenConnected {
                let token = shared.storage.getApnsToken()
                guard !shared.pushTokenUpdateInFlight, token != shared.syncedPushToken else { return }
                shared.pushTokenUpdateInFlight = true
                log("PATCH /v1/subscriptions push_token (\(reason))")
                AppsOnAirSubscriptionAPI.updatePushToken { _, response, error in
                    shared.pushTokenUpdateInFlight = false
                    if logOutcome("push_token PATCH", reason, response, error) { shared.syncedPushToken = token }
                    // Rotated again while this one was on the wire.
                    if shared.storage.getApnsToken() != token { updatePushTokenIfRotated(reason: reason) }
                }
            }
        }
    }

    /// PATCH the backend subscription's `external_id` with the user of the last `login(_:)`,
    /// read when the request leaves. Skipped when the backend already accepted the same user for
    /// this subscription in this launch, and after a `logout()`, which replaces the subscription.
    internal static func syncExternalIdIfReady(reason: AppsOnAirSyncReason) {
        guard shared.isConfigured, shared.queuedSyncs.insert(.externalId).inserted else { return }
        syncUserData(reason: reason) { done in
            shared.queuedSyncs.remove(.externalId)
            guard let externalId = shared.externalId, let sid = subscriptionId else { done(); return }
            if let synced = shared.syncedExternalId, synced == (sid, externalId) {
                log("external_id already synced this launch — skip (\(reason))")
                done()
                return
            }
            // Unknown until the answer: a request that timed out may have arrived.
            shared.syncedExternalId = nil
            log("PATCH /v1/subscriptions external_id=\(externalId) (\(reason))")
            AppsOnAirSubscriptionAPI.updateExternalId(externalId) { _, response, error in
                if logOutcome("external_id PATCH", reason, response, error) {
                    shared.syncedExternalId = (sid, externalId)
                }
                done()
            }
        }
    }

    /// DELETE /v1/subscriptions/<id> to remove the backend subscription tied to the now
    /// logged-out user, then register a fresh, anonymous one in its place. Every sync made after
    /// `logout()` waits for the new subscription. If the DELETE fails, the existing subscription
    /// stays and the waiting syncs go to it.
    internal static func deleteSubscriptionOnLogout() {
        guard shared.isConfigured else { return }
        // A registration on the wire may carry the user: replace its subscription after it.
        if shared.subscriptionRequestInFlight {
            shared.logoutAfterRegistration = true
            shared.isReplacingSubscription = true
            return
        }
        // Nothing registered yet (the registration to come is anonymous), or already on it.
        guard let sid = subscriptionId, !sid.isEmpty, !shared.isReplacingSubscription else { return }
        shared.isReplacingSubscription = true
        AppsOnAirNetworkMonitor.runWhenConnected {
            log("DELETE /v1/subscriptions/\(sid) (logout)")
            AppsOnAirSubscriptionAPI.deleteSubscription { _, response, error in
                guard logOutcome("subscription DELETE", .logout, response, error) else {
                    log("Subscription not deleted — keeping the existing one.", level: .error)
                    shared.isReplacingSubscription = false
                    drainPendingSubscriptionActions()
                    return
                }

                // Backend subscription is gone — drop the local id (and its App
                // Group mirror) and register a fresh, anonymous subscription.
                shared.storage.clearSubscriptionId()
                if let groupId = shared._appGroupId,
                   let groupDefaults = UserDefaults(suiteName: groupId) {
                    groupDefaults.removeObject(forKey: AppsOnAirStorageKeys.AppGroup.subscriptionId)
                    groupDefaults.synchronize()
                }
                // Its session went with it.
                shared.storage.clearSession()
                shared.storage.resetRegistrationRequired()
                shared.didRegisterSubscription = false
                registerSubscriptionIfReady(reason: .logout)
            }
        }
    }

    /// Logs how a sync request ended. True for a 2xx.
    @discardableResult
    private static func logOutcome(_ what: String, _ reason: AppsOnAirSyncReason, _ response: URLResponse?, _ error: Error?) -> Bool {
        let status = (response as? HTTPURLResponse)?.statusCode ?? -1
        let isSuccess = error == nil && (200..<300).contains(status)
        log("\(what) \(error.map { "error: \($0.localizedDescription)" } ?? "HTTP \(status)") (\(reason))",
            level: isSuccess ? .debug : .error)
        return isSuccess
    }

    /// Offline, a timeout or a server error: worth sending again. Not a request the server refused.
    private static func mayRetry(_ response: URLResponse?, _ error: Error?) -> Bool {
        guard error == nil, let status = (response as? HTTPURLResponse)?.statusCode else { return true }
        return status == 408 || status == 429 || status >= 500
    }

    /// POST /v1/subscriptions/<id>/opt-in or …/opt-out so the backend
    /// subscription's opt-in state matches the SDK's local state after
    /// `User.pushSubscription.optIn()` / `optOut()`.
    ///
    /// Same deferral as `updateSubscriptionEnabledIfReady()`: the request is
    /// handed to `AppsOnAirNetworkMonitor.runWhenConnected` and only leaves the
    /// device once AppsOnAir_Core reports connectivity. No-ops before
    /// `initialize()`. While there is no `subscriptionId` yet, the call is queued
    /// and runs once `registerSubscriptionIfReady` assigns one. `isOptedOut` is
    /// re-read inside the connectivity closure so a rapid `optOut()` / `optIn()`
    /// toggle only sends the final state.
    internal static func syncOptInStateIfReady(reason: AppsOnAirSyncReason) {
        syncOnce(.optIn, reason: reason) {
            let optedOut = shared.isOptedOut
            log("POST /v1/subscriptions \(optedOut ? "opt-out" : "opt-in") (\(reason))")
            AppsOnAirSubscriptionAPI.updateOptInState(optedOut: optedOut) { _, response, error in
                logOutcome("opt-in state POST", reason, response, error)
            }
        }
    }

    /// PATCH /v1/subscriptions/<id>/language so the backend subscription's
    /// language matches the SDK's local override after `User.setLanguage(_:)`.
    ///
    /// Same deferral as `syncOptInStateIfReady()`: the request is handed to
    /// `AppsOnAirNetworkMonitor.runWhenConnected` and only leaves the device once
    /// AppsOnAir_Core reports connectivity. No-ops before `initialize()`. While
    /// there is no `subscriptionId` yet, the call is queued and runs once
    /// `registerSubscriptionIfReady` assigns one. `shared.language` is re-read
    /// inside the connectivity closure so a rapid sequence of `setLanguage()`
    /// calls only sends the final value.
    internal static func syncLanguageIfReady(reason: AppsOnAirSyncReason) {
        syncOnce(.language, reason: reason) {
            let language = shared.language
            log("PATCH /v1/subscriptions language=\(language) (\(reason))")
            AppsOnAirSubscriptionAPI.updateLanguage(language) { _, response, error in
                logOutcome("language PATCH", reason, response, error)
            }
        }
    }

    /// POST /v1/subscriptions/<id>/tags with the tags `User.addTag()` / `User.addTags()` added.
    /// Tags added before the request leaves share it: a loop of `addTag()`, or everything added
    /// while offline or not yet registered, is one POST.
    internal static func syncTagsIfReady(added: [String: String], reason: AppsOnAirSyncReason) {
        // Before initialize(): sent once registered.
        guard shared.isConfigured else { shared.unsentTags.merge(added) { $1 }; return }
        if let batch = shared.tagBatch {
            batch.values.merge(added) { $1 }
            return
        }
        let batch = KeyValueBatch()
        batch.values = shared.unsentTags.merging(added) { $1 }
        shared.unsentTags = [:]
        guard !batch.values.isEmpty else { return }
        shared.tagBatch = batch
        shared.pendingTagRequests += 1
        let generation = shared.userGeneration
        syncUserData(reason: reason) { done in
            if shared.tagBatch === batch { shared.tagBatch = nil }
            let values = batch.values
            guard !values.isEmpty else {
                shared.pendingTagRequests -= 1
                done()
                return
            }
            log("POST /v1/subscriptions tags \(values.keys.sorted()) (\(reason))")
            AppsOnAirSubscriptionAPI.updateTags(values) { _, response, error in
                let isSuccess = logOutcome("tags POST", reason, response, error)
                if generation == shared.userGeneration {
                    shared.pendingTagRequests -= 1
                    if !isSuccess, mayRetry(response, error) {
                        // Not what was changed or removed since.
                        let still = values.filter { shared.tags[$0.key] == $0.value }
                        shared.unsentTags.merge(still) { current, _ in current }
                    }
                }
                done()
            }
        }
    }

    /// POST /v1/subscriptions/<id>/tags/remove so the given keys are dropped from
    /// the backend subscription's tag set after `User.removeTag()` /
    /// `User.removeTags()`.
    ///
    /// Same deferral as `syncTagsIfReady()`: the request is handed to
    /// `AppsOnAirNetworkMonitor.runWhenConnected` and only leaves the device once
    /// AppsOnAir_Core reports connectivity. No-ops before `initialize()`, or when
    /// `keys` is empty. While there is no `subscriptionId` yet, the call is
    /// queued and runs once `registerSubscriptionIfReady` assigns one. The keys
    /// are captured as passed — they have already been removed from
    /// `shared.tags`, so they cannot be re-derived inside the closure.
    internal static func syncTagRemovalIfReady(keys: [String], reason: AppsOnAirSyncReason) {
        let keys = keys.filter { !$0.isEmpty }
        for key in keys {
            shared.unsentTags[key] = nil
            shared.tagBatch?.values[key] = nil
        }
        guard shared.isConfigured, !keys.isEmpty else { return }
        // A tag added after this one belongs in a request after the removal.
        shared.tagBatch = nil
        shared.pendingTagRequests += 1
        let generation = shared.userGeneration
        syncUserData(reason: reason) { done in
            log("POST /v1/subscriptions tags/remove \(keys) (\(reason))")
            AppsOnAirSubscriptionAPI.removeTags(keys) { _, response, error in
                logOutcome("tags/remove POST", reason, response, error)
                if generation == shared.userGeneration { shared.pendingTagRequests -= 1 }
                done()
            }
        }
    }

    /// PATCH /v1/subscriptions/<id> with `{ "email": <String|null> }` so the backend
    /// subscription reflects the most recent `User.addEmail()` / `User.removeEmail()`
    /// call. Mirrors Android: pass the address to set it, nil to clear it.
    ///
    /// Same deferral as `syncTagsIfReady()`: the request is handed to
    /// `AppsOnAirNetworkMonitor.runWhenConnected` and only leaves the device once
    /// AppsOnAir_Core reports connectivity. No-ops before `initialize()`. While
    /// there is no `subscriptionId` yet, the call is queued and runs once
    /// `registerSubscriptionIfReady` assigns one.
    internal static func syncEmailIfReady(email: String?, reason: AppsOnAirSyncReason) {
        syncUserData(reason: reason) { done in
            log("PATCH /v1/subscriptions email \(email == nil ? "cleared" : "set") (\(reason))")
            AppsOnAirSubscriptionAPI.updateEmail(email) { _, response, error in
                logOutcome("email PATCH", reason, response, error)
                done()
            }
        }
    }

    /// POST /v1/subscriptions/<id>/alias with the aliases `User.addAlias()` / `User.addAliases()`
    /// added, batched like `syncTagsIfReady()`.
    internal static func syncAliasesIfReady(added: [String: String], reason: AppsOnAirSyncReason) {
        // Before initialize(): sent once registered.
        guard shared.isConfigured else { shared.unsentAliases.merge(added) { $1 }; return }
        if let batch = shared.aliasBatch {
            batch.values.merge(added) { $1 }
            return
        }
        let batch = KeyValueBatch()
        batch.values = shared.unsentAliases.merging(added) { $1 }
        shared.unsentAliases = [:]
        guard !batch.values.isEmpty else { return }
        shared.aliasBatch = batch
        let generation = shared.userGeneration
        syncUserData(reason: reason) { done in
            if shared.aliasBatch === batch { shared.aliasBatch = nil }
            let values = batch.values
            guard !values.isEmpty else {
                done()
                return
            }
            log("POST /v1/subscriptions alias \(values.keys.sorted()) (\(reason))")
            AppsOnAirSubscriptionAPI.updateAliases(values) { _, response, error in
                let isSuccess = logOutcome("alias POST", reason, response, error)
                if generation == shared.userGeneration {
                    if !isSuccess, mayRetry(response, error) {
                        // Not what was changed or removed since.
                        let still = values.filter { shared.aliases[$0.key] == $0.value }
                        shared.unsentAliases.merge(still) { current, _ in current }
                    }
                }
                done()
            }
        }
    }

    /// POST /v1/subscriptions/<id>/alias/remove so the given labels are dropped from
    /// the backend subscription's alias map after `User.removeAlias()` /
    /// `User.removeAliases()`.
    ///
    /// Same deferral as `syncTagRemovalIfReady()`: the request is handed to
    /// `AppsOnAirNetworkMonitor.runWhenConnected` and only leaves the device once
    /// AppsOnAir_Core reports connectivity. No-ops before `initialize()`, or when
    /// `labels` is empty. While there is no `subscriptionId` yet, the call is
    /// queued and runs once `registerSubscriptionIfReady` assigns one. The labels
    /// are captured as passed — they have already been removed from
    /// `shared.aliases`, so they cannot be re-derived inside the closure.
    internal static func syncAliasRemovalIfReady(labels: [String], reason: AppsOnAirSyncReason) {
        let labels = labels.filter { !$0.isEmpty }
        for label in labels {
            shared.unsentAliases[label] = nil
            shared.aliasBatch?.values[label] = nil
        }
        guard shared.isConfigured, !labels.isEmpty else { return }
        shared.aliasBatch = nil
        syncUserData(reason: reason) { done in
            log("POST /v1/subscriptions alias/remove \(labels) (\(reason))")
            AppsOnAirSubscriptionAPI.removeAliases(labels) { _, response, error in
                logOutcome("alias/remove POST", reason, response, error)
                done()
            }
        }
    }

    /// GET /v1/subscriptions/<id>/tags and refresh the local tag cache
    /// (`shared.tags`, persisted to UserDefaults) from the backend response.
    ///
    /// Backs `User.getTags()` — that call returns the cache synchronously
    /// and schedules this refresh so the next read reflects the
    /// backend. Same deferral as `syncTagsIfReady()`: the request is handed to
    /// `AppsOnAirNetworkMonitor.runWhenConnected` and only leaves the device once
    /// AppsOnAir_Core reports connectivity. No-ops before `initialize()` (calling
    /// `completion` with the unchanged local cache). While there is no
    /// `subscriptionId` yet, the call is queued and runs once
    /// `registerSubscriptionIfReady` assigns one — `completion` is held until then
    /// rather than firing early with a stale cache.
    ///
    /// `completion` (main actor) receives the freshly parsed tag map on success,
    /// or the unchanged local cache when the request could not be sent, errored,
    /// returned non-2xx, or had an unparseable body.
    internal static func refreshTagsIfReady(
        reason: AppsOnAirSyncReason,
        completion: (@MainActor ([String: String]) -> Void)? = nil
    ) {
        guard shared.isConfigured else { completion?(shared.tags); return }
        runOnceSubscriptionReady(reason: reason) {
            guard let sid = subscriptionId, !sid.isEmpty else { completion?(shared.tags); return }
            log("tags refresh ready (\(reason)) — waiting for connectivity")
            AppsOnAirNetworkMonitor.runWhenConnected {
                log("GET /v1/subscriptions/\(sid)/tags (\(reason))")
                let tagEditsAtStart = shared.tagEdits

                AppsOnAirSubscriptionAPI.fetchTags { data, response, error in
                    let status = (response as? HTTPURLResponse)?.statusCode ?? -1
                    if let error {
                        log("tags GET error (\(reason)): \(error.localizedDescription)")
                        completion?(shared.tags)
                        return
                    }
                    let bodyText = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                    log("tags GET HTTP \(status) (\(reason)): \(bodyText)")

                    guard (200..<300).contains(status),
                          let remote = AppsOnAirSubscriptionAPI.parseTagsResponse(data) else {
                        completion?(shared.tags)
                        return
                    }
                    // Edited since: the local tags are newer than this answer.
                    guard shared.tagEdits == tagEditsAtStart, shared.pendingTagRequests == 0, shared.unsentTags.isEmpty else {
                        completion?(shared.tags)
                        return
                    }

                    shared.tags = remote
                    if let encoded = try? JSONEncoder().encode(remote) {
                        UserDefaults.standard.set(encoded, forKey: "com.appsonair.push.tags")
                    }
                    log("local tag cache refreshed from backend (\(remote.count) tag(s))")
                    completion?(remote)
                }
            }
        }
    }

    /// Ask the user for notification permission and register with APNs.
    /// Renamed from `requestAuthorization()` to align with Android (`AppPushService.Notifications.requestPermission`).
    /// The permission dialog is shown on both device and simulator. On simulator the APNs
    /// device token is unavailable, so a mock token is emitted after the user grants permission.
    public static func requestPermission() {
        guard shared.isConfigured else {
            emitError(code: .notInitialized, message: "Call AppPushService.initialize() before requesting permission.")
            return
        }

        // requestAuthorization completion is called on an arbitrary background thread.
        // Hop back to @MainActor before touching any SDK state or UIKit.
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge, .sound]) { granted, error in
            Task { @MainActor in
                if let error {
                    emitError(code: .permissionDenied, message: "Notification permission request failed: \(error.localizedDescription)")
                    return
                }
                if granted {
                    log("Notification permission granted.", level: .info)
                    #if targetEnvironment(simulator)
                    let mockToken = "SIMULATOR-\(deviceId)"
                    let alreadyHasToken = shared.storage.getApnsToken() == mockToken
                    shared.storage.saveApnsToken(mockToken)
                    // Only fire if initialize() hasn't already fired it (autoRegisterForRemoteNotifications = true).
                    if !alreadyHasToken {
                        shared.listener?.onAPNsTokenUpdated(token: mockToken, environment: .sandbox)
                    }
                    #else
                    // Token was already requested at launch; re-assert so a fresh
                    // token callback fires if that first registration failed.
                    registerForRemoteNotificationsWithWatchdog()
                    #endif
                    // Permission just flipped on — notify local subscription observers.
                    // (No backend call here: the device subscription is registered
                    // once per launch by registerSubscriptionIfReady().)
                    firePushSubscriptionChange()
                } else {
                    log("Notification permission denied by user.", level: .warn)
                    emitError(code: .permissionDenied, message: "User denied notification permission. Ask them to enable it in Settings.")
                }
                checkPermissionChange()
            }
        }
    }

    // MARK: - Login / Logout

    /// Link this device to an identified user in your system.
    /// Call after the user signs in. All tags, aliases, and subscription state are associated with this externalId.
    /// Unlabeled argument for a concise call site.
    public static func login(_ externalId: String) {
        guard !externalId.isEmpty else {
            log("login() failed — externalId cannot be empty.", level: .error)
            return
        }
        let someoneElseLeft = shared.externalId != nil && shared.externalId != externalId
        shared.externalId = externalId
        UserDefaults.standard.set(externalId, forKey: "com.appsonair.push.externalId")
        if someoneElseLeft { IamRuntime.shared.onUserLeft() }
        log("User logged in. externalId=\(externalId)", level: .debug)
        let state = UserChangedState(current: UserState(externalId: externalId, appsOnAirId: deviceId))
        shared.userStateObservers.forEach { $0.onUserStateDidChange(state: state) }
        // Link the identified user on the backend subscription —
        // PATCH /v1/subscriptions/<id> { "external_id": <externalId> }, gated on connectivity.
        syncExternalIdIfReady(reason: .login)
    }

    /// Unlink this device from the identified user. Reverts to anonymous state.
    /// Call on user sign-out. Tags, aliases, email, and externalId are cleared locally.
    public static func logout() {
        shared.externalId = nil
        shared.tags = [:]
        shared.aliases = [:]
        shared.emails = []
        // Set for the user who just left, and not sent yet: drop it.
        shared.userGeneration += 1
        shared.tagEdits += 1
        shared.pendingTagRequests = 0
        shared.tagBatch = nil
        shared.aliasBatch = nil
        shared.unsentTags = [:]
        shared.unsentAliases = [:]
        shared.syncedExternalId = nil
        shared.queuedSyncs.remove(.externalId)
        UserDefaults.standard.removeObject(forKey: "com.appsonair.push.externalId")
        UserDefaults.standard.removeObject(forKey: "com.appsonair.push.tags")
        UserDefaults.standard.removeObject(forKey: "com.appsonair.push.aliases")
        UserDefaults.standard.removeObject(forKey: "com.appsonair.push.emails")
        IamRuntime.shared.onUserLeft()
        log("User logged out. Reverted to anonymous.", level: .debug)
        let state = UserChangedState(current: UserState(externalId: nil, appsOnAirId: deviceId))
        shared.userStateObservers.forEach { $0.onUserStateDidChange(state: state) }
        // Remove the backend subscription tied to the now-logged-out user and
        // register a fresh, anonymous one in its place —
        // DELETE /v1/subscriptions/<id>, gated on connectivity; on success, POST
        // /v1/subscriptions again to create the new anonymous subscription.
        deleteSubscriptionOnLogout()
    }

    // MARK: - Consent

    /// Set to true if your app requires explicit user consent before the SDK can send data.
    /// When true, SDK functionality is gated on consentGiven.
    public static var consentRequired: Bool {
        get { UserDefaults.standard.bool(forKey: "com.appsonair.push.consentRequired") }
        set {
            let before = hasConsent
            UserDefaults.standard.set(newValue, forKey: "com.appsonair.push.consentRequired")
            if hasConsent != before { IamRuntime.shared.onConsentChanged(hasConsent) }
        }
    }

    /// Data may be collected: consent is not required, or it was given.
    internal static var hasConsent: Bool { !consentRequired || consentGiven }

    /// Grant or revoke user consent. Only relevant when consentRequired is true.
    public static var consentGiven: Bool {
        get { UserDefaults.standard.bool(forKey: "com.appsonair.push.consentGiven") }
        set {
            let before = hasConsent
            UserDefaults.standard.set(newValue, forKey: "com.appsonair.push.consentGiven")
            log("Consent \(newValue ? "given" : "revoked").", level: .info)
            if hasConsent != before { IamRuntime.shared.onConsentChanged(hasConsent) }
        }
    }

    // MARK: - Notification Management

    /// Returns `true` if the user has granted notification permission (alert, badge, or sound).
    ///
    /// Checks the current `UNAuthorizationStatus` asynchronously.
    /// - `.authorized`   — user explicitly granted permission.
    /// - `.provisional`  — quiet notifications granted (iOS 12+).
    /// - `.ephemeral`    — granted for App Clips only.
    /// All other statuses (`.denied`, `.notDetermined`) return `false`.
    ///
    /// Call this before showing in-app prompts or gating notification-dependent features.
    public static func isPermissionGranted() async -> Bool {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral: return true
        default: return false
        }
    }

    /// Remove all notifications posted by this app from the notification center,
    /// lock screen, and banner history.
    ///
    /// Use this when the user reads all messages inside the app and the
    /// notification center should be cleared to match in-app state.
    public static func clearAllNotifications() {
        UNUserNotificationCenter.current().removeAllDeliveredNotifications()
        log("All delivered notifications cleared.", level: .debug)
    }

    // MARK: - Badge management
    //
    // The SDK maintains a running badge count instead of letting
    // every push overwrite the icon with whatever `aps.badge` it carried.
    //
    //   • The Notification Service Extension applies `badge` / `badge_increment` from the
    //     payload and stores the running total in the App Group
    //     (`com.appsonair.push.badgeCount`). Requires an App Group + `mutable-content: 1`.
    //   • On foreground the main app resets that total to 0 — UNLESS the host app set
    //     `autoClearBadgeOnForeground = false` (or `AppsOnAirDisableBadgeClearing` in
    //     Info.plist). In that mode nothing is cleared on foreground; instead the SDK
    //     subtracts 1 from the running total for every notification the user opens, so
    //     tapping 1 of 5 stacked notifications leaves the icon showing 4.
    //   • `setBadgeCount` / `incrementBadgeCount` / `clearBadgeCount` keep the icon and
    //     the shared total in sync so manual and push-driven changes don't fight.

    private static let badgeCountKey = AppsOnAirStorageKeys.AppGroup.badgeCount

    /// Controls what the SDK does with the badge when the app is opened.
    ///
    /// - `true` (default): the app-icon badge and the shared running total are reset to
    ///   `0` every time the app enters the foreground.
    /// - `false`: the badge is **not** cleared on foreground. Instead the SDK subtracts
    ///   `1` from the running total for each notification the user opens, so tapping one
    ///   of several stacked notifications counts it down (5 → 4 → …) instead of zeroing.
    ///   The host app writes no code for this — it happens inside `handleDidReceive`.
    ///
    /// Set it in code, or add `<key>AppsOnAirDisableBadgeClearing</key><true/>` to the
    /// app's Info.plist (that key `true` ⇒ this flag `false`).
    public static var autoClearBadgeOnForeground: Bool = {
        !(Bundle.main.object(forInfoDictionaryKey: "AppsOnAirDisableBadgeClearing") as? Bool ?? false)
    }()

    /// The running badge total the SDK is tracking (as last written to the App Group).
    /// Falls back to the live icon badge number when no App Group is configured.
    public static var badgeCount: Int {
        if let groupId = shared._appGroupId, let g = UserDefaults(suiteName: groupId) {
            return g.integer(forKey: badgeCountKey)
        }
        return UIApplication.shared.applicationIconBadgeNumber
    }

    /// Set the badge count shown on the app icon, and sync the shared running total.
    ///
    /// - Parameter count: The number to display. Pass `0` to hide the badge.
    ///
    /// Uses `UNUserNotificationCenter.setBadgeCount(_:)` on iOS 16+ and the deprecated
    /// `UIApplication.applicationIconBadgeNumber` on iOS 15. Requires notification
    /// permission; if denied, the system ignores the call.
    public static func setBadgeCount(_ count: Int) {
        let clamped = max(0, count)
        applyIconBadge(clamped)
        writeSharedBadgeCount(clamped)
        log("Badge count set to \(clamped).", level: .debug)
    }

    /// Add `delta` (may be negative) to the current badge count. Clamped at 0.
    @discardableResult
    public static func incrementBadgeCount(by delta: Int) -> Int {
        let next = max(0, badgeCount + delta)
        setBadgeCount(next)
        return next
    }

    /// Clear the app icon badge and the shared running total. Shortcut for `setBadgeCount(0)`.
    public static func clearBadgeCount() {
        setBadgeCount(0)
    }

    /// Called on cold launch and on every foreground. No-op unless
    /// `autoClearBadgeOnForeground` is set.
    internal static func clearBadgeOnForegroundIfEnabled() {
        guard autoClearBadgeOnForeground else { return }
        // Only touch things if there is actually a badge to clear.
        guard badgeCount != 0 || UIApplication.shared.applicationIconBadgeNumber != 0 else { return }
        applyIconBadge(0)
        writeSharedBadgeCount(0)
        log("Badge cleared on foreground.", level: .debug)
    }

    private static func applyIconBadge(_ count: Int) {
        if #available(iOS 16.0, *) {
            UNUserNotificationCenter.current().setBadgeCount(count) { error in
                if let error {
                    Task { @MainActor in
                        AppPushService.log("setBadgeCount failed: \(error.localizedDescription)", level: .error)
                    }
                }
            }
        } else {
            DispatchQueue.main.async {
                UIApplication.shared.applicationIconBadgeNumber = count
            }
        }
    }

    private static func writeSharedBadgeCount(_ count: Int) {
        guard let groupId = shared._appGroupId,
              let groupDefaults = UserDefaults(suiteName: groupId) else { return }
        groupDefaults.set(count, forKey: badgeCountKey)
    }

    // MARK: - APNs callback handlers
    // Called automatically by swizzler, or manually if swizzle: false.

    public static func handleAPNsToken(_ deviceToken: Data) {
        cancelAPNsWatchdog()
        guard !deviceToken.isEmpty else {
            emitError(code: .apnsRegistrationFailed, message: "Received empty APNs token. Try re-running the app.")
            return
        }
        // AOA: Convert raw Data to hex string — this is the token sent to backend/Postman
        let hex = deviceToken.map { String(format: "%02x", $0) }.joined()
        // AOA: Read environment from entitlements — sandbox (debug) or production (App Store)
        let env = apnsEnvironment
        log("APNs token received. environment=\(env.rawValue) token=\(hex.prefix(12))…", level: .debug)

        // Compare against the token we had before overwriting it — a non-empty
        // previous value that differs means APNs rotated the token.
        let previousToken = shared.storage.getApnsToken()
        let isNewToken = previousToken == nil || previousToken != hex
        let didRotate = (previousToken.map { !$0.isEmpty && $0 != hex }) ?? false

        shared.storage.saveApnsToken(hex)
        shared.didReportEntitlementError = false   // a token means the entitlement is fine
        firePushSubscriptionChange()

        // The push token is what initialize()'s registration was waiting on —
        // nudge the one-shot device registration now that it exists. No-ops if
        // already registered this launch.
        registerSubscriptionIfReady(reason: .apnsToken)

        // If the token rotated after this device was already registered, push the
        // new token to the backend with PATCH /v1/subscriptions/<id>. No-ops when
        // there is no subscriptionId yet — the POST above carries the new token.
        if didRotate {
            log("APNs token rotated — updating existing subscription.", level: .debug)
            updatePushTokenIfRotated(reason: .apnsTokenRotated)
        }

        // Only fire the listener when the token is genuinely new or changed.
        // APNs can call didRegisterForRemoteNotificationsWithDeviceToken more than
        // once per launch (e.g. initialize() + requestPermission() both call
        // registerForRemoteNotifications()). Suppress the duplicate when the token
        // hasn't changed so the developer's onAPNsTokenUpdated is called exactly once
        // per unique token.
        guard isNewToken else { return }
        shared.listener?.onAPNsTokenUpdated(token: hex, environment: env)
    }

    public static func handleAPNsRegistrationError(_ error: Error) {
        cancelAPNsWatchdog()
        let nsError = error as NSError
        let reason: String
        switch nsError.code {
        case 3000:
            // Now that registration is attempted on every cold launch, only surface
            // this permanent config error once per process to avoid spamming onError.
            if shared.didReportEntitlementError { return }
            shared.didReportEntitlementError = true
            reason = "Push entitlement is missing. Enable Push Notifications in Xcode → Signing & Capabilities."
        case 3010: reason = "Push is not supported on this device or simulator."
        default:   reason = error.localizedDescription
        }
        emitError(code: .apnsRegistrationFailed, message: "APNs registration failed: \(reason)")
    }

    public static func handleWillPresent(notification: UNNotification) -> UNNotificationPresentationOptions {
        // An in-app test preview is the SDK's own: no banner, no push listeners (IAM item 10).
        if IamRuntime.shared.handlePreviewPush(notification.request.content.userInfo) { return [] }
        let key = deliveryKey(for: notification)
        if let options = shared.presentedNotifications[key] {
            log("Notification already handled (foreground) — skipping duplicate. id=\(notification.request.identifier)", level: .debug)
            return options
        }
        let options = presentNotification(notification)
        shared.presentedNotifications[key] = options
        rememberHandledDelivery(key)
        return options
    }

    private static func presentNotification(_ notification: UNNotification) -> UNNotificationPresentationOptions {
        let push = PushNotification.from(notification.request.content)
        log("Notification received (foreground). payload=\(notification.request.content)", level: .debug)
        registerActionCategoryIfNeeded(for: notification.request.content)
        let event = NotificationWillDisplayEvent(notification: push)
        // Fire all foreground lifecycle listeners — any one can call preventDefault()
        shared.foregroundListeners.forEach { $0.onWillDisplay(event: event) }
        // Also fire legacy listener
        shared.listener?.onNotificationReceived(notification: push)
        checkPermissionChange()

        // Enqueue a DELIVERED event — mirrors Android: delivery is tracked in all app
        // states (foreground, background, killed). Flush immediately so the event reaches
        // the backend while the process is alive, rather than waiting for next app open.
        AppsOnAirEventQueue.shared.enqueue(PushEvent(
            type: .delivered,
            notificationId: push.id,
            subscriptionId: subscriptionId,
            sendId: push.sendId
        ))
        AppsOnAirEventQueue.shared.flush()

        // If any listener suppressed display, return empty options
        return event.isPreventDefault ? [] : [.banner, .badge, .sound]
    }

    // MARK: - Action buttons (foreground fallback)

    /// `Set<UNNotificationCategory>` isn't `Sendable`; this lets the result of
    /// `getNotificationCategories` cross from its background completion handler into a
    /// `Task { @MainActor in }` without tripping strict-concurrency checks. Safe because
    /// the category set is read-only data handed off once, never mutated concurrently.
    private struct CategoriesBox: @unchecked Sendable {
        let categories: Set<UNNotificationCategory>
    }

    /// One entry of the payload's `actions` array (§9.1) — mirrors the identical private
    /// type in `AppsOnAirNotificationServiceExtension.swift`. The two targets share no
    /// common dependency, so this is intentionally duplicated rather than shared.
    private struct PushActionDefinition {
        let id: String
        let title: String
        let foreground: Bool
        let destructive: Bool
    }

    private static func actionDefinitions(from userInfo: [AnyHashable: Any]) -> [PushActionDefinition] {
        guard let list = userInfo["actions"] as? [[String: Any]] else { return [] }
        return list.compactMap { entry in
            guard let id = entry["id"] as? String, let title = entry["title"] as? String else { return nil }
            return PushActionDefinition(
                id: id,
                title: title,
                foreground: (entry["foreground"] as? Bool) ?? false,
                destructive: (entry["destructive"] as? Bool) ?? false
            )
        }
    }

    /// Best-effort fallback for payloads that reach the app **without** an NSE having run
    /// (no `mutable-content: 1`, or no Notification Service Extension target configured).
    /// When an NSE *is* configured, it already registered the category and assigned
    /// `content.categoryIdentifier` before this notification was ever handed to iOS — see
    /// `AppPushServiceExtension.registerActionCategory`, the reliable path.
    ///
    /// This path cannot do the same: `UNNotification` here is read-only, so the SDK cannot
    /// assign a category identifier retroactively. It can only register a category under
    /// whatever identifier the backend already put in `aps.category`, synchronously, right
    /// before `willPresent` returns — early enough for the current banner in practice, but
    /// not an Apple-documented guarantee, since there is no public API to force a category
    /// lookup to happen after this point and before the system renders it.
    private static func registerActionCategoryIfNeeded(for content: UNNotificationContent) {
        let userInfo = content.userInfo
        let actions = actionDefinitions(from: userInfo)
        guard !actions.isEmpty else { return }

        guard let apsCategory = (userInfo["aps"] as? [AnyHashable: Any])?["category"] as? String,
              !apsCategory.isEmpty else {
            // The Notification Service Extension already assigned a category: the buttons show.
            guard content.categoryIdentifier.isEmpty else { return }
            log("'actions' present but 'aps.category' is missing on a foreground notification " +
                "with no NSE to assign one — action buttons will not render. Either set " +
                "aps.category, or add a Notification Service Extension (AppsOnAirPushServiceExt) " +
                "which can assign one automatically.", level: .warn)
            return
        }

        // Already registered from an earlier notification with this same category — skip
        // the redundant setNotificationCategories call.
        if shared.knownNotificationCategories.contains(where: { $0.identifier == apsCategory }) {
            return
        }

        let unActions = actions.map { def -> UNNotificationAction in
            var options: UNNotificationActionOptions = []
            if def.foreground { options.insert(.foreground) }
            if def.destructive { options.insert(.destructive) }
            return UNNotificationAction(identifier: def.id, title: def.title, options: options)
        }
        let category = UNNotificationCategory(
            identifier: apsCategory, actions: unActions, intentIdentifiers: [], options: []
        )

        shared.knownNotificationCategories = shared.knownNotificationCategories
            .filter { $0.identifier != apsCategory }
        shared.knownNotificationCategories.insert(category)
        UNUserNotificationCenter.current().setNotificationCategories(shared.knownNotificationCategories)
        log("Registered action category '\(apsCategory)' with \(actions.count) button(s).", level: .debug)
    }

    public static func handleDidReceive(response: UNNotificationResponse) {
        // Tapping a test preview's notification shows the preview; no push listeners or events.
        if response.actionIdentifier == UNNotificationDefaultActionIdentifier,
           IamRuntime.shared.handlePreviewPush(response.notification.request.content.userInfo) { return }
        let key = deliveryKey(for: response.notification) + "|" + response.actionIdentifier
        guard shared.handledResponses.insert(key).inserted else {
            log("Notification response already handled — skipping duplicate. id=\(response.notification.request.identifier)", level: .debug)
            return
        }
        rememberHandledDelivery(key)

        let push = PushNotification.from(response.notification.request.content)
        // UNNotificationDefaultActionIdentifier means body tap (not a custom action button)
        let actionId: String? = response.actionIdentifier == UNNotificationDefaultActionIdentifier
            ? nil
            : response.actionIdentifier
        let clickEvent = NotificationClickEvent(
            notification: push,
            result: NotificationClickResult(actionId: actionId, url: push.launchUrl)
        )
        shared.clickListeners.forEach { $0.onClick(event: clickEvent) }
        // Also fire legacy listener
        shared.listener?.onNotificationOpened(notification: push)

        // Badge upkeep. When the host app has NOT disabled foreground clearing, the
        // didBecomeActive observer zeroes the badge on open and there is nothing to do
        // here. When clearing IS disabled (autoClearBadgeOnForeground == false /
        // AppsOnAirDisableBadgeClearing == true), the SDK instead counts the badge down
        // by 1 for every notification the user acts on — body tap or action button —
        // keeping the icon in step with the notifications the user has cleared.
        if !autoClearBadgeOnForeground {
            let remaining = incrementBadgeCount(by: -1)
            log("Notification opened — running badge total decremented to \(remaining).", level: .debug)
        }

        // Enqueue click/open event and flush immediately — mirrors Android which also calls
        // flush() on notification tap. Body tap → POST /v1/events/opened.
        // Action-button tap → POST /v1/events/clicked (see AppsOnAirEventQueue).
        AppsOnAirEventQueue.shared.enqueue(PushEvent(
            type: actionId == nil ? .opened : .clicked,
            notificationId: push.id,
            subscriptionId: subscriptionId,
            actionId: actionId,
            sendId: push.sendId
        ))
        AppsOnAirEventQueue.shared.flush()
        log(
            "Notification \(actionId == nil ? "opened" : "clicked (action: \(actionId!))")." +
            " notifId=\(push.id ?? "nil") subscriptionId=\(subscriptionId ?? "nil")" +
            " sendId=\(push.sendId ?? "nil")",
            level: .info
        )
    }

    /// Identifies one delivery of a notification. The delivery date is part of the key
    /// because apps can reuse a request identifier (e.g. a daily local reminder), and
    /// each new delivery must still be processed.
    private static func deliveryKey(for notification: UNNotification) -> String {
        "\(notification.request.identifier)|\(notification.date.timeIntervalSinceReferenceDate)"
    }

    private static func rememberHandledDelivery(_ key: String) {
        shared.handledDeliveryOrder.append(key)
        guard shared.handledDeliveryOrder.count > 64 else { return }
        let evicted = shared.handledDeliveryOrder.removeFirst()
        shared.presentedNotifications.removeValue(forKey: evicted)
        shared.handledResponses.remove(evicted)
    }

    // MARK: - Silent Push

    /// Called when a silent push (content-available: 1) arrives.
    /// Perform lightweight background work and call completion when done.
    public static var onSilentPushReceived: ((_ userInfo: [AnyHashable: Any], _ completion: @escaping (UIBackgroundFetchResult) -> Void) -> Void)?

    public static func handleSilentPush(
        _ userInfo: [AnyHashable: Any],
        fetchCompletionHandler completion: @escaping (UIBackgroundFetchResult) -> Void
    ) {
        log("Silent push received. payload=\(userInfo)", level: .debug)
        if IamRuntime.shared.handlePreviewPush(userInfo) {
            completion(.newData)
            return
        }
        enqueueSilentPushDelivered(userInfo)
        if let handler = onSilentPushReceived {
            handler(userInfo, completion)
        } else {
            completion(.noData)
        }
    }

    /// Reports a silent AppsOnAir push as delivered — mirrors Android, where silent pushes
    /// count toward delivery analytics. A silent push never reaches `handleWillPresent` or
    /// the Notification Service Extension, the only other places delivery is recorded.
    /// Recorded before the host's handler runs, so a handler that never returns can't lose it.
    private static func enqueueSilentPushDelivered(_ userInfo: [AnyHashable: Any]) {
        guard let notificationId = userInfo["notification_id"] as? String, !notificationId.isEmpty else {
            return  // not an AppsOnAir push
        }
        // A push that also shows an alert is counted by handleWillPresent (foreground) or the
        // NSE (background) — skip it here so it isn't counted twice.
        if let aps = userInfo["aps"] as? [String: Any], aps["alert"] != nil {
            return
        }
        AppsOnAirEventQueue.shared.enqueue(PushEvent(
            type: .delivered,
            notificationId: notificationId,
            subscriptionId: subscriptionId,
            sendId: (userInfo["send_id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        ))
        AppsOnAirEventQueue.shared.flush()
    }

    // MARK: - Permission change detection

    /// Re-read the OS notification settings into `cachedAuthorizationStatus`,
    /// firing permission observers when the granted state changes.
    /// - Parameter completion: run on the main actor once the cache is updated.
    internal static func refreshPermissionCache(completion: (@MainActor @Sendable () -> Void)? = nil) {
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            // Pull the Sendable enum out here — UNNotificationSettings is not Sendable
            // and must not cross the actor hop.
            let status = settings.authorizationStatus
            Task { @MainActor in
                shared.cachedAuthorizationStatus = status
                let granted = NotificationPermission(status).isGranted
                if let previous = shared.previousPermission, previous != granted {
                    shared.permissionObservers.forEach { $0.onNotificationPermissionDidChange(granted) }
                    // Notify local push-subscription observers of the new `enabled`
                    // state, then push that state to the backend with
                    // PATCH /v1/subscriptions/<id> — same connectivity-gated flow
                    // as registerSubscriptionIfReady().
                    firePushSubscriptionChange()
                    updateSubscriptionEnabledIfReady(reason: .permissionChanged(granted: granted))
                }
                shared.previousPermission = granted
                completion?()
            }
        }
    }

    /// Legacy internal entry point kept for the swizzler / AppDelegate handlers.
    internal static func checkPermissionChange() {
        refreshPermissionCache()
    }

    // MARK: - Internal helpers

    /// Resolve the App Group ID from the project, in priority order:
    ///   1. `AppsOnAirAppGroup` String in the app's Info.plist.
    ///   2. Convention: `group.<main-app-bundle-id>.appsonair`.
    ///
    /// Both steps mirror `AppsOnAirNotificationServiceExtension.resolveAppGroupId()`
    /// (which derives the same host bundle id by dropping the NSE's last path segment),
    /// so the app and the extension land on the same suite name with zero extra config.
    /// Returns `nil` only when there is no bundle identifier to build a convention from.
    internal static func resolveAppGroupId() -> String? {
        if let plist = Bundle.main.object(forInfoDictionaryKey: "AppsOnAirAppGroup") as? String,
           !plist.isEmpty {
            return plist
        }
        if let bundleId = Bundle.main.bundleIdentifier, !bundleId.isEmpty {
            return "group.\(bundleId).appsonair"
        }
        return nil
    }

    /// Called by `AppsOnAirNetworkMonitor` on every reconnect.
    /// If `registerForRemoteNotifications()` was called at launch but the device had no
    /// network at the time, iOS silently drops the request and does not reliably retry.
    /// Re-asserting it here ensures the APNs token arrives as soon as connectivity is
    /// restored — which in turn unblocks subscription registration.
    internal static func retryAPNsRegistrationIfNeeded() {
        #if !targetEnvironment(simulator)
        guard shared.isConfigured,
              shared.storage.getApnsToken() == nil else { return }
        log("NetworkMonitor: no APNs token yet — re-asserting registerForRemoteNotifications()", level: .debug)
        registerForRemoteNotificationsWithWatchdog()
        #endif
    }

    // MARK: - APNs callback watchdog

    /// How long to wait for either APNs callback before reporting that none arrived.
    private static let apnsCallbackTimeout: TimeInterval = 15

    /// Registers with APNs and starts (or restarts) a watchdog. iOS normally answers within
    /// a second or two. When neither callback reaches the SDK, nothing else would ever
    /// report it: no token, no error, and the device silently never registers.
    private static func registerForRemoteNotificationsWithWatchdog() {
        UIApplication.shared.registerForRemoteNotifications()

        shared.apnsWatchdog?.cancel()
        let watchdog = DispatchWorkItem {
            MainActor.assumeIsolated {
                shared.apnsWatchdog = nil
                // Once per launch: reconnects re-assert registration and would repeat it.
                guard !shared.didReportMissingAPNsCallback else { return }
                shared.didReportMissingAPNsCallback = true
                emitError(
                    code: .apnsCallbackNotReceived,
                    message: "No APNs callback received \(Int(apnsCallbackTimeout)) s after registerForRemoteNotifications(). " +
                        "Another library may be proxying the AppDelegate (e.g. Firebase), or the device has no network. " +
                        "If it persists, forward application(_:didRegisterForRemoteNotificationsWithDeviceToken:) " +
                        "to AppPushService.handleAPNsToken(_:)."
                )
            }
        }
        shared.apnsWatchdog = watchdog
        DispatchQueue.main.asyncAfter(deadline: .now() + apnsCallbackTimeout, execute: watchdog)
    }

    /// Either APNs callback arrived, so the watchdog has nothing to report.
    private static func cancelAPNsWatchdog() {
        shared.apnsWatchdog?.cancel()
        shared.apnsWatchdog = nil
    }

    // Internal so PushAppDelegateSwizzler can log through the same channel
    internal nonisolated static func log(_ message: String, level: LogLevel = .debug) {
        guard level <= AppPushService.Debug.logLevel else { return }
        print("[AppPushService] [\(level)] \(message)")
    }

    private static func emitError(code: PushError.Code, message: String) {
        emitError(PushError(code: code, message: message))
    }

    /// Reports an error to the app's `PushListener.onError` (IAM errors included).
    internal static func emitError(_ error: PushError) {
        log("Error — \(error.message)", level: .error)
        shared.listener?.onError(error)
    }

    /// The IAM config and the tags in a subscription or session-start response (items 11–13).
    /// Tags: numbers and booleans become strings; the local cache is replaced unless the app
    /// edited tags while the request was in flight.
    internal static func applyIamResponse(_ json: [String: Any], source: String, tagEditsAtStart: Int, externalIdAtStart: String?) {
        if var body = IamJSON.from(json)?.object {
            // Asked for a user who has left since: the messages picked for them are not for this one.
            if externalIdAtStart != shared.externalId { body[IamSubscriptionConfig.keySpecificPeople] = nil }
            IamRuntime.shared.applyConfig(body, source: source)
        }
        guard let raw = json["tags"] else { return }
        guard let remote = responseTags(raw) else {
            log("\(source): tags not an object — local tags kept.", level: .debug)
            return
        }
        guard shared.tagEdits == tagEditsAtStart, shared.pendingTagRequests == 0, shared.unsentTags.isEmpty else {
            log("\(source): tags changed locally and not in this response — local tags kept.", level: .debug)
            return
        }
        shared.tags = remote
        if let encoded = try? JSONEncoder().encode(remote) {
            UserDefaults.standard.set(encoded, forKey: "com.appsonair.push.tags")
        }
    }

    /// `{ key: value }` with string, number or boolean values; others are skipped.
    internal static func responseTags(_ raw: Any) -> [String: String]? {
        let parsed = IamJSON.from(raw)
        var object: [String: IamJSON] = parsed?.object ?? [:]
        if let list = parsed?.array {
            // [{ "key": …, "value": … }]
            for item in list { if let k = item["key"]?.string, let v = item["value"] { object[k] = v } }
        } else if parsed?.object == nil {
            return nil
        }
        var out: [String: String] = [:]
        for (key, value) in object {
            switch value {
            case .string(let v): out[key] = v
            case .bool(let v): out[key] = v ? "true" : "false"
            case .int(let v): out[key] = String(v)
            case .double(let v): out[key] = v.rounded() == v && abs(v) < 1e15 ? String(Int(v)) : String(v)
            default: continue
            }
        }
        return out
    }
}

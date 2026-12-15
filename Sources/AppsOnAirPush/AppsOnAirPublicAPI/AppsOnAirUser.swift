import Foundation

// MARK: - AppPushService.User namespace

extension AppPushService {

    /// User identity, tags, language, aliases, email, and SMS management.
    @MainActor
    public enum User {

        // MARK: - Identity

        /// The AppsOnAir-assigned device ID (same as deviceId for now).
        public static var appsOnAirId: String { AppPushService.deviceId }

        /// The external user ID linked via login().
        public static var externalId: String? { AppPushService.shared.externalId }

        // MARK: - Push Subscription

        /// This device's push subscription — id, token, opt-in state, and observers.
        public static var pushSubscription: PushSubscription { PushSubscription() }

        @MainActor
        public struct PushSubscription {

            internal init() {}

            /// The AppsOnAir subscription ID for this device.
            /// nil until the backend registers the device via POST /subscriptions.
            public var id: String? { AppPushService.subscriptionId }

            /// The current APNs device token (hex string). nil until APNs registers.
            public var token: String? { AppPushService.shared.storage.getApnsToken() }

            /// true unless the user has called optOut().
            public var optedIn: Bool { !AppPushService.shared.isOptedOut }

            /// Opt in to push notifications. Reverses a previous optOut() call.
            /// Does not re-request OS permission — call Notifications.requestPermission() for that.
            public func optIn() {
                let previous = PushSubscriptionState(token: token, optedIn: !AppPushService.shared.isOptedOut)
                AppPushService.shared.isOptedOut = false
                UserDefaults.standard.set(false, forKey: "com.appsonair.push.isOptedOut")
                AppPushService.log("Push subscription opted in.", level: .info)
                notifyObservers(previous: previous)
                // Match the backend subscription — POST /v1/subscriptions/<id>/opt-in, gated on connectivity.
                AppPushService.syncOptInStateIfReady(reason: .optIn)
            }

            /// Opt out of push notifications without revoking OS permission.
            /// Token is preserved on backend — user won't receive pushes until optIn() is called.
            public func optOut() {
                let previous = PushSubscriptionState(token: token, optedIn: !AppPushService.shared.isOptedOut)
                AppPushService.shared.isOptedOut = true
                UserDefaults.standard.set(true, forKey: "com.appsonair.push.isOptedOut")
                AppPushService.log("Push subscription opted out.", level: .info)
                notifyObservers(previous: previous)
                // Match the backend subscription — POST /v1/subscriptions/<id>/opt-out, gated on connectivity.
                AppPushService.syncOptInStateIfReady(reason: .optOut)
            }

            public func addObserver(_ observer: PushSubscriptionObserver) {
                AppPushService.shared.pushSubscriptionObservers.append(observer)
            }

            public func removeObserver(_ observer: PushSubscriptionObserver) {
                AppPushService.shared.pushSubscriptionObservers.removeAll { $0 === observer }
            }

            private func notifyObservers(previous: PushSubscriptionState) {
                let current = PushSubscriptionState(token: token, optedIn: optedIn)
                let state = PushSubscriptionChangedState(previous: previous, current: current)
                AppPushService.shared.pushSubscriptionObservers.forEach { $0.onPushSubscriptionDidChange(state: state) }
            }
        }

        // MARK: - Tags

        /// Set a single tag for this user. Used for audience segmentation on the backend.
        public static func addTag(key: String, value: String) {
            AppPushService.shared.tags[key] = value
            persistTags()
            AppPushService.log("Tag added: \(key)=\(value)", level: .debug)
            // Sync the local tag set to the backend subscription —
            // POST /v1/subscriptions/<id>/tags, gated on connectivity.
            AppPushService.syncTagsIfReady(reason: .tagsAdded)
        }

        /// Set multiple tags at once.
        public static func addTags(_ tags: [String: String]) {
            tags.forEach { AppPushService.shared.tags[$0.key] = $0.value }
            persistTags()
            AppPushService.log("Tags added: \(tags.keys.joined(separator: ", "))", level: .debug)
            // Sync the local tag set to the backend subscription —
            // POST /v1/subscriptions/<id>/tags, gated on connectivity.
            AppPushService.syncTagsIfReady(reason: .tagsAdded)
        }

        /// Remove a tag by key.
        public static func removeTag(_ key: String) {
            AppPushService.shared.tags.removeValue(forKey: key)
            persistTags()
            AppPushService.log("Tag removed: \(key)", level: .debug)
            // Drop the key from the backend subscription's tag set —
            // POST /v1/subscriptions/<id>/tags/remove, gated on connectivity.
            AppPushService.syncTagRemovalIfReady(keys: [key], reason: .tagsRemoved)
        }

        /// Remove multiple tags by key.
        public static func removeTags(_ keys: [String]) {
            keys.forEach { AppPushService.shared.tags.removeValue(forKey: $0) }
            persistTags()
            AppPushService.log("Tags removed: \(keys.joined(separator: ", "))", level: .debug)
            // Drop the keys from the backend subscription's tag set —
            // POST /v1/subscriptions/<id>/tags/remove, gated on connectivity.
            AppPushService.syncTagRemovalIfReady(keys: keys, reason: .tagsRemoved)
        }

        /// The tags currently known for this user, as a `[key: value]` map.
        ///
        /// Synchronous — it reads the local cache.
        /// The SDK keeps that cache in step with the backend on its own:
        /// `GET /v1/subscriptions/<id>/tags` runs after `initialize()`, right
        /// after the device first registers, and on `login()`, and every
        /// `addTag` / `removeTag` writes through to the backend. Use `getTags(_:)`
        /// when you need to force a fetch and read the result.
        public static func getTags() -> [String: String] {
            AppPushService.shared.tags
        }

        /// Force a backend fetch of this user's tags and hand back the parsed
        /// `[key: value]` map on the main actor.
        ///
        /// Calls `GET /v1/subscriptions/<id>/tags` (gated on connectivity) and
        /// refreshes the local cache from the response. `completion` receives the
        /// backend tags on success, or the local cache when the request could not
        /// be sent, errored, or returned an unusable body.
        public static func getTags(_ completion: @escaping @MainActor ([String: String]) -> Void) {
            AppPushService.refreshTagsIfReady(reason: .tagsFetched, completion: completion)
        }

        // MARK: - Language

        /// Override the detected device language. Use ISO 639-1 codes (e.g. "en", "fr", "hi").
        /// The backend uses this to select the correct push translation.
        public static func setLanguage(_ code: String) {
            AppPushService.shared.language = code
            UserDefaults.standard.set(code, forKey: "com.appsonair.push.language")
            AppPushService.log("Language set to: \(code)", level: .debug)
            // Match the backend subscription — PATCH /v1/subscriptions/<id>/language,
            // gated on connectivity.
            AppPushService.syncLanguageIfReady(reason: .languageSet)
            // In-app messages follow the override (M36).
            IamRuntime.shared.onLanguageChanged(code)
        }

        /// The current language code sent to the backend.
        public static var language: String { AppPushService.shared.language }

        // MARK: - Aliases

        /// Add a single alias. Aliases let the backend find this user by alternative IDs
        /// (e.g. your CRM ID, phone hash, etc.)
        public static func addAlias(label: String, id: String) {
            AppPushService.shared.aliases[label] = id
            persistAliases()
            AppPushService.log("Alias added: \(label)=\(id)", level: .debug)
            // Sync the local alias map to the backend subscription —
            // POST /v1/subscriptions/<id>/alias, gated on connectivity.
            AppPushService.syncAliasesIfReady(reason: .aliasAdded)
        }

        /// Add multiple aliases at once.
        public static func addAliases(_ aliases: [String: String]) {
            aliases.forEach { AppPushService.shared.aliases[$0.key] = $0.value }
            persistAliases()
            // Sync the local alias map to the backend subscription —
            // POST /v1/subscriptions/<id>/alias, gated on connectivity.
            AppPushService.syncAliasesIfReady(reason: .aliasAdded)
        }

        /// Remove an alias by label.
        public static func removeAlias(_ label: String) {
            AppPushService.shared.aliases.removeValue(forKey: label)
            persistAliases()
            AppPushService.log("Alias removed: \(label)", level: .debug)
            // Drop the label from the backend subscription's alias map —
            // POST /v1/subscriptions/<id>/alias/remove, gated on connectivity.
            AppPushService.syncAliasRemovalIfReady(labels: [label], reason: .aliasRemoved)
        }

        /// Remove multiple aliases by label.
        public static func removeAliases(_ labels: [String]) {
            labels.forEach { AppPushService.shared.aliases.removeValue(forKey: $0) }
            persistAliases()
            // Drop the labels from the backend subscription's alias map —
            // POST /v1/subscriptions/<id>/alias/remove, gated on connectivity.
            AppPushService.syncAliasRemovalIfReady(labels: labels, reason: .aliasRemoved)
        }

        /// The aliases currently known for this user, as a `[label: id]` map.
        ///
        /// Synchronous — reads the local cache. The SDK keeps the cache in step
        /// with the backend: `GET /v1/subscriptions/<id>/alias` runs after
        /// `initialize()`, right after the device first registers, and on `login()`.
        /// Use `getAliases(_:)` when you need to force a fetch and read the result.
        public static func getAliases() -> [String: String] {
            AppPushService.shared.aliases
        }

        /// Force a backend fetch of this user's aliases and hand back the parsed
        /// `[label: id]` map on the main actor.
        ///
        /// Calls `GET /v1/subscriptions/<id>/alias` (gated on connectivity) and
        /// refreshes the local cache from the response. `completion` receives the
        /// backend aliases on success, or the local cache when the request could not
        /// be sent, errored, or returned an unusable body.
        public static func getAliases(_ completion: @escaping @MainActor ([String: String]) -> Void) {
            AppPushService.refreshAliasesIfReady(reason: .aliasesFetched, completion: completion)
        }

        // MARK: - Email

        /// Associate an email address with this user for multi-channel messaging.
        /// The backend keeps one email per subscription — calling this again replaces the previous address.
        public static func addEmail(_ address: String) {
            guard !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            AppPushService.shared.emails = [address]
            persistEmails()
            AppPushService.log("Email set: \(address)", level: .debug)
            // PATCH /v1/subscriptions/<id> { "email": <address> }, gated on connectivity.
            AppPushService.syncEmailIfReady(email: address, reason: .emailUpdated)
        }

        /// The email address currently associated with this user, or nil if none.
        /// Synchronous — reads the local cache.
        public static func getEmails() -> [String] {
            AppPushService.shared.emails
        }

        /// Remove an email address association.
        /// Always syncs { "email": null } to the backend so the email is cleared
        /// even if the local cache doesn't have it (e.g. added in a previous session).
        /// Mirrors Android: PushSubscriptionService.updateEmail(null) → patchField("email", null).
        public static func removeEmail(_ address: String) {
            AppPushService.shared.emails.removeAll { $0 == address }
            persistEmails()
            AppPushService.log("Email removed: \(address)", level: .debug)
            // PATCH /v1/subscriptions/<id> { "email": null }, gated on connectivity.
            // Matches Android's JSONObject.NULL — backend clears the email on null.
            AppPushService.syncEmailIfReady(email: nil, reason: .emailUpdated)
        }

        // MARK: - SMS (AOA:Future — not covered in push SDK scope, will be added in a future release)

        // public static func addSms(_ number: String) {
        //     guard !number.isEmpty, !AppPushService.shared.smsNumbers.contains(number) else { return }
        //     AppPushService.shared.smsNumbers.append(number)
        //     persistSmsNumbers()
        //     AppPushService.log("SMS number added: \(number)", level: .debug)
        // }

        // public static func removeSms(_ number: String) {
        //     AppPushService.shared.smsNumbers.removeAll { $0 == number }
        //     persistSmsNumbers()
        //     AppPushService.log("SMS number removed: \(number)", level: .debug)
        // }

        // MARK: - User State Observer

        public static func addObserver(_ observer: UserStateObserver) {
            AppPushService.shared.userStateObservers.append(observer)
        }

        public static func removeObserver(_ observer: UserStateObserver) {
            AppPushService.shared.userStateObservers.removeAll { $0 === observer }
        }

        // MARK: - Private persistence helpers

        private static func persistTags() {
            // A response that was in flight during this edit must not overwrite it (item 13).
            AppPushService.shared.tagEdits += 1
            if let data = try? JSONEncoder().encode(AppPushService.shared.tags) {
                UserDefaults.standard.set(data, forKey: "com.appsonair.push.tags")
            }
        }

        private static func persistAliases() {
            if let data = try? JSONEncoder().encode(AppPushService.shared.aliases) {
                UserDefaults.standard.set(data, forKey: "com.appsonair.push.aliases")
            }
        }

        private static func persistEmails() {
            if let data = try? JSONEncoder().encode(AppPushService.shared.emails) {
                UserDefaults.standard.set(data, forKey: "com.appsonair.push.emails")
            }
        }

        // private static func persistSmsNumbers() {
        //     if let data = try? JSONEncoder().encode(AppPushService.shared.smsNumbers) {
        //         UserDefaults.standard.set(data, forKey: "com.appsonair.push.smsNumbers")
        //     }
        // }
    }
}

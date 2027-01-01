import SwiftUI
import AppsOnAir_AppPush

/// Every SDK entry point this example demonstrates is wired here. The on-screen log shows what
/// the SDK reports back, so a push sent from the console can be followed end to end.
struct ContentView: View {

    @ObservedObject private var log = EventLog.main

    @State private var stateLogged = false

    // Pre-filled with what the SDK already holds, so the fields show the current state.
    @State private var externalId = AppPushService.User.externalId ?? ""
    @State private var language = AppPushService.User.language
    @State private var tagKey = ""
    @State private var tagValue = ""
    @State private var email = ""
    @State private var aliasLabel = ""
    @State private var aliasId = ""
    @State private var aliases = ""

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Form {
                    inAppSection
                    permissionSection
                    identitySection
                    languageSection
                    tagsSection
                    emailSection
                    aliasesSection
                    subscriptionSection
                    notificationsSection
                }
                LogPanel(log: log, height: 260)
            }
            .navigationTitle("AppsOnAir Push Example")
            .navigationBarTitleDisplayMode(.inline)
        }
        .onAppear(perform: logState)
    }

    private func logState() {
        guard !stateLogged else { return }
        stateLogged = true
        log.log("device id: \(AppPushService.deviceId)")
        log.log("subscription: \(AppPushService.User.pushSubscription.id ?? "(not registered yet)")")
    }

    // MARK: - Sections

    private var inAppSection: some View {
        Section("In-app messages") {
            NavigationLink("Open in-app messages demo") { InAppMessagesView() }
        }
    }

    private var permissionSection: some View {
        Section("Permission") {
            Button("requestPermission()") {
                // Shows the system dialog once; no-op when already decided.
                AppPushService.Notifications.requestPermission()
            }
            Button("Notifications.permission") {
                let granted = AppPushService.Notifications.permission
                let canAsk = AppPushService.Notifications.canRequestPermission
                log.log("permission=\(granted) canRequest=\(canAsk)")
            }
        }
    }

    private var identitySection: some View {
        Section("Identity") {
            DemoField("External ID, e.g. user_12345", text: $externalId)
            Button("login(externalId)") {
                guard let id = externalId.input else { return log.log("login: enter an external ID") }
                AppPushService.login(id)
                log.log("login -> externalId=\(AppPushService.User.externalId ?? "nil")")
            }
            Button("logout()") {
                AppPushService.logout()
                externalId = ""
                log.log("logout -> externalId=\(AppPushService.User.externalId ?? "nil")")
            }
        }
    }

    private var languageSection: some View {
        Section("Language") {
            DemoField("Language code, e.g. en, fr, hi", text: $language)
            Button("User.setLanguage(code)") {
                guard let code = language.input else { return log.log("setLanguage: enter a language code") }
                AppPushService.User.setLanguage(code)
                log.log("setLanguage(\(code)) -> language=\(AppPushService.User.language)")
            }
        }
    }

    private var tagsSection: some View {
        Section("Tags") {
            HStack {
                DemoField("Tag key, e.g. plan", text: $tagKey)
                DemoField("Tag value, e.g. premium", text: $tagValue)
            }
            Button("User.addTag(key, value)") {
                guard let key = tagKey.input else { return log.log("addTag: enter a tag key") }
                guard let value = tagValue.input else { return log.log("addTag: enter a tag value") }
                AppPushService.User.addTag(key: key, value: value)
                log.log("addTag(\(key), \(value)) — cached locally, synced in the background")
            }
            Button("User.removeTag(key)") {
                guard let key = tagKey.input else { return log.log("removeTag: enter a tag key") }
                AppPushService.User.removeTag(key)
                log.log("removeTag(\(key))")
            }
            Button("User.getTags()") {
                // Reads the backend's copy, not just what this device queued. Main thread.
                AppPushService.User.getTags { tags in log.log("getTags -> \(tags)") }
            }
        }
    }

    private var emailSection: some View {
        Section("Email") {
            DemoField("Email, e.g. user@example.com", text: $email, keyboard: .emailAddress)
            Button("User.addEmail(address)") {
                guard let address = email.input else { return log.log("addEmail: enter an email") }
                AppPushService.User.addEmail(address)
                log.log("addEmail(\(address))")
            }
            Button("User.removeEmail(address)") {
                guard let address = email.input else { return log.log("removeEmail: enter an email") }
                AppPushService.User.removeEmail(address)
                log.log("removeEmail(\(address))")
            }
        }
    }

    private var aliasesSection: some View {
        Section("Aliases") {
            HStack {
                DemoField("Alias label, e.g. crm_id", text: $aliasLabel)
                DemoField("Alias id, e.g. 98765", text: $aliasId)
            }
            Button("User.addAlias(label, id)") {
                guard let label = aliasLabel.input else { return log.log("addAlias: enter an alias label") }
                guard let id = aliasId.input else { return log.log("addAlias: enter an alias id") }
                AppPushService.User.addAlias(label: label, id: id)
                log.log("addAlias(\(label), \(id))")
            }
            Button("User.removeAlias(label)") {
                guard let label = aliasLabel.input else { return log.log("removeAlias: enter an alias label") }
                AppPushService.User.removeAlias(label)
                log.log("removeAlias(\(label))")
            }

            DemoField("Several: label=id, label=id (e.g. crm_id=98765, zendesk_id=abc)", text: $aliases)
            Button("User.addAliases(map)") {
                let entries = aliasEntries()
                var map: [String: String] = [:]
                for entry in entries {
                    let parts = entry.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                    if parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty { map[parts[0]] = parts[1] }
                }
                guard !map.isEmpty, map.count == entries.count else {
                    return log.log("addAliases: enter label=id pairs, comma-separated")
                }
                // One request for all of them.
                AppPushService.User.addAliases(map)
                log.log("addAliases(\(map))")
            }
            Button("User.removeAliases(labels)") {
                // Accepts "label" or "label=id" — only the labels are sent.
                let labels = aliasEntries()
                    .map { $0.split(separator: "=", maxSplits: 1).first.map(String.init) ?? "" }
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
                guard !labels.isEmpty else { return log.log("removeAliases: enter labels, comma-separated") }
                AppPushService.User.removeAliases(labels)
                log.log("removeAliases(\(labels))")
            }
        }
    }

    private var subscriptionSection: some View {
        Section("Subscription") {
            Button("pushSubscription.optIn()") {
                AppPushService.User.pushSubscription.optIn()
                log.log("optIn -> optedIn=\(AppPushService.User.pushSubscription.optedIn)")
            }
            Button("pushSubscription.optOut()") {
                AppPushService.User.pushSubscription.optOut()
                log.log("optOut -> optedIn=\(AppPushService.User.pushSubscription.optedIn)")
            }
        }
    }

    private var notificationsSection: some View {
        Section("Notifications") {
            Button("setBadgeCount(5)") {
                AppPushService.setBadgeCount(5)
                log.log("setBadgeCount(5)")
            }
            Button("clearBadgeCount()") {
                AppPushService.clearBadgeCount()
                log.log("clearBadgeCount()")
            }
            Button("clearAllNotifications()") {
                AppPushService.Notifications.clearAllNotifications()
                log.log("clearAllNotifications()")
            }
        }
    }

    /// Comma-separated, non-blank entries of the aliases field.
    private func aliasEntries() -> [String] {
        aliases.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
}

import SwiftUI
import Combine
import AppsOnAir_AppPush

/// In-app messages demo. Messages come from the AppsOnAir console: create one, then come back
/// here and set its trigger, or use Send test to push a preview to this device.
///
/// "Open another screen" pushes a second copy of this screen, to check that a message on screen
/// stays put while the app navigates underneath it.
struct InAppMessagesView: View {

    @StateObject private var model = InAppMessagesModel()

    @State private var triggerKey = ""
    @State private var triggerValue = ""
    @State private var paused = AppPushService.InAppMessages.paused
    @State private var urlHandlerOn = false

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    Text("Messages come from the AppsOnAir console. Messages with no trigger show when the app opens (once per session). For a triggered message, set its key and value here. Send test in the console shows a message on this device right away.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                samplesSection
                triggersSection
                displaySection
            }
            LogPanel(log: model.log, height: 220)
        }
        .navigationTitle("In-app messages")
        .navigationBarTitleDisplayMode(.inline)
    }

    // MARK: - Sections

    private var samplesSection: some View {
        Section {
            ForEach(DummyInAppMessages.all) { sample in
                Button(sample.label) {
                    let shown = AppPushService.Debug.showInAppMessage(sample.json)
                    model.log.log(shown ? "sample: \(sample.label)" : "sample \(sample.label) rejected (see Xcode console)")
                }
            }
        } header: {
            Text("Sample messages")
        } footer: {
            Text("Shown locally as test previews: no console needed, no triggers, nothing sent or counted. Listeners below still log every event.")
        }
    }

    private var triggersSection: some View {
        Section("Triggers") {
            HStack {
                DemoField("Trigger key, e.g. screen", text: $triggerKey)
                DemoField("Value, e.g. checkout, 3, true", text: $triggerValue)
            }
            Button("addTrigger(key, value)") {
                guard let key = triggerKey.input else { return model.log.log("addTrigger: enter a key") }
                guard let raw = triggerValue.input else { return model.log.log("addTrigger: enter a value") }
                let value = parseValue(raw)
                AppPushService.InAppMessages.addTrigger(key, value: value)
                model.log.log("addTrigger(\(key), \(value)) [\(type(of: value))]")
            }
            Button("removeTrigger(key)") {
                guard let key = triggerKey.input else { return model.log.log("removeTrigger: enter a key") }
                AppPushService.InAppMessages.removeTrigger(key)
                model.log.log("removeTrigger(\(key))")
            }
            Button("clearTriggers()") {
                AppPushService.InAppMessages.clearTriggers()
                model.log.log("clearTriggers()")
            }
        }
    }

    private var displaySection: some View {
        Section("Display") {
            Toggle("paused", isOn: $paused)
                .onChange(of: paused) { checked in
                    AppPushService.InAppMessages.paused = checked
                    model.log.log("paused=\(checked)")
                }
            Toggle("setUrlHandler (app takes every URL)", isOn: $urlHandlerOn)
                .onChange(of: urlHandlerOn) { checked in
                    let log = model.log
                    AppPushService.InAppMessages.setUrlHandler(
                        checked ? { result in
                            log.log("urlHandler took \(result.url ?? "-") — the SDK opens nothing")
                            return true
                        } : nil
                    )
                    log.log(checked ? "URL handler on: the app takes every URL" : "URL handler off: the SDK opens URLs")
                }
            NavigationLink("Open another screen") { InAppMessagesView() }
        }
    }

    /// "true"/"false" → Bool, a number → Double, anything else → text.
    private func parseValue(_ raw: String) -> Any {
        if raw.caseInsensitiveCompare("true") == .orderedSame { return true }
        if raw.caseInsensitiveCompare("false") == .orderedSame { return false }
        return Double(raw) ?? raw
    }
}

// MARK: - Model

/// Owns this screen's log and its listeners. The SDK holds listeners strongly, so they are a
/// separate object, removed when the screen goes away.
@MainActor
private final class InAppMessagesModel: ObservableObject {

    let log = EventLog()
    private let listener: Listener

    init() {
        listener = Listener(log: log)
        AppPushService.InAppMessages.addLifecycleListener(listener)
        AppPushService.InAppMessages.addClickListener(listener)
        AppPushService.InAppMessages.setLocationPermissionHandler { [log] granted in
            log.log("location permission granted=\(granted)")
        }
        log.log("paused=\(AppPushService.InAppMessages.paused)")
    }

    deinit {
        // Leave the URL handler and location handler as the last screen set them: they are
        // process-wide, like the SDK's other settings.
        let listener = listener
        Task { @MainActor in
            AppPushService.InAppMessages.removeLifecycleListener(listener)
            AppPushService.InAppMessages.removeClickListener(listener)
        }
    }

    private final class Listener: InAppLifecycleListener, InAppClickListener {
        let log: EventLog
        init(log: EventLog) { self.log = log }

        func iamWillDisplay(event: InAppWillDisplayEvent) { log.log("willDisplay \(event.messageId)") }
        func iamDidDisplay(event: InAppDisplayEvent) { log.log("didDisplay \(event.messageId)") }
        func iamWillDismiss(event: InAppWillDismissEvent) { log.log("willDismiss \(event.messageId) reason=\(event.reason.rawValue)") }
        func iamDidDismiss(event: InAppDidDismissEvent) { log.log("didDismiss \(event.messageId) reason=\(event.reason.rawValue)") }

        func iamDidClick(event: InAppClickEvent) {
            let r = event.result
            let data = r.customData.mapValues { v -> String in
                v.stringValue ?? v.intValue.map(String.init) ?? v.doubleValue.map { "\($0)" } ?? v.boolValue.map { "\($0)" } ?? "?"
            }
            log.log("click \(event.messageId) action=\(r.actionId) type=\(r.actionType.rawValue) url=\(r.url ?? "nil") "
                + "target=\(r.urlTarget?.rawValue ?? "nil") page=\(r.pageId ?? "nil") custom=\(r.customName ?? "nil") "
                + "data=\(data) closes=\(r.closingMessage)")
        }
    }
}

import SwiftUI
import Combine
import AppsOnAir_AppPush

/// The on-screen log each demo screen keeps, so SDK callbacks can be followed end to end.
@MainActor
final class EventLog: ObservableObject {

    /// The main screen's log. AppDelegate writes to it: SDK callbacks can arrive before any view.
    static let main = EventLog()

    @Published private(set) var lines: [Line] = []

    struct Line: Identifiable {
        let id = UUID()
        let text: String
    }

    private static let timeFormat: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    /// Most SDK callbacks arrive on the main thread; silent pushes don't, hence the hop.
    nonisolated func log(_ line: String) {
        Task { @MainActor in
            self.lines.append(Line(text: "\(Self.timeFormat.string(from: Date()))  \(line)"))
        }
    }
}

// MARK: - Backend calls

/// Copies what the SDK exchanges with the AppsOnAir backend into an on-screen log: each request
/// with its body, each reply with its status and body, and the message file checks on the CDN.
///
/// For this example only. The SDK prints these at the `verbose` log level, so they are read from
/// the app's own console output, which still reaches Xcode.
enum BackendLog {

    private static let pipe = Pipe()
    nonisolated(unsafe) private static var unfinishedLine = Data()

    /// Call once, before `AppPushService.initialize()`.
    static func start(into log: EventLog) {
        let console = dup(STDOUT_FILENO)
        setvbuf(stdout, nil, _IOLBF, 0)
        dup2(pipe.fileHandleForWriting.fileDescriptor, STDOUT_FILENO)
        // One serial queue calls the handler, so `unfinishedLine` needs no lock.
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            data.withUnsafeBytes { _ = write(console, $0.baseAddress, $0.count) }
            unfinishedLine.append(data)
            while let end = unfinishedLine.firstIndex(of: 10) {
                let line = String(decoding: unfinishedLine[unfinishedLine.startIndex..<end], as: UTF8.self)
                unfinishedLine = Data(unfinishedLine[unfinishedLine.index(after: end)...])
                if let text = backendLine(line) { log.log(text) }
            }
        }
    }

    /// The line to show, or nil when it is not about a backend call.
    static func backendLine(_ line: String) -> String? {
        // "[AppPushService] [debug] message"
        let parts = line.components(separatedBy: "] ")
        guard parts.count > 2, parts[0] == "[AppPushService" else { return nil }
        var text = parts.dropFirst(2).joined(separator: "] ")
        if text.hasPrefix("IAM: ") {
            guard text.contains("(HEAD)") || text.contains(" updated from ") else { return nil }
            return "CDN " + text.dropFirst(5)
        }
        guard let api = ["SubscriptionAPI: ", "SessionAPI: ", "EventsAPI: ", "API: "].first(where: text.hasPrefix) else { return nil }
        text = text.dropFirst(api.count).trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("X-App-Id=") { return nil }
        if !["→", "←", "body=", "response="].contains(where: text.hasPrefix) {
            text = (text.contains(" HTTP ") ? "← " : "→ ") + text
        }
        for (pattern, replacement) in [
            (#"https://[^/ ]+/"#, "/"),
            (#" error=nil$"#, ""),
            // The push token is enough to send to this phone.
            (#"("push_token"\s*:\s*"[^"]{12})[^"]+"#, "$1…"),
        ] {
            text = text.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
        }
        return text
    }
}

// MARK: - In-app message events

/// Writes every in-app message event to a log.
final class InAppEventLogger: InAppLifecycleListener, InAppClickListener {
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

// MARK: - Log panel

/// The log panel pinned under each screen, scrolled to the newest line.
struct LogPanel: View {
    @ObservedObject var log: EventLog
    var height: CGFloat = 180

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Log")
                .font(.headline)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(log.lines) { line in
                            Text(line.text)
                                .font(.system(size: 12, design: .monospaced))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .id(line.id)
                        }
                    }
                    .padding(12)
                }
                .onChange(of: log.lines.count) { _ in
                    if let last = log.lines.last { proxy.scrollTo(last.id, anchor: .bottom) }
                }
            }
            .frame(height: height)
            .background(Color(.secondarySystemBackground))
        }
    }
}

// MARK: - Shared form pieces

/// A text field for the demo forms: no autocorrect, no auto-capitalisation.
struct DemoField: View {
    let hint: String
    @Binding var text: String
    var keyboard: UIKeyboardType = .default

    init(_ hint: String, text: Binding<String>, keyboard: UIKeyboardType = .default) {
        self.hint = hint
        self._text = text
        self.keyboard = keyboard
    }

    var body: some View {
        TextField(hint, text: $text)
            .keyboardType(keyboard)
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
    }
}

extension String {
    /// Trimmed text, or nil when blank.
    var input: String? {
        let t = trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }
}

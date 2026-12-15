import SwiftUI
import Combine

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

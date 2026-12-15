import Foundation
@testable import AppsOnAir_AppPush

/// A manual clock and scheduler: tasks run only when `advance` passes their time.
@MainActor
final class FakeScheduler {
    var now = 1_000_000
    private var tasks: [(id: Int, at: Int, task: @MainActor () -> Void)] = []
    private var nextId = 0

    var pending: Int { tasks.count }

    lazy var schedule: IamScheduler = { [unowned self] delay, task in
        self.nextId += 1
        let id = self.nextId
        self.tasks.append((id, self.now + max(0, delay), task))
        return IamCancellable { [weak self] in self?.tasks.removeAll { $0.id == id } }
    }

    func advance(_ ms: Int) {
        let end = now + ms
        while let next = tasks.filter({ $0.at <= end }).min(by: { $0.at == $1.at ? $0.id < $1.id : $0.at < $1.at }) {
            tasks.removeAll { $0.id == next.id }
            now = max(now, next.at)
            next.task()
        }
        now = end
    }
}

enum IamFixtures {

    static func json(_ text: String) -> IamJSON { IamJSON.parse(text)! }

    /// A message item as in `inapp/{lang}.json`; `extra` is merged in (JSON fragment without braces).
    static func messageJSON(id: String = "m1", layout: String = "MODAL", extra: String = "") -> String {
        let html = "<html><body>hi</body></html>"
        var body = #""id":"\#(id)","layout":"\#(layout)","html":"\#(html)""#
        if !extra.isEmpty { body += "," + extra }
        return "{\(body)}"
    }

    static func message(id: String = "m1", layout: String = "MODAL", extra: String = "") -> IamMessage {
        let result = IamMessageParser.parse(json(messageJSON(id: id, layout: layout, extra: extra)))
        precondition(result.message != nil, "fixture did not parse: \(result.problems)")
        return result.message!
    }

    static func file(_ text: String, fetchedAtMs: Int) -> IamCachedCdnFile {
        let data = Data(text.utf8)
        return IamCachedCdnFile(body: data, json: json(text),
                                meta: IamCdnFileMeta(domain: "cdn.test", etag: nil, lastModified: nil,
                                                     sha256: IamFileStore.sha256Hex(data), fetchedAtMs: fetchedAtMs, appId: "app"))
    }

    /// IAM on, both files fresh at `nowMs`.
    static func snapshot(nowMs: Int, segments: String = #"{"v":1,"segments":[]}"#, messages: String = #"{"v":1,"messages":[]}"#,
                         configure: (inout IamSubscriptionConfig) -> Void = { _ in }) -> IamSnapshot {
        var config = IamSubscriptionConfig()
        config.isIAMEnabled = true
        config.cdnDomains = ["cdn.test"]
        config.receivedAtMs = nowMs
        configure(&config)
        return IamSnapshot(config: config, segments: file(segments, fetchedAtMs: nowMs),
                           messages: file(messages, fetchedAtMs: nowMs), messagesLanguage: "en")
    }

    static func tempDir() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("iam-tests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

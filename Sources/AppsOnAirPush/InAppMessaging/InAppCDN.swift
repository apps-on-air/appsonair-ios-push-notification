import CryptoKit
import Foundation

// MARK: - CDN resources

/// One of the two files the backend publishes per app on every CDN (M5):
/// `https://{cdnDomain}/{APP_ID}/{path}`. Each has its own saved copy and validators.
enum IamCdnResource: Sendable, Hashable, CustomStringConvertible {
    case segments
    case messages(language: String)

    static let supportedVersion = 1
    private static let languageRegex = try! NSRegularExpression(pattern: "^[a-z]{2,3}(-[a-z0-9]{2,8})*$")
    private static let lastResortLanguage = "en"

    var path: String {
        switch self {
        case .segments: return "segment/segments.json"
        case .messages(let lang): return "inapp/\(lang).json"
        }
    }

    /// Base name of the saved body and metadata files: one pair per language.
    var fileName: String {
        switch self {
        case .segments: return "segments"
        case .messages(let lang): return "inapp_\(lang)"
        }
    }

    var maxBytes: Int {
        switch self {
        case .segments: return 512 * 1024
        case .messages: return 4 * 1024 * 1024
        }
    }

    private var listKey: String {
        switch self {
        case .segments: return "segments"
        case .messages: return "messages"
        }
    }

    var language: String? { if case .messages(let l) = self { return l }; return nil }

    var description: String { path }

    /// Schema check before a download may replace the saved copy (M27): an object with an
    /// integer `v` the SDK supports and the list as an array. Nil when valid.
    func validate(_ json: IamJSON) -> String? {
        guard let obj = json.object else { return "not a JSON object" }
        guard let v = obj["v"]?.int, v >= 1 else { return "v is not a positive integer (\(obj["v"]?.jsonString ?? "null"))" }
        if v > Self.supportedVersion { return "v \(v) is newer than this SDK supports (\(Self.supportedVersion))" }
        guard obj[listKey]?.array != nil else { return "\(listKey) is not an array" }
        return nil
    }

    /// Messages files to try, in order (M36): the exact tag, its base language, then `en`.
    /// Lower case with `-` separators ("pt_BR" reads as "pt-br").
    static func languageCandidates(_ language: String?) -> [String] {
        var out: [String] = []
        if let tag = language?.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "_", with: "-").lowercased(),
           languageRegex.firstMatch(in: tag, range: NSRange(tag.startIndex..., in: tag)) != nil {
            out.append(tag)
            if let base = tag.split(separator: "-").first.map(String.init), base != tag { out.append(base) }
        }
        if !out.contains(lastResortLanguage) { out.append(lastResortLanguage) }
        return out
    }
}

// MARK: - Saved files

/// What we know about a saved CDN file.
struct IamCdnFileMeta: Sendable, Equatable {
    /// CDN host the body came from. Its validators count only against that same host.
    var domain: String
    /// Validators from the GET that produced the body, never from a HEAD.
    var etag: String?
    var lastModified: String?
    /// Hex sha256 of the body, checked on load.
    var sha256: String
    /// Last successful check (HEAD match or valid GET), epoch ms. Drives the 72 h limit.
    var fetchedAtMs: Int
    var appId: String?

    func toJSON() -> IamJSON {
        var o: [String: IamJSON] = [:]
        o["domain"] = .string(domain)
        o["etag"] = etag.map(IamJSON.string) ?? IamJSON.null
        o["lastModified"] = lastModified.map(IamJSON.string) ?? IamJSON.null
        o["sha256"] = .string(sha256)
        o["fetchedAt"] = .int(fetchedAtMs)
        o["appId"] = appId.map(IamJSON.string) ?? IamJSON.null
        return .object(o)
    }

    static func from(_ json: IamJSON) -> IamCdnFileMeta? {
        guard let domain = json["domain"]?.string, let sha = json["sha256"]?.string,
              let fetched = json["fetchedAt"]?.int else { return nil }
        return IamCdnFileMeta(domain: domain, etag: json["etag"]?.nonBlankString, lastModified: json["lastModified"]?.nonBlankString,
                              sha256: sha, fetchedAtMs: fetched, appId: json["appId"]?.nonBlankString)
    }
}

/// A saved file that passed its checksum and schema check.
struct IamCachedCdnFile: Sendable, Equatable {
    let body: Data
    let json: IamJSON
    let meta: IamCdnFileMeta

    static func == (a: Self, b: Self) -> Bool { a.meta == b.meta && a.body == b.body }
}

/// Saved CDN files under the IAM folder (Application Support, no backup): `{name}.json` (the
/// body exactly as downloaded) and `{name}.meta.json`. The body is written first, so the
/// metadata never points at a body that is not there. A body whose sha256 does not match, or
/// that is missing (the OS never purges this folder, but a restore or a bug might), is treated
/// as no cache: the next HEAD then can't claim "unchanged" (item 16). Files saved for another app
/// id are ignored.
struct IamFileStore: Sendable {
    let dir: URL?
    let appId: String?

    func load(_ resource: IamCdnResource) -> IamCachedCdnFile? {
        guard let meta = readMeta(resource), let url = bodyURL(resource) else { return nil }
        guard let body = try? Data(contentsOf: url) else { return nil }
        guard Self.sha256Hex(body) == meta.sha256 else {
            warn("\(resource) body does not match its checksum — ignored")
            return nil
        }
        guard let json = IamJSON.parse(body) else { warn("\(resource) saved body is not JSON — ignored"); return nil }
        if let problem = resource.validate(json) { warn("\(resource) saved body invalid (\(problem)) — ignored"); return nil }
        return IamCachedCdnFile(body: body, json: json, meta: meta)
    }

    func readMeta(_ resource: IamCdnResource) -> IamCdnFileMeta? {
        guard let url = metaURL(resource), let data = try? Data(contentsOf: url) else { return nil }
        guard let meta = IamJSON.parse(data).flatMap(IamCdnFileMeta.from) else {
            warn("\(resource) metadata damaged — ignored")
            return nil
        }
        if let appId, let owner = meta.appId, owner != appId {
            warn("\(resource) belongs to another app id — ignored")
            return nil
        }
        return meta
    }

    /// Body, then metadata. False if either write failed; a failed body write leaves the old pair.
    @discardableResult
    func save(_ resource: IamCdnResource, body: Data, meta: IamCdnFileMeta) -> Bool {
        guard let url = bodyURL(resource) else { return false }
        return IamStorage.write(body, to: url) && saveMeta(resource, meta)
    }

    @discardableResult
    func saveMeta(_ resource: IamCdnResource, _ meta: IamCdnFileMeta) -> Bool {
        guard let url = metaURL(resource) else { return false }
        var m = meta
        m.appId = appId ?? meta.appId
        return IamStorage.write(m.toJSON().jsonData, to: url)
    }

    /// Removes every saved CDN file (config from another app id, item 14).
    func removeAll() {
        guard let dir, let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return }
        for name in names where name.hasPrefix("segments") || name.hasPrefix("inapp_") {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(name))
        }
    }

    private func bodyURL(_ r: IamCdnResource) -> URL? { dir?.appendingPathComponent("\(r.fileName).json") }
    private func metaURL(_ r: IamCdnResource) -> URL? { dir?.appendingPathComponent("\(r.fileName).meta.json") }

    private func warn(_ text: String) { AppPushService.log("IAM: \(text)", level: .warn) }

    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - Transport

/// One CDN answer. Header names lower-cased. `body` is nil for HEAD and non-200 answers.
struct IamCdnResponse: Sendable {
    let code: Int
    let headers: [String: String]
    let body: Data?
}

struct IamCdnBodyTooLarge: Error {}

/// HEAD and GET against a CDN with headers and the raw body. A fake is the test seam.
protocol IamCdnTransport: Sendable {
    /// Throws for anything short of an HTTP answer (offline, timeout, TLS, body too large).
    func execute(method: String, url: URL, maxBodyBytes: Int, timeout: TimeInterval?) async throws -> IamCdnResponse
}

/// URLSession with the CDN timeouts (§8.4, item 20): 5 s for the response to start (connect),
/// 10 s between bytes, 15 s per request. Redirects are not followed (open decision 13): a
/// redirect is a failure for that host, which keeps the same-host validator rule meaningful.
/// Bodies are counted while they arrive and cut off past the limit (item 80).
final class IamURLSessionTransport: IamCdnTransport {

    static let connectTimeoutMs = 5_000
    private static let chunkBytes = 64 * 1024

    private let session: URLSession

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 15
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.waitsForConnectivity = false
        session = URLSession(configuration: config, delegate: IamNoRedirects(), delegateQueue: nil)
    }

    func execute(method: String, url: URL, maxBodyBytes: Int, timeout: TimeInterval?) async throws -> IamCdnResponse {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout ?? 10)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let session = self.session
        let connectLimit = min(Double(Self.connectTimeoutMs) / 1000, timeout ?? .infinity)

        // Headers within the connect limit, or the request is cancelled.
        let start = Task { try await session.bytes(for: request) }
        let watchdog = Task {
            try await Task.sleep(nanoseconds: UInt64(connectLimit * 1_000_000_000))
            start.cancel()
        }
        let (bytes, response): (URLSession.AsyncBytes, URLResponse)
        do {
            // `start` is unstructured, so it doesn't see our cancellation by itself: pass it on,
            // or a cancelled fetch or start check would keep its request open (item 86).
            (bytes, response) = try await withTaskCancellationHandler {
                try await start.value
            } onCancel: {
                start.cancel()
            }
            watchdog.cancel()
        } catch {
            watchdog.cancel()
            // Our caller gave up: that's a cancellation, not a slow host (item 86).
            if Task.isCancelled { throw CancellationError() }
            if start.isCancelled { throw URLError(.timedOut) }
            throw error
        }
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        var headers: [String: String] = [:]
        for (k, v) in http.allHeaderFields {
            if let k = k as? String { headers[k.lowercased()] = "\(v)" }
        }
        if method == "HEAD" || http.statusCode != 200 {
            bytes.task.cancel()
            return IamCdnResponse(code: http.statusCode, headers: headers, body: nil)
        }
        if http.expectedContentLength > Int64(maxBodyBytes) {
            bytes.task.cancel()
            throw IamCdnBodyTooLarge()
        }
        var data = Data()
        data.reserveCapacity(max(0, min(Int(clamping: http.expectedContentLength), maxBodyBytes)))
        // Gathered into `Data` in 64 KB chunks rather than one append per byte (item 86); the
        // async iteration itself stays per byte, buffered by URLSession. The limit is checked
        // on every chunk, so at most one chunk past it is ever held.
        var chunk = [UInt8]()
        chunk.reserveCapacity(Self.chunkBytes)
        for try await byte in bytes {
            chunk.append(byte)
            guard chunk.count == Self.chunkBytes else { continue }
            data.append(contentsOf: chunk)
            chunk.removeAll(keepingCapacity: true)
            if data.count > maxBodyBytes {
                bytes.task.cancel()
                throw IamCdnBodyTooLarge()
            }
        }
        data.append(contentsOf: chunk)
        if data.count > maxBodyBytes { throw IamCdnBodyTooLarge() }
        return IamCdnResponse(code: http.statusCode, headers: headers, body: data)
    }
}

/// Refuses every redirect.
private final class IamNoRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

// MARK: - Fetcher

/// How one refresh of one file ended.
enum IamFetchOutcome: Sendable {
    /// A new, valid body was downloaded (and saved, unless the write failed).
    case updated(IamCachedCdnFile)
    /// The saved copy is current; `meta` carries the new check time.
    case unchanged(IamCdnFileMeta)
    /// No CDN gave a valid answer; the saved copy is kept. `allNotFound`: every CDN said 404.
    case failed(reason: String, allNotFound: Bool)
}

/// Refreshes one CDN file: HEAD first, GET on the same CDN only when the version changed, CDNs
/// tried strictly in order, stopping at the first valid answer (§8.4). Never lets a bad download
/// replace a good copy (M27). An actor: the no-HEAD host list and the clock offset are shared.
actor IamCdnFetcher {

    /// About 20 s per file across all CDNs (§8.4).
    static let budgetMs = 20_000

    private let transport: IamCdnTransport
    private let store: IamFileStore
    private let appId: String
    private let clock: @Sendable () -> Int

    /// Hosts that answered HEAD with 405: GET only for the rest of the process.
    private var noHeadDomains = Set<String>()
    /// Server time minus device time, from the last CDN `Date` header; nil until one is seen.
    private(set) var clockOffsetMs: Int?

    init(transport: IamCdnTransport, store: IamFileStore, appId: String, clock: @escaping @Sendable () -> Int) {
        self.transport = transport
        self.store = store
        self.appId = appId
        self.clock = clock
    }

    private enum Attempt { case done(IamFetchOutcome), notFound, failed(String) }

    func fetch(_ resource: IamCdnResource, domains: [String]) async -> IamFetchOutcome {
        let cached = store.load(resource)
        let deadline = clock() + Self.budgetMs
        var tried = 0, notFound = 0
        var reasons: [String] = []
        for domain in Self.sanitize(domains) {
            if tried > 0 && clock() >= deadline { reasons.append("time budget used up"); break }
            tried += 1
            switch await tryDomain(resource, domain, cached) {
            case .done(let outcome): return outcome
            case .notFound: notFound += 1; reasons.append("\(domain): 404")
            case .failed(let r): reasons.append("\(domain): \(r)")
            }
        }
        if tried == 0 { reasons.append("no usable CDN domain") }
        let reason = reasons.joined(separator: "; ")
        AppPushService.log("IAM: \(resource) refresh failed on every CDN — \(reason). Saved copy kept.", level: .warn)
        return .failed(reason: reason, allNotFound: tried > 0 && notFound == tried)
    }

    private func tryDomain(_ resource: IamCdnResource, _ domain: String, _ cached: IamCachedCdnFile?) async -> Attempt {
        guard let url = URL(string: "https://\(domain)/\(appId)/\(resource.path)") else { return .failed("bad url") }

        if !noHeadDomains.contains(domain) {
            let head: IamCdnResponse
            do { head = try await transport.execute(method: "HEAD", url: url, maxBodyBytes: 0, timeout: nil) }
            catch { return .failed("HEAD \(error.localizedDescription)") }
            recordDate(head)
            switch head.code {
            case 200:
                if let cached, Self.sameVersion(head, cached.meta, domain: domain) {
                    var meta = cached.meta
                    meta.fetchedAtMs = clock()
                    store.saveMeta(resource, meta)
                    AppPushService.log("IAM: \(resource) unchanged on \(domain) (HEAD).", level: .debug)
                    return .done(.unchanged(meta))
                }
            case 405:
                noHeadDomains.insert(domain)
                AppPushService.log("IAM: \(domain) refuses HEAD — using GET there from now on.", level: .debug)
            case 404:
                return .notFound
            default:
                return .failed("HEAD \(head.code)")
            }
        }

        let get: IamCdnResponse
        do { get = try await transport.execute(method: "GET", url: url, maxBodyBytes: resource.maxBytes, timeout: nil) }
        catch { return .failed("GET \(error is IamCdnBodyTooLarge ? "body larger than \(resource.maxBytes) bytes" : error.localizedDescription)") }
        recordDate(get)
        if get.code == 404 { return .notFound }
        guard get.code == 200 else { return .failed("GET \(get.code)") }
        guard let body = get.body else { return .failed("GET returned no body") }
        guard body.count <= resource.maxBytes else { return .failed("body larger than \(resource.maxBytes) bytes") }
        guard let json = IamJSON.parse(body) else { return .failed("body is not JSON") }
        if let problem = resource.validate(json) { return .failed("invalid body: \(problem)") }

        // The validators saved are always the GET's: an edge can change between HEAD and GET.
        let meta = IamCdnFileMeta(
            domain: domain,
            etag: get.headers["etag"].flatMap { $0.isEmpty ? nil : $0 },
            lastModified: get.headers["last-modified"].flatMap { $0.isEmpty ? nil : $0 },
            sha256: IamFileStore.sha256Hex(body),
            fetchedAtMs: clock(),
            appId: appId
        )
        if let cached, cached.meta.sha256 == meta.sha256 {
            store.saveMeta(resource, meta)
            AppPushService.log("IAM: \(resource) unchanged on \(domain) (same content).", level: .debug)
            return .done(.unchanged(meta))
        }
        if !store.save(resource, body: body, meta: meta) {
            AppPushService.log("IAM: \(resource) downloaded but not saved — used for this run only.", level: .warn)
        }
        AppPushService.log("IAM: \(resource) updated from \(domain) (\(body.count) bytes).", level: .info)
        return .done(.updated(IamCachedCdnFile(body: body, json: json, meta: meta)))
    }

    /// The HEAD's validators match what was saved from this same host (ETags are not portable
    /// between hosts). An ETag on both sides decides; otherwise Last-Modified does. No
    /// validators at all is never a match: the GET then compares sha256.
    static func sameVersion(_ head: IamCdnResponse, _ meta: IamCdnFileMeta, domain: String) -> Bool {
        guard meta.domain == domain else { return false }
        if let etag = head.headers["etag"], !etag.isEmpty, let saved = meta.etag { return etag == saved }
        if let lm = head.headers["last-modified"], !lm.isEmpty, let saved = meta.lastModified { return lm == saved }
        return false
    }

    private func recordDate(_ response: IamCdnResponse) {
        guard let date = response.headers["date"], let serverMs = Self.parseHttpDate(date) else { return }
        clockOffsetMs = serverMs - clock()
    }

    static func parseHttpDate(_ text: String) -> Int? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "GMT")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return f.date(from: text).map { Int($0.timeIntervalSince1970 * 1000) }
    }

    /// Lower case, valid hostnames only, deduped; order kept.
    static func sanitize(_ domains: [String]) -> [String] {
        var out: [String] = []
        for d in domains {
            let h = d.trimmingCharacters(in: .whitespaces).lowercased()
            if SubscriptionConfigParser.isHostname(h) && !out.contains(h) { out.append(h) }
        }
        return out
    }
}

// MARK: - Start-time check (M19, M20)

/// The one HEAD on the messages file when a scheduled message's `start_at` timer fires: a
/// message cancelled after our last download must not show. Same version → show; a newer one →
/// refresh first and decide on that; the check failed → show from the saved copy.
struct IamStartCheck: Sendable {
    enum Decision: Sendable { case show, refresh }

    let transport: IamCdnTransport
    let appId: String

    func run(saved: IamCachedCdnFile?, language: String?) async -> Decision {
        guard let saved, let language,
              let url = URL(string: "https://\(saved.meta.domain)/\(appId)/\(IamCdnResource.messages(language: language).path)") else {
            return .show
        }
        do {
            let r = try await transport.execute(method: "HEAD", url: url, maxBodyBytes: 0, timeout: 2)
            guard r.code == 200 else { return .show }
            let same: Bool
            if let etag = r.headers["etag"], let savedTag = saved.meta.etag { same = etag == savedTag }
            else if let lm = r.headers["last-modified"], let savedLm = saved.meta.lastModified { same = lm == savedLm }
            else { same = true }
            return same ? .show : .refresh
        } catch {
            AppPushService.log("IAM: start-time check failed — showing from the saved file. \(error.localizedDescription)", level: .debug)
            return .show
        }
    }
}

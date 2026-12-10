import Foundation

// MARK: - InAppCDN
//
// Manages CDN file fetching (HEAD + conditional GET) and on-disk caching for
// the two IAM files:
//   • segments.json         — audience segment rules
//   • inapp/{lang}.json     — messages with rendered HTML
//
// Fetch strategy: try CDN domains in priority order; first successful body wins.
// A 404 on one CDN means try the next — never clear an existing good cache.
// Files are valid for 72 hours from fetchedAt; atomic write (body first, then metadata).

final class InAppCDN {

    private let session  = URLSession.shared
    private let defaults = UserDefaults.standard
    private let cacheValidity: TimeInterval = 72 * 3600   // 72 hours

    // MARK: - CDN file kinds

    private enum FileKind {
        case segments
        case messages(lang: String)

        /// Remote path fragment: appended after https://{domain}/
        func remotePath(appId: String) -> String {
            switch self {
            case .segments:           return "\(appId)/segment/segments.json"
            case .messages(let lang): return "\(appId)/inapp/\(lang).json"
            }
        }

        var metaKey: String {
            switch self {
            case .segments: return InAppStorageKeys.segmentsFileMeta
            case .messages: return InAppStorageKeys.messagesFileMeta
            }
        }

        var diskFilename: String {
            switch self {
            case .segments:           return "iam_segments.json"
            case .messages(let lang): return "iam_messages_\(lang).json"
            }
        }
    }

    // MARK: - Fetch

    /// Check CDN files for updates. `completion(true)` if at least one file body changed.
    func refresh(cdnDomains: [String], appId: String, completion: @escaping (Bool) -> Void) {
        let lang  = Locale.current.languageCode ?? "en"
        let kinds: [FileKind] = [.segments, .messages(lang: lang)]

        let group = DispatchGroup()
        var anyChanged = false
        let lock = NSLock()

        for kind in kinds {
            group.enter()
            fetchFile(kind: kind, cdnDomains: cdnDomains, appId: appId) { changed in
                if changed { lock.lock(); anyChanged = true; lock.unlock() }
                group.leave()
            }
        }

        group.notify(queue: .global(qos: .userInitiated)) {
            completion(anyChanged)
        }
    }

    // MARK: - Load cached files

    /// Returns the decoded segments file if a fresh cached copy exists; nil otherwise.
    func loadSegments() -> InAppSegmentsFile? {
        load(InAppSegmentsFile.self, kind: .segments)
    }

    /// Returns the decoded messages file for the current device language if a fresh
    /// cached copy exists; nil otherwise.
    /// Q25: falls back to base language tag if exact variant is not cached
    /// (e.g. "zh-Hans" → "zh" if the "zh-Hans" file is absent).
    func loadMessages() -> InAppMessagesFile? {
        let lang = Locale.current.languageCode ?? "en"
        if let result = load(InAppMessagesFile.self, kind: .messages(lang: lang)) {
            return result
        }
        // Language fallback: "zh-Hans" → "zh"
        let baseLang = String(lang.split(separator: "-").first ?? Substring(lang))
        if baseLang != lang {
            return load(InAppMessagesFile.self, kind: .messages(lang: baseLang))
        }
        return nil
    }

    // MARK: - Private: single-file fetch with CDN domain fallback

    private func fetchFile(
        kind: FileKind,
        cdnDomains: [String],
        appId: String,
        completion: @escaping (Bool) -> Void
    ) {
        let cached: InAppCachedFile? = loadMeta(key: kind.metaKey)
        // Always check CDN for updates (on subscription response and foreground).
        // ETag/HEAD prevents unnecessary body downloads for unchanged content.
        // The 72-hour window is only used by load() to decide if cached data is
        // too stale to show — it does NOT gate fetching.
        tryDomain(
            domains: cdnDomains,
            index: 0,
            kind: kind,
            appId: appId,
            cached: cached,
            completion: completion
        )
    }

    private func tryDomain(
        domains: [String],
        index: Int,
        kind: FileKind,
        appId: String,
        cached: InAppCachedFile?,
        completion: @escaping (Bool) -> Void
    ) {
        guard index < domains.count else {
            // All CDN domains exhausted without success. Existing cache unchanged.
            AppPushService.log("IAM CDN: all domains exhausted for \(kind.diskFilename)", level: .warn)
            completion(false)
            return
        }

        let domain = domains[index]
        let path   = kind.remotePath(appId: appId)

        guard let url = URL(string: "https://\(domain)/\(path)") else {
            tryDomain(domains: domains, index: index + 1,
                      kind: kind, appId: appId, cached: cached, completion: completion)
            return
        }

        headThenGet(url: url, kind: kind, cached: cached) { [weak self] success, changed in
            if success {
                completion(changed)
            } else {
                // Error or 404 on this CDN — try the next domain.
                self?.tryDomain(domains: domains, index: index + 1,
                                kind: kind, appId: appId, cached: cached, completion: completion)
            }
        }
    }

    // MARK: - HEAD + conditional GET

    /// Sends HEAD to check ETag; if changed sends GET to fetch body.
    /// `success` = CDN responded (even if body unchanged); `changed` = body was updated.
    private func headThenGet(
        url: URL,
        kind: FileKind,
        cached: InAppCachedFile?,
        completion: @escaping (_ success: Bool, _ changed: Bool) -> Void
    ) {
        var headReq = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        headReq.httpMethod = "HEAD"

        session.dataTask(with: headReq) { [weak self] _, response, error in
            guard let self else { return }

            guard error == nil, let http = response as? HTTPURLResponse else {
                completion(false, false)
                return
            }

            switch http.statusCode {
            case 200:
                let serverEtag     = http.value(forHTTPHeaderField: "ETag")
                let serverLastMod  = http.value(forHTTPHeaderField: "Last-Modified")

                // ETag match → body is unchanged; just refresh fetchedAt so we don't re-fetch for 72 h.
                if let cachedEtag = cached?.etag, let serverEtag, cachedEtag == serverEtag {
                    self.touchFetchedAt(kind: kind, cached: cached!, domain: url.host ?? "")
                    AppPushService.log("IAM CDN: \(kind.diskFilename) up-to-date (ETag match)", level: .debug)
                    completion(true, false)
                    return
                }

                // ETag changed (or not present) → download the new body.
                self.getBody(url: url, kind: kind,
                             serverEtag: serverEtag, serverLastModified: serverLastMod,
                             completion: completion)

            case 404:
                // File not on this CDN — signal failure so caller tries next domain.
                completion(false, false)

            default:
                completion(false, false)
            }
        }.resume()
    }

    private func getBody(
        url: URL,
        kind: FileKind,
        serverEtag: String?,
        serverLastModified: String?,
        completion: @escaping (Bool, Bool) -> Void
    ) {
        var getReq = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        getReq.httpMethod = "GET"

        session.dataTask(with: getReq) { [weak self] data, response, error in
            guard let self else { return }

            guard error == nil,
                  let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode),
                  let data else {
                completion(false, false)
                return
            }

            // Size limits: 512 KB for segments, 4 MB for messages.
            let sizeLimit: Int
            switch kind {
            case .segments: sizeLimit = 512 * 1_024
            case .messages: sizeLimit = 4 * 1_024 * 1_024
            }
            guard data.count <= sizeLimit else {
                AppPushService.log("IAM CDN: \(kind.diskFilename) exceeds size limit (\(data.count) B)", level: .warn)
                completion(false, false)
                return
            }

            // Validate that the body is decodable before replacing the cached copy.
            let isValid: Bool
            switch kind {
            case .segments: isValid = (try? JSONDecoder().decode(InAppSegmentsFile.self, from: data)) != nil
            case .messages: isValid = (try? JSONDecoder().decode(InAppMessagesFile.self, from: data)) != nil
            }
            guard isValid else {
                AppPushService.log("IAM CDN: \(kind.diskFilename) failed validation, keeping existing cache", level: .warn)
                completion(false, false)
                return
            }

            // Prefer ETag from HEAD response; fall back to GET response header.
            let etag    = serverEtag    ?? http.value(forHTTPHeaderField: "ETag")
            let lastMod = serverLastModified ?? http.value(forHTTPHeaderField: "Last-Modified")
            let domain  = url.host ?? ""

            // Atomic write: body file first, then update metadata in UserDefaults.
            guard self.writeBody(data, kind: kind) else {
                completion(false, false)
                return
            }

            let previousVersion = self.loadMeta(key: kind.metaKey)?.bodyVersion ?? 0
            let meta = InAppCachedFile(
                cdnDomain: domain,
                etag: etag,
                lastModified: lastMod,
                fetchedAt: Date().timeIntervalSince1970,
                bodyVersion: previousVersion + 1
            )
            self.saveMeta(meta, key: kind.metaKey)

            AppPushService.log("IAM CDN: fetched \(kind.diskFilename) v\(previousVersion + 1) from \(domain)", level: .debug)
            completion(true, true)
        }.resume()
    }

    // MARK: - Disk I/O helpers

    private func load<T: Decodable>(_ type: T.Type, kind: FileKind) -> T? {
        guard let meta = loadMeta(key: kind.metaKey),
              Date().timeIntervalSince1970 - meta.fetchedAt < cacheValidity,
              let url  = bodyURL(for: kind),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    /// Writes body data atomically (Foundation's `.atomic` write option does temp-file+rename).
    private func writeBody(_ data: Data, kind: FileKind) -> Bool {
        guard let url = bodyURL(for: kind) else { return false }
        do {
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            AppPushService.log("IAM CDN: body write failed for \(kind.diskFilename): \(error)", level: .warn)
            return false
        }
    }

    private func bodyURL(for kind: FileKind) -> URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent(kind.diskFilename)
    }

    // MARK: - Metadata (UserDefaults)

    /// Refreshes `fetchedAt` without changing body or ETag, resetting the 72 h validity window.
    private func touchFetchedAt(kind: FileKind, cached: InAppCachedFile, domain: String) {
        let updated = InAppCachedFile(
            cdnDomain: domain.isEmpty ? cached.cdnDomain : domain,
            etag: cached.etag,
            lastModified: cached.lastModified,
            fetchedAt: Date().timeIntervalSince1970,
            bodyVersion: cached.bodyVersion
        )
        saveMeta(updated, key: kind.metaKey)
    }

    private func loadMeta(key: String) -> InAppCachedFile? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(InAppCachedFile.self, from: data)
    }

    private func saveMeta(_ meta: InAppCachedFile, key: String) {
        if let data = try? JSONEncoder().encode(meta) { defaults.set(data, forKey: key) }
    }
}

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

    // MARK: - Fetch

    /// Check CDN files for updates. `completion(true)` if at least one file changed.
    func refresh(cdnDomains: [String], completion: @escaping (Bool) -> Void) {
        // TODO: I3 — Implement HEAD + conditional GET fetch strategy:
        //   1. For each file (segments.json, inapp/{lang}.json):
        //      a. Build URL: https://{cdnDomain}/{appId}/segment/segments.json
        //                    https://{cdnDomain}/{appId}/inapp/{lang}.json  (Locale.current.languageCode)
        //      b. Try CDN domains in priority order (from config.cdnDomains); first success wins.
        //      c. Send HEAD request; compare ETag / Last-Modified against InAppCachedFile metadata.
        //      d. If changed: send GET with If-None-Match / If-Modified-Since; on 200 write body
        //         atomically to disk then write InAppCachedFile metadata (body first, then meta).
        //         On 304: update fetchedAt timestamp only.
        //      e. A 404 on one CDN → try the next. Never clear an existing good cache on 404.
        //   2. Files are valid for 72 h from fetchedAt; skip HEAD if still fresh.
        //   3. Call completion(true) if at least one file body was updated; completion(false) otherwise.
        //   BE spec refs: D1 (paths), D5 (bare-host, SDK adds https://), D8 (HEAD+conditional GET),
        //                 B14 (always published even when empty), inapp.schema.json / segments.schema.json
        completion(false)
    }

    // MARK: - Load cached files

    /// Returns the decoded segments file if a valid cached copy exists; nil otherwise.
    func loadSegments() -> InAppSegmentsFile? {
        // TODO: I3 — Read segments body from disk cache:
        //   1. Load InAppCachedFile metadata from UserDefaults key InAppStorageKeys.segmentsFileMeta.
        //   2. If fetchedAt is within 72 h AND body file exists on disk: decode InAppSegmentsFile.
        //   3. Return nil if stale, missing, or decode fails (triggers a CDN refresh).
        return nil
    }

    /// Returns the decoded messages file for the current device language if a valid
    /// cached copy exists; nil otherwise.
    func loadMessages() -> InAppMessagesFile? {
        // TODO: I3 — Read inapp/{lang}.json body from disk cache:
        //   1. Determine language: Locale.current.languageCode ?? "en".
        //   2. Load InAppCachedFile metadata from UserDefaults key InAppStorageKeys.messagesFileMeta.
        //   3. If fetchedAt within 72 h AND body file exists: decode InAppMessagesFile.
        //   4. Fall back to base language tag if exact match missing (Q25 language fallback).
        //   5. Return nil if stale, missing, or decode fails.
        return nil
    }
}

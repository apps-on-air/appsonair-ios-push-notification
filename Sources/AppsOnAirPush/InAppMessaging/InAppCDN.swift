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
        completion(false)
    }

    // MARK: - Load cached files

    /// Returns the decoded segments file if a valid cached copy exists; nil otherwise.
    func loadSegments() -> InAppSegmentsFile? {
        return nil
    }

    /// Returns the decoded messages file for the current device language if a valid
    /// cached copy exists; nil otherwise.
    func loadMessages() -> InAppMessagesFile? {
        return nil
    }
}

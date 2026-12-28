import Foundation

/// A CDN domain from the backend's `cdnDomains`: an https host, optionally followed by a path
/// prefix the files sit under (`appsonair-local.b-cdn.net/app-details`). Files are fetched from
/// `https://{domain}/{appId}/{file}`.
enum IamCdnDomain {

    // RFC 1123 hostname: labels of letters, digits and inner hyphens, at least one dot, no
    // trailing dot. No scheme, port, userinfo or IP literal.
    private static let hostname = try! NSRegularExpression(
        pattern: "^(?=.{1,253}$)(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\\.)+[a-z](?:[a-z0-9-]{0,61}[a-z0-9])?$"
    )

    // One path segment: URL-safe unreserved characters only, so no query, fragment, escape or `..`.
    private static let segment = try! NSRegularExpression(pattern: "^[A-Za-z0-9._~-]{1,64}$")

    static let maxSegments = 8

    private static func matches(_ re: NSRegularExpression, _ s: String) -> Bool {
        re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }

    /// The domain in canonical form (host lower-cased, path case kept, no trailing slash), or nil
    /// when it is not a bare host with an optional safe path prefix.
    static func normalize(_ raw: String?) -> String? {
        guard var value = raw?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        while value.hasSuffix("/") { value.removeLast() }
        guard !value.isEmpty else { return nil }
        let parts = value.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
        let host = String(parts[0]).lowercased()
        guard matches(hostname, host) else { return nil }
        guard parts.count == 2 else { return host }
        let segments = parts[1].split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard segments.count <= maxSegments else { return nil }
        for s in segments where !matches(segment, s) || s == "." || s == ".." { return nil }
        return host + "/" + segments.joined(separator: "/")
    }

    /// Valid domains in canonical form, deduped, order kept.
    static func sanitize(_ domains: [String]) -> [String] {
        var out: [String] = []
        for d in domains { if let n = normalize(d), !out.contains(n) { out.append(n) } }
        return out
    }
}

// MARK: - AppsOnAirIamBridge
//
// The in-app message bridge version this SDK speaks (master §5.3). One constant for every
// place that needs it: message eligibility (`min_bridge_version`), the bridge `init`, and the
// `X-Iam-Bridge-Version` header on every backend request — the backend counts "In-app capable"
// and "Outdated SDK" from that header (B16, N5). In the shared target so the Notification
// Service Extension sends the same value.

public enum AppsOnAirIamBridge {
    public static let version = 1
    public static let headerName = "X-Iam-Bridge-Version"
    public static var headerValue: String { String(version) }
}

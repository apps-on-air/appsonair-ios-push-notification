public struct EnvironmentConfig {
// MARK: - Production Config:
    public static let serverBaseURL = "https://push.appsonair.com/"

// MARK: - API Endpoints:
    public static let registerDevice = serverBaseURL + "v1/subscriptions"

    /// PATCH target for a single subscription. Append the `subscriptionId`:
    ///   subscriptionById + "<subscriptionId>"  →  …/v1/subscriptions/<id>
    public static let subscriptionById = serverBaseURL + "v1/subscriptions/"

    /// POST target for the delivery-receipt event — sent once a push has been
    /// confirmed delivered to the device (NSE), powers "Delivered" analytics.
    public static let eventDelivered = serverBaseURL + "v1/events/delivered"

    /// POST target for the open event — sent once the user taps a notification's body.
    public static let eventOpened = serverBaseURL + "v1/events/opened"

    /// POST target for the click event — sent once the user taps a notification's action button.
    public static let eventClicked = serverBaseURL + "v1/events/clicked"

    /// POST target for starting a session when the device is already registered
    /// (the register response itself starts the first session of a launch).
    public static let startSession = serverBaseURL + "v1/sessions"

    /// PATCH target for ending a session. Append the `sessionId`:
    ///   sessionById + "<sessionId>"  →  …/v1/sessions/<id>
    public static let sessionById = serverBaseURL + "v1/sessions/"

    // MARK: - IAM Event endpoints
    // Append the messageId then the event type path:
    //   iamMessageBase + "<messageId>/impression"
    //   iamMessageBase + "<messageId>/click"
    //   iamMessageBase + "<messageId>/page-view"
    //   iamMessageBase + "<messageId>/dismiss"
    public static let iamMessageBase = serverBaseURL + "v1/in-app-messages/"

    /// GET target for IAM preview on test devices. Append the previewId:
    ///   iamPreviewBase + "<previewId>"  →  …/v1/in-app-messages/previews/<id>
    public static let iamPreviewBase = serverBaseURL + "v1/in-app-messages/previews/"
}

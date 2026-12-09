import Foundation

// MARK: - InAppEventQueue
//
// Batches and delivers IAM analytics events to the backend.
// Events are persisted to disk immediately on enqueue so they survive process kills.
//
// Supported event types: IMPRESSION, CLICK, DISMISS, PAGE_VIEW.
// Flush is triggered after each enqueue and on app foreground.

final class InAppEventQueue {

    func enqueue(
        type: InAppEventType,
        messageId: String,
        actionId: String? = nil,
        dismissReason: InAppDismissReason? = nil,
        pageId: String? = nil
    ) {
        // TODO: I8 — Build and persist InAppEvent, then flush:
        //   1. Build InAppEvent:
        //        subscriptionId  = stored subscription ID (UserDefaults)
        //        sessionId       = current session ID from AppPushService
        //        displayId       = per-impression UUID (generated at IMPRESSION time, reused for
        //                          subsequent CLICK / PAGE_VIEW / DISMISS of the same display)
        //        language        = Locale.current.languageCode ?? "en"
        //        platform        = "ios"
        //        occurredAt      = ISO 8601 UTC string (Date → ISO8601DateFormatter)
        //        actionId        = passed-in actionId (CLICK only)
        //        pageId          = passed-in pageId (CLICK + PAGE_VIEW)
        //        dismissReason   = passed-in reason.rawValue (DISMISS only)
        //   2. Persist event to disk immediately (append to JSON array) so it survives process kills.
        //   3. Call flush() to attempt delivery.
        //
        //   BE spec refs: S2 impression, S3 click, S4 page-view, S5 dismiss (§8.3).
        //   Snake_case body: subscription_id, session_id, display_id, occurred_at, action_id,
        //                    page_id, reason. Auth: X-App-Id header.
    }

    func flush() {
        // TODO: I8 — Deliver persisted events to the backend:
        //   1. Load all pending events from disk.
        //   2. For each event POST to the matching endpoint:
        //        IMPRESSION → POST /v1/in-app-messages/:id/impression
        //        CLICK      → POST /v1/in-app-messages/:id/click
        //        PAGE_VIEW  → POST /v1/in-app-messages/:id/page-view
        //        DISMISS    → POST /v1/in-app-messages/:id/dismiss
        //      Header: X-App-Id. Expect 202 { accepted: true }.
        //   3. On success: remove event from disk.
        //   4. On failure (non-2xx / network error): keep on disk; retry on next flush.
        //      Use exponential back-off capped at 24 h. Accept up to 7-day-old events (BE accepts them).
        //   5. Flush is triggered after each enqueue() and on UIApplication.didBecomeActiveNotification.
        //   6. Optional later: batch multiple events into one request (B13).
        //
        //   BE spec refs: §3.10, S2–S5 (§8.3), Redis SET NX dedupe on backend (SDK just retries safely).
    }
}

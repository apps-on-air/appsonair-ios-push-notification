import Foundation
#if SWIFT_PACKAGE
import AppsOnAir_AppPush_Shared
#endif

// MARK: - InAppEventQueue
//
// Batches and delivers IAM analytics events to the backend.
// Events are persisted to UserDefaults immediately on enqueue so they survive
// process kills and are retried on subsequent app launches.
//
// Delivery endpoints (BE spec §8.3):
//   IMPRESSION → POST /v1/in-app-messages/:id/impression
//   CLICK      → POST /v1/in-app-messages/:id/click
//   PAGE_VIEW  → POST /v1/in-app-messages/:id/page-view
//   DISMISS    → POST /v1/in-app-messages/:id/dismiss
//
// Retry strategy:
//   • Exponential back-off: 30 s → 2 m → 8 m → 32 m → … capped at 24 h.
//   • Events older than 7 days are silently dropped (BE window per spec §3.10).
//   • Backend deduplicates by displayId + type (Redis SET NX), so retries are safe.
//
// displayId lifecycle:
//   • Generated once at IMPRESSION time for a given message display.
//   • Stored in-memory keyed by messageId so CLICK / PAGE_VIEW / DISMISS
//     for the same display share the same displayId.
//   • Cleared when DISMISS is enqueued for that messageId.

final class InAppEventQueue: @unchecked Sendable {

    // MARK: - Constants

    private let maxAge:    TimeInterval = 7  * 24 * 3600  // 7 days
    private let maxDelay:  TimeInterval = 24 * 3600       // 24 h cap
    private let baseDelay: TimeInterval = 30              // 30 s initial back-off

    // MARK: - State

    private let queue    = DispatchQueue(label: "com.appsonair.iam.eventQueue", qos: .utility)
    private let session  = URLSession.shared
    private let defaults = UserDefaults.standard

    /// In-memory map: messageId → displayId (UUID for the current display of that message).
    private var activeDisplayIds: [String: String] = [:]
    private var isFlushing = false

    // MARK: - Injected context (read once on main thread from InAppController, then used on queue)
    // Stored as plain strings to avoid MainActor isolation issues on the serial queue.
    var appId: String = ""
    var subscriptionId: String? = nil
    var sessionId: String? = nil

    // MARK: - Init

    init() {
        if let saved = defaults.dictionary(forKey: InAppStorageKeys.activeDisplayIds) as? [String: String] {
            activeDisplayIds = saved
        }
    }

    // MARK: - Public API

    func enqueue(
        type: InAppEventType,
        messageId: String,
        actionId: String? = nil,
        dismissReason: InAppDismissReason? = nil,
        pageId: String? = nil
    ) {
        queue.async { [weak self] in
            self?.enqueueSync(type: type, messageId: messageId,
                              actionId: actionId, dismissReason: dismissReason, pageId: pageId)
        }
    }

    func flush() {
        queue.async { [weak self] in self?.flushSync() }
    }

    // MARK: - Private: enqueue

    private func enqueueSync(
        type: InAppEventType,
        messageId: String,
        actionId: String?,
        dismissReason: InAppDismissReason?,
        pageId: String?
    ) {
        // Resolve displayId: generate at IMPRESSION; reuse for CLICK/PAGE_VIEW/DISMISS.
        let displayId: String
        if type == .impression {
            let newId = UUID().uuidString
            activeDisplayIds[messageId] = newId
            persistDisplayIds()
            displayId = newId
        } else {
            displayId = activeDisplayIds[messageId] ?? UUID().uuidString
        }

        // Build ISO 8601 UTC timestamp.
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let occurredAt = formatter.string(from: Date())

        let event = InAppEvent(
            subscriptionId: subscriptionId,
            sessionId: sessionId,
            displayId: displayId,
            language: Locale.current.languageCode ?? "en",
            platform: "ios",
            occurredAt: occurredAt,
            actionId: actionId,
            pageId: pageId,
            dismissReason: dismissReason?.rawValue
        )

        let persisted = InAppPersistedEvent(
            id: UUID().uuidString,
            messageId: messageId,
            type: type.rawValue,
            event: event,
            enqueuedAt: Date().timeIntervalSince1970,
            attempts: 0,
            retryAfter: 0
        )

        var pending = loadPending()
        pending.append(persisted)
        savePending(pending)

        // Clear displayId after DISMISS — next display of this message gets a fresh UUID.
        if type == .dismiss {
            activeDisplayIds.removeValue(forKey: messageId)
            persistDisplayIds()
        }

        AppPushService.log("IAM EventQueue: enqueued \(type.rawValue) for \(messageId)", level: .debug)
        flushSync()
    }

    // MARK: - Private: flush

    private func flushSync() {
        guard !isFlushing else { return }
        isFlushing = true

        var pending = loadPending()
        let now = Date().timeIntervalSince1970

        // Drop events older than 7 days.
        let fresh = pending.filter { now - $0.enqueuedAt < maxAge }
        if fresh.count != pending.count {
            AppPushService.log("IAM EventQueue: dropped \(pending.count - fresh.count) expired event(s)", level: .debug)
        }
        pending = fresh

        guard !pending.isEmpty else {
            savePending(pending)
            isFlushing = false
            return
        }

        // Capture the IDs we are attempting so we can merge results without
        // overwriting events that are enqueued concurrently during the flush.
        let startingIds = Set(pending.map { $0.id })
        let group = DispatchGroup()

        for event in pending {
            guard now >= event.retryAfter else { continue }

            group.enter()
            deliver(event) { [weak self] success in
                guard let self else { group.leave(); return }
                self.queue.async {
                    if success {
                        pending.removeAll { $0.id == event.id }
                    } else {
                        // Build updated entry using snapshot fields — no mutable capture needed.
                        let nextAttempts = event.attempts + 1
                        let delay = min(self.baseDelay * pow(4.0, Double(nextAttempts - 1)), self.maxDelay)
                        let updated = InAppPersistedEvent(
                            id: event.id,
                            messageId: event.messageId,
                            type: event.type,
                            event: event.event,
                            enqueuedAt: event.enqueuedAt,
                            attempts: nextAttempts,
                            retryAfter: Date().timeIntervalSince1970 + delay
                        )
                        if let idx = pending.firstIndex(where: { $0.id == event.id }) {
                            pending[idx] = updated
                        }
                        AppPushService.log(
                            "IAM EventQueue: failed \(event.type) (\(event.messageId)), retry in \(Int(delay))s",
                            level: .debug
                        )
                    }
                    group.leave()
                }
            }
        }

        group.notify(queue: queue) { [weak self] in
            guard let self else { return }
            // Reload fresh state — new events may have been enqueued during the flush.
            // Merge: preserve new events, apply flush results to the events we attempted.
            var current = self.loadPending()
            let flushedMap = Dictionary(uniqueKeysWithValues: pending.map { ($0.id, $0) })
            current = current.compactMap { event in
                guard startingIds.contains(event.id) else {
                    return event                   // added during flush — keep untouched
                }
                return flushedMap[event.id]        // nil = successfully delivered → remove
            }
            self.savePending(current)
            self.isFlushing = false
        }
    }

    // MARK: - Private: HTTP delivery
    // Uses InAppEventType.endpointPath — no switch needed.

    private func deliver(_ event: InAppPersistedEvent, completion: @escaping (Bool) -> Void) {
        guard let type = InAppEventType(rawValue: event.type) else {
            AppPushService.log("IAM EventQueue: unknown event type '\(event.type)'", level: .warn)
            completion(true)   // drop unknown types silently
            return
        }

        let urlString = EnvironmentConfig.iamMessageBase + event.messageId + "/" + type.endpointPath
        guard let url = URL(string: urlString),
              let body = try? JSONEncoder().encode(event.event) else {
            completion(true)
            return
        }

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.httpBody   = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(appId, forHTTPHeaderField: "X-App-Id")

        session.dataTask(with: request) { _, response, error in
            if let error {
                AppPushService.log("IAM EventQueue: network error — \(error.localizedDescription)", level: .debug)
                completion(false)
                return
            }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            completion((200...299).contains(status))
        }.resume()
    }

    // MARK: - Persistence helpers

    private func loadPending() -> [InAppPersistedEvent] {
        guard let data = defaults.data(forKey: InAppStorageKeys.pendingEvents) else { return [] }
        return (try? JSONDecoder().decode([InAppPersistedEvent].self, from: data)) ?? []
    }

    private func savePending(_ events: [InAppPersistedEvent]) {
        if let data = try? JSONEncoder().encode(events) {
            defaults.set(data, forKey: InAppStorageKeys.pendingEvents)
        }
    }

    private func persistDisplayIds() {
        defaults.set(activeDisplayIds, forKey: InAppStorageKeys.activeDisplayIds)
    }
}

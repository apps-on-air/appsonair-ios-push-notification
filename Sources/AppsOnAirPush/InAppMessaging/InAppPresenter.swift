import UIKit
import WebKit

// MARK: - InAppContainerViewController
//
// Native modal container hosting the WKWebView-rendered message.
// Presented with .overFullScreen so app content is visible behind the backdrop.
//
// Layouts:
//   MODAL        — centered card, overlay backdrop, optional outside-tap dismiss
//   BANNER_TOP   — top banner, no overlay, swipe-up to dismiss
//   BANNER_BOTTOM — bottom banner, no overlay, swipe-down to dismiss
//   FULL_SCREEN  — edge-to-edge, no overlay
//   HTML         — treated as MODAL
//
// Dismiss paths: close button, swipe gesture, backdrop tap, JS bridge, auto-timer.

final class InAppContainerViewController: UIViewController {

    weak var iamDelegate: InAppContainerDelegate?
    private(set) var message: InAppMessage?
    private var renderer: InAppWebViewRenderer?

    private let backdropView  = UIView()
    private let cardView      = UIView()
    private var autoDismissTimer: Timer?
    private var autoDismissRemaining: TimeInterval = 0
    private var autoDismissStarted: Date?
    private var isDismissing = false

    init(message: InAppMessage, renderer: InAppWebViewRenderer) {
        self.message  = message
        self.renderer = renderer
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .overFullScreen

        // Animation per style (reduced motion always fades)
        let animation = message.style?.animation ?? "SLIDE"
        if UIAccessibility.isReduceMotionEnabled || animation == "FADE" || animation == "NONE" {
            modalTransitionStyle = .crossDissolve
        } else {
            modalTransitionStyle = .coverVertical
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        setupLayout()
        setupGestures()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        startAutoDismissIfNeeded()
        NotificationCenter.default.addObserver(self, selector: #selector(onBackground),
            name: UIApplication.didEnterBackgroundNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(onForeground),
            name: UIApplication.didBecomeActiveNotification,   object: nil)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        autoDismissTimer?.invalidate()
        autoDismissTimer = nil
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: - Layout

    private func setupLayout() {
        guard let message = message, let webView = renderer?.webView else { return }
        let layout = message.layout ?? .modal
        let style  = message.style

        switch layout {
        case .modal, .html:
            setupModalLayout(webView: webView, style: style)
        case .bannerTop:
            setupBannerLayout(webView: webView, style: style, isTop: true)
        case .bannerBottom:
            setupBannerLayout(webView: webView, style: style, isTop: false)
        case .fullScreen:
            setupFullScreenLayout(webView: webView)
        }
    }

    private func setupModalLayout(webView: WKWebView, style: InAppMessageStyle?) {
        // Backdrop
        backdropView.translatesAutoresizingMaskIntoConstraints = false
        backdropView.backgroundColor = hexColor(style?.overlayColor) ?? UIColor.black.withAlphaComponent(0.5)
        view.addSubview(backdropView)
        NSLayoutConstraint.activate([
            backdropView.topAnchor.constraint(equalTo: view.topAnchor),
            backdropView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            backdropView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            backdropView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])

        // Card
        cardView.translatesAutoresizingMaskIntoConstraints = false
        cardView.backgroundColor = .clear
        cardView.layer.cornerRadius = CGFloat(style?.cornerRadius ?? 12)
        cardView.layer.masksToBounds = true
        view.addSubview(cardView)

        // Width: min(window − 48, 480); height: max 85% of safe area
        let widthConstraint = cardView.widthAnchor.constraint(equalTo: view.widthAnchor, constant: -48)
        widthConstraint.priority = .defaultHigh
        let maxWidthConstraint = cardView.widthAnchor.constraint(lessThanOrEqualToConstant: 480)
        maxWidthConstraint.priority = .required

        NSLayoutConstraint.activate([
            cardView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            cardView.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            widthConstraint,
            maxWidthConstraint,
            cardView.heightAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.heightAnchor, multiplier: 0.85),
        ])

        embedWebView(webView, in: cardView)

        if style?.closeButton ?? true {
            addCloseButton(to: cardView)
        }
    }

    private func setupBannerLayout(webView: WKWebView, style: InAppMessageStyle?, isTop: Bool) {
        cardView.translatesAutoresizingMaskIntoConstraints = false
        cardView.backgroundColor = .clear
        view.addSubview(cardView)

        // Banners don't scroll — the whole card slides away on swipe.
        // Disabling scroll here lets gesture recognizers on the scrollView propagate.
        webView.scrollView.isScrollEnabled = false

        // Width: window − 24, max 600
        let widthConstraint = cardView.widthAnchor.constraint(equalTo: view.widthAnchor, constant: -24)
        widthConstraint.priority = .defaultHigh
        let maxWidthConstraint = cardView.widthAnchor.constraint(lessThanOrEqualToConstant: 600)
        maxWidthConstraint.priority = .required

        var constraints: [NSLayoutConstraint] = [
            cardView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            widthConstraint,
            maxWidthConstraint,
            // Minimum height so the banner is always visible.
            cardView.heightAnchor.constraint(greaterThanOrEqualToConstant: 48),
            cardView.heightAnchor.constraint(lessThanOrEqualTo: view.heightAnchor, multiplier: 0.4),
        ]

        if isTop {
            constraints.append(cardView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor))
        } else {
            constraints.append(cardView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor))
        }
        NSLayoutConstraint.activate(constraints)

        embedWebView(webView, in: cardView)
    }

    private func setupFullScreenLayout(webView: WKWebView) {
        webView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(webView)
        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: view.topAnchor),
            webView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
    }

    private func embedWebView(_ webView: WKWebView, in container: UIView) {
        webView.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(webView)
        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: container.topAnchor),
            webView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
        ])
    }

    private func addCloseButton(to containerView: UIView) {
        let closeButton = UIButton(type: .system)
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        closeButton.setImage(UIImage(systemName: "xmark"), for: .normal)
        closeButton.tintColor       = .label
        closeButton.backgroundColor = UIColor.systemBackground.withAlphaComponent(0.8)
        closeButton.layer.cornerRadius = 16
        closeButton.layer.masksToBounds = true
        closeButton.addTarget(self, action: #selector(onCloseButtonTapped), for: .touchUpInside)
        containerView.addSubview(closeButton)
        containerView.bringSubviewToFront(closeButton)
        NSLayoutConstraint.activate([
            closeButton.topAnchor.constraint(equalTo: containerView.topAnchor, constant: 8),
            closeButton.trailingAnchor.constraint(equalTo: containerView.trailingAnchor, constant: -8),
            closeButton.widthAnchor.constraint(equalToConstant: 32),
            closeButton.heightAnchor.constraint(equalToConstant: 32),
        ])
    }

    // MARK: - Gestures

    private func setupGestures() {
        guard let message = message else { return }
        let layout = message.layout ?? .modal

        switch layout {
        case .modal, .html:
            guard message.style?.dismissOnOutsideClick ?? true else { return }
            let tap = UITapGestureRecognizer(target: self, action: #selector(onBackdropTapped(_:)))
            backdropView.addGestureRecognizer(tap)
        case .bannerTop:
            // Attach to webView.scrollView — WKWebView's internal scroll view intercepts
            // all pan/swipe touches on the cardView, so gestures on cardView never fire.
            let swipe = UISwipeGestureRecognizer(target: self, action: #selector(onSwipeDismiss))
            swipe.direction = .up
            renderer?.webView?.scrollView.addGestureRecognizer(swipe)
        case .bannerBottom:
            let swipe = UISwipeGestureRecognizer(target: self, action: #selector(onSwipeDismiss))
            swipe.direction = .down
            renderer?.webView?.scrollView.addGestureRecognizer(swipe)
        case .fullScreen:
            break
        }
    }

    // MARK: - Auto-dismiss (pauses in background, per spec §8.8)

    private func startAutoDismissIfNeeded() {
        guard let seconds = message?.style?.autoDismissSeconds, seconds > 0 else { return }
        autoDismissRemaining = seconds
        scheduleAutoDismissTimer(interval: seconds)
    }

    private func scheduleAutoDismissTimer(interval: TimeInterval) {
        autoDismissStarted = Date()
        autoDismissTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: false) { [weak self] _ in
            self?.triggerDismiss(reason: .auto)
        }
    }

    @objc private func onBackground() {
        guard let timer = autoDismissTimer, timer.isValid, let started = autoDismissStarted else { return }
        autoDismissRemaining = max(0, autoDismissRemaining - Date().timeIntervalSince(started))
        autoDismissTimer?.invalidate()
        autoDismissTimer = nil
    }

    @objc private func onForeground() {
        guard autoDismissRemaining > 0 else { return }
        scheduleAutoDismissTimer(interval: autoDismissRemaining)
    }

    // MARK: - Dismiss actions

    @objc private func onCloseButtonTapped() { triggerDismiss(reason: .closeButton) }

    @objc private func onBackdropTapped(_ gesture: UITapGestureRecognizer) {
        let location = gesture.location(in: view)
        guard !cardView.frame.contains(location) else { return }
        triggerDismiss(reason: .backdrop)
    }

    @objc private func onSwipeDismiss() { triggerDismiss(reason: .swipe) }

    /// Entry point for all dismiss paths. Guards against double-dismiss.
    func triggerDismiss(reason: InAppDismissReason) {
        guard !isDismissing else { return }
        isDismissing = true
        autoDismissTimer?.invalidate()
        autoDismissTimer = nil
        iamDelegate?.container(self, didDismissWithReason: reason)
    }

    // MARK: - Hex color helper

    private func hexColor(_ hex: String?) -> UIColor? {
        guard let hex = hex else { return nil }
        var str = hex.trimmingCharacters(in: .whitespaces)
        if str.hasPrefix("#") { str = String(str.dropFirst()) }
        guard str.count == 6 || str.count == 8 else { return nil }
        var value: UInt64 = 0
        guard Scanner(string: str).scanHexInt64(&value) else { return nil }
        if str.count == 8 {
            return UIColor(
                red:   CGFloat((value >> 24) & 0xFF) / 255,
                green: CGFloat((value >> 16) & 0xFF) / 255,
                blue:  CGFloat((value >> 8)  & 0xFF) / 255,
                alpha: CGFloat( value        & 0xFF) / 255
            )
        }
        return UIColor(
            red:   CGFloat((value >> 16) & 0xFF) / 255,
            green: CGFloat((value >> 8)  & 0xFF) / 255,
            blue:  CGFloat( value        & 0xFF) / 255,
            alpha: 1
        )
    }
}

// MARK: - InAppContainerDelegate

@MainActor
protocol InAppContainerDelegate: AnyObject {
    func container(_ vc: InAppContainerViewController, didDismissWithReason reason: InAppDismissReason)
    func container(_ vc: InAppContainerViewController, didClickAction actionId: String, url: String?)
}

// MARK: - InAppPresenter
//
// Finds the topmost UIViewController, fires will/did display callbacks,
// and presents InAppContainerViewController.
// All state accessed on the main actor.

@MainActor
final class InAppPresenter {

    static let shared = InAppPresenter()
    private init() {}

    private weak var currentContainer: InAppContainerViewController?
    private var currentRenderer: InAppWebViewRenderer?
    private var pendingMessage: InAppMessage?
    private weak var currentController: InAppController?

    // True from present() through cleanUp() — covers both the loading phase
    // (renderer loading HTML, container not yet created) and the visible phase.
    private var isBusy = false

    // Bug 2 fix: retry once on render failure; skip for the rest of the session after that.
    private var renderRetryCount: [String: Int] = [:]
    private var sessionSkippedIds: Set<String>  = []

    var isPresenting: Bool { isBusy }

    // MARK: - Present

    func present(message: InAppMessage, controller: InAppController) {
        guard !isPresenting else {
            AppPushService.log("IAM presenter: already presenting, skipping message \(message.id)", level: .debug)
            return
        }

        // Skip messages that exhausted render retries this session.
        if sessionSkippedIds.contains(message.id) {
            AppPushService.log("IAM: session-skipped message \(message.id)", level: .debug)
            controller.notifySkipped(messageId: message.id)
            return
        }

        // Fire willDisplay — host app can call preventDefault() to suppress.
        let willEvent = InAppWillDisplayEvent(messageId: message.id)
        controller.listener?.iamWillDisplay(event: willEvent)
        guard !willEvent.isPreventDefault else {
            AppPushService.log("IAM: display prevented for message \(message.id)", level: .debug)
            // Message was never shown — do NOT fire a DISMISS event.
            controller.notifySkipped(messageId: message.id)
            return
        }

        isBusy            = true
        pendingMessage    = message
        currentController = controller

        let renderer = InAppWebViewRenderer()
        renderer.delegate = self
        currentRenderer   = renderer
        renderer.load(message: message)
        AppPushService.log("IAM presenter: loading message \(message.id)", level: .debug)
    }

    // MARK: - Show (called after renderer fires rendererDidRender)

    private func showPendingMessage(renderer: InAppWebViewRenderer) {
        guard let message = pendingMessage,
              let controller = currentController,
              let topVC = topmostViewController() else {
            cleanUp()
            return
        }

        let container = InAppContainerViewController(message: message, renderer: renderer)
        container.iamDelegate = self
        currentContainer = container

        let animated = (message.style?.animation ?? "SLIDE") != "NONE"
            && !UIAccessibility.isReduceMotionEnabled

        topVC.present(container, animated: animated) { [weak self] in
            guard let self else { return }
            self.currentController?.notifyDisplay(messageId: message.id)
            self.currentController?.listener?.iamDidDisplay(event: InAppDisplayEvent(messageId: message.id))
            AppPushService.log("IAM presenter: displayed message \(message.id)", level: .debug)
        }
    }

    // MARK: - Dismiss

    private func dismissContainer(_ container: InAppContainerViewController, reason: InAppDismissReason) {
        guard let message = container.message, let controller = currentController else {
            cleanUp()
            return
        }

        controller.listener?.iamWillDismiss(event: InAppDismissEvent(messageId: message.id, reason: reason))

        let animated = (message.style?.animation ?? "SLIDE") != "NONE"
            && !UIAccessibility.isReduceMotionEnabled

        container.dismiss(animated: animated) { [weak self] in
            guard let self else { return }
            controller.listener?.iamDidDismiss(event: InAppDismissEvent(messageId: message.id, reason: reason))
            controller.notifyDismissed(messageId: message.id, reason: reason)
            AppPushService.log("IAM presenter: dismissed message \(message.id) reason=\(reason)", level: .debug)
            self.cleanUp()
        }
    }

    private func cleanUp() {
        currentRenderer?.destroy()
        currentRenderer   = nil
        currentContainer  = nil
        pendingMessage    = nil
        currentController = nil
        isBusy            = false
    }

    // MARK: - URL handling

    private func handleURL(_ urlString: String) {
        // Check host-app handler first
        if let handler = currentController?.urlHandler, handler(urlString) { return }

        guard let url = URL(string: urlString) else { return }

        // Blocked schemes (spec §4.3)
        let blockedSchemes = ["javascript", "data", "file", "content", "intent",
                              "about", "blob", "vbscript", "android-app"]
        if let scheme = url.scheme, blockedSchemes.contains(scheme) { return }

        UIApplication.shared.open(url, options: [:], completionHandler: nil)
    }

    // MARK: - Topmost VC

    private func topmostViewController() -> UIViewController? {
        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }

        guard let rootVC = scene?.keyWindow?.rootViewController else { return nil }

        var topVC = rootVC
        while let presented = topVC.presentedViewController,
              !(presented is InAppContainerViewController) {
            topVC = presented
        }
        return topVC
    }
}

// MARK: - InAppWebViewRendererDelegate

extension InAppPresenter: InAppWebViewRendererDelegate {

    func rendererDidRender(_ renderer: InAppWebViewRenderer) {
        showPendingMessage(renderer: renderer)
    }

    func renderer(_ renderer: InAppWebViewRenderer, didClickAction actionId: String, url: String?) {
        guard let container = currentContainer else { return }
        container.iamDelegate?.container(container, didClickAction: actionId, url: url)
    }

    func renderer(_ renderer: InAppWebViewRenderer, didDismissWithReason reason: InAppDismissReason) {
        currentContainer?.triggerDismiss(reason: reason)
    }

    func renderer(_ renderer: InAppWebViewRenderer, didNavigateTo url: String) -> Bool {
        handleURL(url)
        return true
    }

    func rendererDidGoToPage(_ renderer: InAppWebViewRenderer, pageId: String) {
        guard let message = currentContainer?.message ?? pendingMessage else { return }
        currentController?.notifyPageView(messageId: message.id, pageId: pageId)
    }

    func renderer(_ renderer: InAppWebViewRenderer, didFailWithError error: InAppError) {
        AppPushService.log("IAM renderer error: \(error.message)", level: .warn)
        currentController?.listener?.iamDidError(error)
        if let container = currentContainer {
            // Message was visible — normal dismiss path.
            container.triggerDismiss(reason: .system)
        } else {
            // Failed before presentation — message was never shown; no DISMISS event.
            let msgId = pendingMessage?.id ?? ""
            let retries = renderRetryCount[msgId] ?? 0
            if retries < 1, let msg = pendingMessage {
                // Retry once.
                renderRetryCount[msgId] = retries + 1
                AppPushService.log("IAM: retrying render for \(msgId)", level: .debug)
                currentRenderer?.destroy()
                currentRenderer = nil
                let newRenderer = InAppWebViewRenderer()
                newRenderer.delegate = self
                currentRenderer = newRenderer
                newRenderer.load(message: msg)
                return
            }
            // Exhausted retries — skip for this session.
            sessionSkippedIds.insert(msgId)
            renderRetryCount.removeValue(forKey: msgId)
            AppPushService.log("IAM: render failed after retry, skipping \(msgId) for session", level: .warn)
            currentController?.notifySkipped(messageId: msgId)
            cleanUp()
        }
    }
}

// MARK: - InAppContainerDelegate

extension InAppPresenter: InAppContainerDelegate {

    func container(_ vc: InAppContainerViewController, didDismissWithReason reason: InAppDismissReason) {
        dismissContainer(vc, reason: reason)
    }

    func container(_ vc: InAppContainerViewController, didClickAction actionId: String, url: String?) {
        guard let message = vc.message else { return }

        // Reject unknown action IDs — only pre-defined actions are allowed (spec §4.4).
        guard let action = message.actions?.first(where: { $0.id == actionId }) else {
            AppPushService.log("IAM: rejected unknown action id '\(actionId)' for message \(message.id)", level: .warn)
            return
        }

        let actionType  = action.type
        // Use only the action's pre-defined URL; ignore any URL sent by the page (spec §4.4).
        let resolvedURL = action.url
        let customData  = action.data

        // Send CLICK analytics event (bug 9 fix).
        currentController?.notifyClick(messageId: message.id,
                                       actionId:  actionId,
                                       pageId:    action.pageId)

        currentController?.listener?.iamDidClick(event: InAppClickEvent(
            messageId:  message.id,
            actionId:   actionId,
            actionType: actionType,
            url:        resolvedURL,
            customData: customData
        ))

        if let urlString = resolvedURL, !urlString.isEmpty {
            handleURL(urlString)
        }

        // Honor the action's close flag (spec §4.4).
        if action.close ?? (actionType == .close) {
            vc.triggerDismiss(reason: .closeButton)
        }
    }
}

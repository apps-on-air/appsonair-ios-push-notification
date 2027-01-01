import UIKit
import WebKit

// MARK: - Windows

/// Finding somewhere to show (master §8.8).
@MainActor
enum IamWindows {

    static func activeScene() -> UIWindowScene? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.first { $0.activationState == .foregroundActive }
    }

    /// The host app's top view controller (never the SDK's own window).
    static func topViewController() -> UIViewController? {
        guard let scene = activeScene() else { return nil }
        let windows = scene.windows.filter { !($0 is IamPassthroughWindow) && !$0.isHidden }
        // While the SDK window is key no app window is: then the app's normal-level window, not
        // a toast or debug overlay window (item 75).
        let window = windows.first { $0.isKeyWindow } ?? windows.first { $0.windowLevel == .normal } ?? windows.first
        var top = window?.rootViewController
        while let presented = top?.presentedViewController, !presented.isBeingDismissed { top = presented }
        return top
    }
}

/// The SDK's own window, above the app and below system alerts (`.alert - 1`, item 54). For a
/// banner, touches outside the card fall through to the app.
final class IamPassthroughWindow: UIWindow {
    /// Touches that hit nothing but the root view pass through.
    var passesThroughOutsideCard = false

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        if passesThroughOutsideCard && (hit === rootViewController?.view || hit === self) { return nil }
        return hit
    }
}

// MARK: - Container

/// Card geometry per position (master §8.8).
struct IamCardGeometry {
    let margin: CGFloat
    let maxWidth: CGFloat
    /// Of the safe-area height.
    let maxHeightFraction: CGFloat

    static let banner = IamCardGeometry(margin: 12, maxWidth: 600, maxHeightFraction: 0.40)
    static let modal = IamCardGeometry(margin: 24, maxWidth: 480, maxHeightFraction: 0.85)

    static func of(_ position: IamLayout) -> IamCardGeometry? {
        switch position {
        case .bannerTop, .bannerBottom: return .banner
        case .modal, .html: return .modal
        case .fullScreen: return nil
        }
    }
}

@MainActor
protocol IamContainerDelegate: AnyObject {
    func containerRequestedDismiss(_ reason: InAppDismissReason)
    /// The container is on screen again, e.g. after something it presented went away.
    func containerDidAppear()
    func containerEnvironmentChanged()
    func containerThemeChanged()
    /// VoiceOver was moved into the message.
    func containerScreenReaderEntered()
}

/// Lays the message out in the SDK window (items 48, 53–57). No native close button and no
/// corner clip: the template draws its own (item 53).
@MainActor
final class IamContainerViewController: UIViewController {

    static let enterMs = 250
    static let exitMs = 200
    static let reducedMotionMs = 150
    static let resizeMs = 150
    static let modalStartScale: CGFloat = 0.92
    static let defaultDim = UIColor.black.withAlphaComponent(CGFloat(0x80) / 255)

    weak var delegate: IamContainerDelegate?
    let message: IamMessage
    let position: IamLayout
    let card = UIView()
    private let backdrop = UIView()
    private var heightConstraint: NSLayoutConstraint?
    private var contentHeight: CGFloat?
    private var lastEnvironmentSize: CGSize = .zero
    /// The app screen under the message: status bar and rotation follow it (item 75).
    private weak var host: UIViewController?
    /// Keyboard frame in screen coordinates; nil while it is down (item 77).
    private var keyboardFrame: CGRect?
    private var keyboardObservers: [NSObjectProtocol] = []

    init(message: IamMessage, host: UIViewController?) {
        self.message = message
        self.position = message.position == .html ? .modal : message.position
        self.host = host
        super.init(nibName: nil, bundle: nil)
    }

    // MARK: Status bar and rotation (item 75)

    /// The app's screen right now: looked up on every ask, so a screen pushed or replaced while
    /// the message is up is followed; the one seen at `show()` is the fallback.
    private var currentHost: UIViewController? { IamWindows.topViewController() ?? host }

    /// UIKit's own rule: a container (tab bar, navigation, custom) may hand the status bar to a
    /// child; follow that chain to the screen that actually decides.
    private static func resolve(_ vc: UIViewController?, _ child: (UIViewController) -> UIViewController?) -> UIViewController? {
        var current = vc
        for _ in 0..<16 {
            guard let c = current, let next = child(c), next !== c else { break }
            current = next
        }
        return current
    }

    private var statusBarStyleSource: UIViewController? { Self.resolve(currentHost) { $0.childForStatusBarStyle } }
    private var statusBarHiddenSource: UIViewController? { Self.resolve(currentHost) { $0.childForStatusBarHidden } }

    override var preferredStatusBarStyle: UIStatusBarStyle { statusBarStyleSource?.preferredStatusBarStyle ?? .default }
    override var prefersStatusBarHidden: Bool { statusBarHiddenSource?.prefersStatusBarHidden ?? false }
    override var preferredStatusBarUpdateAnimation: UIStatusBarAnimation { statusBarHiddenSource?.preferredStatusBarUpdateAnimation ?? .fade }
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        currentHost?.supportedInterfaceOrientations ?? super.supportedInterfaceOrientations
    }
    override var shouldAutorotate: Bool { currentHost?.shouldAutorotate ?? true }
    override var prefersHomeIndicatorAutoHidden: Bool {
        Self.resolve(currentHost) { $0.childForHomeIndicatorAutoHidden }?.prefersHomeIndicatorAutoHidden ?? false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        delegate?.containerDidAppear()
    }

    var isBanner: Bool { position == .bannerTop || position == .bannerBottom }
    var blocksApp: Bool { !isBanner }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        backdrop.translatesAutoresizingMaskIntoConstraints = false
        backdrop.backgroundColor = backdropColor()
        backdrop.isUserInteractionEnabled = !isBanner
        // Nothing is seen, tappable or read out until the page has rendered (item 70).
        backdrop.alpha = 0
        view.accessibilityElementsHidden = true
        view.addSubview(backdrop)
        pin(backdrop, to: view)
        if !isBanner {
            backdrop.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(backdropTapped)))
        }

        card.translatesAutoresizingMaskIntoConstraints = false
        card.backgroundColor = .clear
        card.alpha = 0 // laid out at full size, invisible, until `rendered` (item 48)
        view.addSubview(card)
        layoutCard()

        if isBanner {
            let swipe = UISwipeGestureRecognizer(target: self, action: #selector(swiped))
            swipe.direction = position == .bannerTop ? .up : .down
            card.addGestureRecognizer(swipe)
        }

        let center = NotificationCenter.default
        keyboardObservers = [UIResponder.keyboardWillChangeFrameNotification, UIResponder.keyboardWillHideNotification].map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let frame = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue
                let hiding = note.name == UIResponder.keyboardWillHideNotification
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.keyboardFrame = hiding ? nil : frame
                    self.delegate?.containerEnvironmentChanged()
                }
            }
        }
    }

    /// The message is gone: stop listening.
    func detach() {
        keyboardObservers.forEach(NotificationCenter.default.removeObserver)
        keyboardObservers.removeAll()
    }

    /// The page rendered and the message is about to appear: it becomes readable, and a
    /// blocking one keeps VoiceOver inside it (items 57, 70).
    func prepareReveal() {
        view.accessibilityElementsHidden = false
        setAccessibilityModal(blocksApp)
        setNeedsStatusBarAppearanceUpdate()
    }

    /// Off while a Safari view is presented over the message, so VoiceOver can reach it (item 82).
    func setAccessibilityModal(_ modal: Bool) {
        view.accessibilityViewIsModal = modal
        card.accessibilityViewIsModal = modal
    }

    private func backdropColor() -> UIColor {
        if let c = message.style.overlayColor {
            return UIColor(red: c.red, green: c.green, blue: c.blue, alpha: c.alpha)
        }
        return position == .modal ? Self.defaultDim : .clear
    }

    private func layoutCard() {
        let safe = view.safeAreaLayoutGuide
        guard let g = IamCardGeometry.of(position) else {
            pin(card, to: view) // full screen: edge to edge; the page gets the safe area
            return
        }
        let width = card.widthAnchor.constraint(equalTo: safe.widthAnchor, constant: -2 * g.margin)
        width.priority = .defaultHigh
        let height = card.heightAnchor.constraint(equalTo: safe.heightAnchor, multiplier: g.maxHeightFraction)
        height.priority = .defaultHigh
        heightConstraint = height
        var constraints = [
            card.centerXAnchor.constraint(equalTo: safe.centerXAnchor),
            width,
            card.widthAnchor.constraint(lessThanOrEqualToConstant: g.maxWidth),
            card.heightAnchor.constraint(lessThanOrEqualTo: safe.heightAnchor, multiplier: g.maxHeightFraction),
            height,
        ]
        switch position {
        case .bannerTop:
            constraints.append(card.topAnchor.constraint(equalTo: safe.topAnchor, constant: g.margin))
        case .bannerBottom:
            // Above the keyboard when it is up (item 57).
            constraints.append(card.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor, constant: -g.margin))
            let notBelowSafe = card.bottomAnchor.constraint(lessThanOrEqualTo: safe.bottomAnchor, constant: -g.margin)
            constraints.append(notBelowSafe)
        default:
            constraints.append(card.centerYAnchor.constraint(equalTo: safe.centerYAnchor))
        }
        NSLayoutConstraint.activate(constraints)
    }

    func attach(_ webView: WKWebView) {
        webView.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(webView)
        pin(webView, to: card)
        view.layoutIfNeeded()
    }

    /// The page's height in points; clamped to the layout maximum by the constraints.
    func setContentHeight(_ height: Int, animated: Bool) {
        guard let heightConstraint else { return }
        contentHeight = CGFloat(height)
        heightConstraint.isActive = false
        let next = card.heightAnchor.constraint(equalToConstant: CGFloat(height))
        next.priority = .defaultHigh
        next.isActive = true
        self.heightConstraint = next
        if animated && !UIAccessibility.isReduceMotionEnabled {
            UIView.animate(withDuration: Double(Self.resizeMs) / 1000) { self.view.layoutIfNeeded() }
        } else {
            view.layoutIfNeeded()
        }
    }

    // MARK: Animations (item 56)

    private var duration: (enter: Double, exit: Double) {
        if message.style.animation == .none { return (0, 0) }
        if UIAccessibility.isReduceMotionEnabled { return (Double(Self.reducedMotionMs) / 1000, Double(Self.reducedMotionMs) / 1000) }
        return (Double(Self.enterMs) / 1000, Double(Self.exitMs) / 1000)
    }

    private var fadeOnly: Bool { UIAccessibility.isReduceMotionEnabled || message.style.animation == .fade }

    private func hiddenTransform() -> CGAffineTransform {
        if fadeOnly { return .identity }
        view.layoutIfNeeded()
        switch position {
        case .bannerTop: return CGAffineTransform(translationX: 0, y: -(card.frame.maxY + 8))
        case .bannerBottom: return CGAffineTransform(translationX: 0, y: view.bounds.height - card.frame.minY + 8)
        case .fullScreen: return CGAffineTransform(translationX: 0, y: view.bounds.height)
        default: return CGAffineTransform(scaleX: Self.modalStartScale, y: Self.modalStartScale)
        }
    }

    func animateIn(completion: @escaping () -> Void) {
        backdrop.alpha = 0
        card.transform = hiddenTransform()
        let fades = fadeOnly || position == .modal
        card.alpha = fades ? 0 : 1
        UIView.animate(withDuration: duration.enter, delay: 0, options: [.curveEaseOut, .allowUserInteraction], animations: {
            self.backdrop.alpha = 1
            self.card.transform = .identity
            self.card.alpha = 1
        }, completion: { _ in
            completion()
            self.moveScreenReaderIn()
        })
    }

    /// The app is hidden from VoiceOver under a blocking message, so VoiceOver is brought here. A
    /// banner is only announced and leaves it where the user is (as Android).
    private func moveScreenReaderIn() {
        guard view.window != nil else { return }
        guard blocksApp else { return UIAccessibility.post(notification: .announcement, argument: "In-app message") }
        UIAccessibility.post(notification: .screenChanged, argument: card)
        if UIAccessibility.isVoiceOverRunning { delegate?.containerScreenReaderEntered() }
    }

    func animateOut(completion: @escaping () -> Void) {
        let target = hiddenTransform()
        let fades = fadeOnly || position == .modal
        UIView.animate(withDuration: duration.exit, delay: 0, options: [.curveEaseIn], animations: {
            self.backdrop.alpha = 0
            self.card.transform = target
            if fades { self.card.alpha = 0 }
        }, completion: { _ in completion() })
    }

    // MARK: Gestures (item 55)

    @objc private func backdropTapped() {
        guard message.style.dismissible, message.style.dismissOnOutsideClick else { return }
        delegate?.containerRequestedDismiss(.backdrop)
    }

    @objc private func swiped() {
        guard message.style.dismissible else { return }
        delegate?.containerRequestedDismiss(.swipe)
    }

    override func accessibilityPerformEscape() -> Bool {
        guard message.style.dismissible else { return false }
        delegate?.containerRequestedDismiss(.backButton)
        return true
    }

    // MARK: Environment (item 51)

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if view.bounds.size != lastEnvironmentSize {
            lastEnvironmentSize = view.bounds.size
            delegate?.containerEnvironmentChanged()
        }
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        delegate?.containerEnvironmentChanged()
    }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        if previous?.userInterfaceStyle != traitCollection.userInterfaceStyle { delegate?.containerThemeChanged() }
    }

    var theme: String { traitCollection.userInterfaceStyle == .dark ? "dark" : "light" }

    func environment() -> IamRenderEnvironment {
        var env = IamRenderEnvironment()
        let size = position == .fullScreen ? view.bounds.size : card.bounds.size
        env.viewportWidth = Int(size.width.rounded())
        env.viewportHeight = Int((position == .fullScreen ? size.height : view.safeAreaLayoutGuide.layoutFrame.height).rounded())
        if position == .fullScreen {
            let i = view.safeAreaInsets
            env.safeTop = Int(i.top.rounded()); env.safeRight = Int(i.right.rounded())
            env.safeBottom = Int(i.bottom.rounded()); env.safeLeft = Int(i.left.rounded())
        }
        // The keyboard counts as bottom inset where it covers the page: max(safe area, keyboard),
        // as Android does with the IME (item 77).
        let covered = keyboardOverlap()
        env.safeBottom = max(env.safeBottom, Int(covered.rounded()))
        env.fontScale = Double(UIFontMetrics.default.scaledValue(for: 17) / 17)
        env.reduceMotion = UIAccessibility.isReduceMotionEnabled
        env.theme = theme
        env.dir = UIApplication.shared.userInterfaceLayoutDirection == .rightToLeft ? "rtl" : "ltr"
        return env
    }

    /// Points of the page (the card; the whole view for full screen) under the keyboard.
    private func keyboardOverlap() -> CGFloat {
        guard let keyboardFrame, let window = view.window else { return 0 }
        let keyboard = window.convert(keyboardFrame, from: window.screen.coordinateSpace)
        let page = (position == .fullScreen ? view : card).convert(position == .fullScreen ? view.bounds : card.bounds, to: window)
        return max(0, page.maxY - keyboard.minY)
    }

    private func pin(_ v: UIView, to other: UIView) {
        NSLayoutConstraint.activate([
            v.topAnchor.constraint(equalTo: other.topAnchor),
            v.bottomAnchor.constraint(equalTo: other.bottomAnchor),
            v.leadingAnchor.constraint(equalTo: other.leadingAnchor),
            v.trailingAnchor.constraint(equalTo: other.trailingAnchor),
        ])
    }
}

// MARK: - Presenter

/// Shows one message (master §8.6, §8.8): its own window, the HTML renderer, the action
/// executor and the auto-dismiss timer. The window is attached at full size and invisible; the
/// card appears only after `rendered`, once the page is drawn, and the app's `willDisplay`.
@MainActor
final class IamPresenter: NSObject, IamDisplay, IamRenderListener, IamActionHost, IamContainerDelegate {

    private let message: IamMessage
    /// Strong: the engine's relay lives only as long as this display needs it (item 68).
    private let listener: IamPresenterListener
    private let language: String
    private let effectsFactory: (IamPresenter) -> IamActionEffects

    private var window: IamPassthroughWindow?
    private weak var previousKeyWindow: UIWindow?
    private var container: IamContainerViewController?
    private var renderer: IamHtmlRenderer?
    private var executor: IamActionExecutor?

    private enum Phase { case idle, loading, showing, dismissing, gone }
    private var phase = Phase.idle
    private var displayed = false
    /// Pages opened after `rendered` but before the reveal, reported once the message is displayed.
    private var earlyPageViews: [String] = []

    // Auto-dismiss (item 58).
    private var autoTimer: Timer?
    private var autoRemaining: TimeInterval?
    private var autoStartedAt: Date?
    private var autoPausedForBackground = false
    private var autoPausedForVoiceOver = false
    /// A Safari view is up over the message (item 82).
    private var overlayUp = false

    private var observers: [NSObjectProtocol] = []

    init(message: IamMessage, listener: IamPresenterListener, language: String,
         effectsFactory: @escaping (IamPresenter) -> IamActionEffects) {
        self.message = message
        self.listener = listener
        self.language = language
        self.effectsFactory = effectsFactory
    }

    /// The window while the message is up and not closing (an IN_APP url opens above it).
    var activeWindow: UIWindow? { phase == .showing ? window : nil }

    @discardableResult
    func show() -> Bool {
        guard phase == .idle else { return false }
        guard let scene = IamWindows.activeScene() else {
            // Not a render failure: the engine puts it back and waits for a window (item 85).
            phase = .gone
            return false
        }
        phase = .loading
        let container = IamContainerViewController(message: message, host: IamWindows.topViewController())
        container.delegate = self
        self.container = container

        let window = IamPassthroughWindow(windowScene: scene)
        window.windowLevel = UIWindow.Level(rawValue: UIWindow.Level.alert.rawValue - 1)
        window.backgroundColor = .clear
        window.passesThroughOutsideCard = container.isBanner
        window.rootViewController = container
        // Attached so WebKit lays the page out at full size, but touches go to the app until
        // the page has rendered (item 70).
        window.isUserInteractionEnabled = false
        window.isHidden = false
        self.window = window
        container.view.layoutIfNeeded()

        executor = IamActionExecutor(message: message, host: self, effects: effectsFactory(self))
        let renderer = IamHtmlRenderer(listener: self)
        self.renderer = renderer
        let webView = renderer.render(html: message.html, env: container.environment(), language: language,
                                      position: container.position.rawValue, isPreview: message.isPreview)
        container.attach(webView)
        observe()
        return true
    }

    func dismiss(_ reason: InAppDismissReason) {
        switch phase {
        case .idle, .gone, .dismissing: return
        case .loading:
            // Never seen: no animation. willDismiss reaches an app that was told willDisplay.
            phase = .dismissing
            listener.onWillDismiss(message, reason: reason)
            teardown(reason)
        case .showing:
            phase = .dismissing
            stopAutoDismiss()
            // A Safari view opened over the message closes with it; it can't outlive the window.
            closeOverlay(animated: true)
            listener.onWillDismiss(message, reason: reason)
            renderer?.setVisible(false)
            container?.animateOut { [weak self] in self?.teardown(reason) }
        }
    }

    private func teardown(_ reason: InAppDismissReason) {
        guard phase != .gone else { return }
        phase = .gone
        stopAutoDismiss()
        closeOverlay(animated: false)
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        renderer?.dismiss()
        renderer = nil
        executor = nil
        let wasKey = window?.isKeyWindow ?? false
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
        container?.detach()
        container = nil
        if wasKey { previousKeyWindow?.makeKey() }
        listener.onDismissed(message, reason: reason, wasDisplayed: displayed)
    }

    // MARK: IamRenderListener

    func onRendered(height: Int, pageId: String?) {
        guard phase == .loading, let container else { return }
        container.setContentHeight(height, animated: false)
        // The card must have something to show before it animates in: revealed at once, the
        // backdrop faded in alone and the card popped in after it.
        renderer?.afterPaint { [weak self] in self?.reveal(pageId: pageId) }
    }

    private func reveal(pageId: String?) {
        // Closed or failed while the page was being drawn.
        guard phase == .loading, let container, let window else { return }
        guard listener.onWillDisplay(message) else {
            // Only a real preventDefault skips it for the session: if willDisplay also dismissed
            // it (paused, consent), that dismiss already ended it (item 81).
            guard phase == .loading else { return }
            listener.onPrevented(message)
            return teardown(.system)
        }
        // The app's willDisplay may have paused IAM or withdrawn consent, which dismisses this
        // display: then it was never seen and must not be counted (item 81).
        guard phase == .loading, self.window === window else { return }
        phase = .showing
        window.isUserInteractionEnabled = true
        container.prepareReveal()
        if container.blocksApp {
            previousKeyWindow = window.windowScene?.windows.first { $0.isKeyWindow }
            window.makeKey()
        }
        renderer?.updateInsets(container.environment())
        // Counted at reveal, before any tap or page view can be reported (item 76).
        displayed = true
        listener.onDisplayed(message, timeToVisibleMs: renderer?.timeToVisibleMs)
        // didDisplay may dismiss it straight away: no page view and no in-animation then.
        guard phase == .showing else { return }
        // The first page is the one `rendered` names; no guessing (item 78).
        if let pageId { listener.onPageView(message, pageId: pageId) }
        let early = earlyPageViews
        earlyPageViews = []
        early.forEach { listener.onPageView(message, pageId: $0) }
        container.animateIn { [weak self] in
            guard let self, self.phase == .showing else { return }
            self.startAutoDismiss()
        }
    }

    func onResize(height: Int) {
        guard phase == .showing || phase == .loading else { return }
        container?.setContentHeight(height, animated: phase == .showing)
    }

    func onAction(actionId: String, pageId: String?) {
        guard phase == .showing else { return }
        executor?.onAction(actionId, pageId: pageId)
    }

    func onPageView(pageId: String) {
        if phase == .loading { return earlyPageViews.append(pageId) }
        guard phase == .showing else { return }
        listener.onPageView(message, pageId: pageId)
    }

    func onEscapeRequested() {
        _ = container?.accessibilityPerformEscape()
    }

    func onCloseRequested() {
        dismiss(.closeButton)
    }

    func onRenderFailed(_ failure: IamRenderFailure, detail: String) {
        guard phase != .gone else { return }
        listener.onError(message, code: failure.errorCode, detail: "render failed (\(failure.rawValue)): \(detail)")
        if phase == .loading || phase == .showing {
            phase = .dismissing
            listener.onWillDismiss(message, reason: .system)
        }
        teardown(.system)
    }

    // MARK: IamActionHost

    var isBusy: Bool { phase != .showing }
    func startDismiss(_ reason: InAppDismissReason) { dismiss(reason) }
    func goToPage(_ pageId: String) { renderer?.goToPage(pageId) }
    func nextPage() { renderer?.nextPage() }
    func recordClick(_ result: InAppClickResult) { listener.onClickRecorded(message, result) }
    func notifyClick(_ result: InAppClickResult) { listener.onClick(message, result) }
    func reportError(_ code: PushError.Code, _ text: String) { listener.onError(message, code: code, detail: text) }

    // MARK: IamContainerDelegate

    func containerRequestedDismiss(_ reason: InAppDismissReason) {
        guard phase == .showing else { return }
        dismiss(reason)
    }

    /// Backstop for item 82: if Safari went without its delegate saying so, the overlay is down
    /// once nothing is presented on the container any more.
    func containerDidAppear() {
        if overlayUp && container?.presentedViewController == nil { overlayChanged(isUp: false) }
    }

    func containerScreenReaderEntered() {
        guard phase == .showing else { return }
        renderer?.focusTitle()
    }

    func containerEnvironmentChanged() {
        guard let container, phase == .showing || phase == .loading else { return }
        renderer?.updateInsets(container.environment())
    }

    func containerThemeChanged() {
        guard let container else { return }
        renderer?.setTheme(container.theme)
    }

    // MARK: Auto-dismiss

    private func startAutoDismiss() {
        guard let seconds = message.style.autoDismissSeconds, autoRemaining == nil else { return }
        autoRemaining = TimeInterval(seconds)
        resumeAutoDismiss()
    }

    private func resumeAutoDismiss() {
        guard let remaining = autoRemaining, autoTimer == nil, phase == .showing,
              !autoPausedForBackground, !autoPausedForVoiceOver, !overlayStillUp else { return }
        autoStartedAt = Date()
        autoTimer = Timer.scheduledTimer(withTimeInterval: max(0, remaining), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.autoTimer = nil
                self?.dismiss(.auto)
            }
        }
    }

    /// A Safari view opened over the message (true) or went away (false). While it is up the
    /// auto-dismiss timer holds and VoiceOver may leave the message for it (item 82).
    func overlayChanged(isUp: Bool) {
        guard phase == .showing, overlayUp != isUp else { overlayUp = isUp; return }
        overlayUp = isUp
        container?.setAccessibilityModal(isUp ? false : (container?.blocksApp ?? false))
        if isUp { pauseAutoDismiss() } else { resumeAutoDismiss() }
    }

    /// Also checked when the timer would resume: a Safari view that went without telling us
    /// must not hold auto-dismiss forever.
    private var overlayStillUp: Bool {
        if overlayUp && container?.presentedViewController == nil { overlayUp = false }
        return overlayUp
    }

    private func closeOverlay(animated: Bool) {
        guard overlayUp || container?.presentedViewController != nil else { return }
        overlayUp = false
        container?.presentedViewController?.dismiss(animated: animated)
    }

    private func pauseAutoDismiss() {
        guard let timer = autoTimer else { return }
        timer.invalidate()
        autoTimer = nil
        if let started = autoStartedAt, let remaining = autoRemaining {
            autoRemaining = max(0, remaining - Date().timeIntervalSince(started))
        }
        autoStartedAt = nil
    }

    private func stopAutoDismiss() {
        autoTimer?.invalidate()
        autoTimer = nil
    }

    private func observe() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.renderer?.setVisible(false)
                self.autoPausedForBackground = true
                self.pauseAutoDismiss()
            }
        })
        observers.append(center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.renderer?.setVisible(true)
                // Only a timer that was paused resumes: never a second one.
                if self.autoPausedForBackground {
                    self.autoPausedForBackground = false
                    self.resumeAutoDismiss()
                }
            }
        })
        // Keyboard moves change what the page can use (item 51).
        observers.append(center.addObserver(forName: UIResponder.keyboardDidChangeFrameNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.containerEnvironmentChanged() }
        })
        observers.append(center.addObserver(forName: UIAccessibility.elementFocusedNotification, object: nil, queue: .main) { [weak self] note in
            nonisolated(unsafe) let focused = note.userInfo?[UIAccessibility.focusedElementUserInfoKey]
            MainActor.assumeIsolated {
                guard let self, let card = self.container?.card else { return }
                let inside = Self.isElement(focused, inside: card)
                if inside && !self.autoPausedForVoiceOver {
                    self.autoPausedForVoiceOver = true
                    self.pauseAutoDismiss()
                } else if !inside && self.autoPausedForVoiceOver {
                    self.autoPausedForVoiceOver = false
                    self.resumeAutoDismiss()
                }
            }
        })
    }

    private static func isElement(_ element: Any?, inside view: UIView) -> Bool {
        var current: Any? = element
        for _ in 0..<32 {
            if let uiView = current as? UIView { return uiView.isDescendant(of: view) }
            if let accessibilityElement = current as? UIAccessibilityElement { current = accessibilityElement.accessibilityContainer; continue }
            if let nsObject = current as? NSObject, nsObject.responds(to: NSSelectorFromString("accessibilityContainer")) {
                current = nsObject.value(forKey: "accessibilityContainer")
                continue
            }
            return false
        }
        return false
    }
}

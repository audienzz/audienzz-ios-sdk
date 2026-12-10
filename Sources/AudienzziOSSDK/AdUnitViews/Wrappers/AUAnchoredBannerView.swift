import UIKit
import GoogleMobileAds

/// A remote-config banner pinned to the bottom (or top) safe-area edge of a screen — an
/// "anchor ad". Google's SDK only picks the anchored size; placing the view is up to the app,
/// so this wrapper does it for the publisher.
///
/// While the banner shows, the host's `additionalSafeAreaInsets` grow by the banner height so
/// content laid out against the safe area is not covered. Prebid (e.g. 320x50) and Google
/// (e.g. 402x126 large anchored) creatives differ in height; the inset follows the creative.
/// The anchor follows the system safe area (home indicator, a tab bar the host sits in, rotation)
/// at any time, so it can be attached as early as `viewDidLoad`.
///
/// A small tab with a chevron sits OUTSIDE the ad area (above a bottom anchor) and collapses /
/// expands the banner for every demand source. Google's own collapse chevron only exists for
/// collapsible Google creatives, so with `collapsible` on, a `.collapse` tab is not shown.
/// `collapsibleMaxPerSession` / `collapsibleMinIntervalSeconds` cap how often the expanded
/// overlay may open; a capped load is a normal anchor (with our `.collapse` tab, if set).
/// Collapsed: banner hidden, refresh paused, inset = tab only.
///
/// Until the first ad arrives the slot is reserved; if that first request fails (no fill), the
/// bar, tab and inset go away and the empty slot lets touches through, so a later refresh can
/// still fill it.
///
/// Banners are page-scoped: `pageImpression` releases the previous page's banners, so attach the
/// anchor per screen, after that screen's `pageImpression`.
///
/// ```swift
/// let anchor = AUAnchoredBannerView(adConfigId: "611")   // config with type ANCHORED
/// anchor.attach(to: self)                                // e.g. in viewDidAppear
/// // anchor.detach()                                     // when the screen goes away
/// ```
///
/// Optional show conditions (`showAfterScrollPoints`, `showAfterSeconds`) and `closeDuration`
/// need no publisher code either.
///
/// The backend `anchorConfig` block does not exist yet; until it does, everything is set on the
/// view. Accessibility labels are English only.
@objc public final class AUAnchoredBannerView: UIView {

    @objc(AUAnchoredBannerPosition) public enum Position: Int { case bottom, top }

    /// Colors of the bar, hairline and tab. `nil` = backend `anchorConfig.colors`, else SDK default
    /// (system colors, which already follow light/dark). Light/dark is read from the host's trait
    /// collection, so an app that forces light mode (`overrideUserInterfaceStyle`) keeps a light
    /// anchor.
    @objc(AUAnchoredBannerAppearance) public final class Appearance: NSObject {
        @objc public var backgroundColor: UIColor?
        @objc public var hairlineColor: UIColor?
        @objc public var tabBackgroundColor: UIColor?
        @objc public var tabIconColor: UIColor?
        @objc public override init() { super.init() }

        /// One color for light and one for dark mode, e.g. from backend hex values
        /// (`"#F2F2F7"`, `"#1C1C1E"`, alpha as `#RRGGBBAA`). A missing dark value reuses light.
        @objc public static func dynamic(light: String?, dark: String?) -> UIColor? {
            guard let l = UIColor(auHex: light) else { return UIColor(auHex: dark) }
            let d = UIColor(auHex: dark) ?? l
            return UIColor { $0.userInterfaceStyle == .dark ? d : l }
        }
    }

    /// App-set colors; they win over the backend's. Call `applyAppearance()` after changing them
    /// on an attached anchor.
    @objc public var appearance = Appearance()
    /// Colors from the backend `anchorConfig`, refreshed on every attach.
    private var remoteAppearance = Appearance()

    @objc public let adConfigId: String
    @objc public var position: Position = .bottom { didSet { positionSetByApp = true } }
    private var positionSetByApp = false
    /// Ask Google for a collapsible banner (opens expanded over the content, then collapses to
    /// the anchored size). Only Google demand can expand; others serve as a normal anchor.
    @objc public var collapsible = false { didSet { collapsibleSetByApp = true } }
    private var collapsibleSetByApp = false
    /// Frequency cap for the expanded state of `collapsible`: at most this many expanded Google
    /// collapsible ads per ad config and app session. Once reached, the anchor asks for a normal
    /// (non-collapsible) anchored banner. `0` = no cap. `nil` on the backend = no cap.
    @objc public var collapsibleMaxPerSession = 0 { didSet { maxPerSessionSetByApp = true } }
    private var maxPerSessionSetByApp = false
    /// Minimum time between two expanded collapsible ads of this ad config, in seconds. Until it
    /// has passed, the anchor asks for a normal anchored banner. `0` = no minimum.
    @objc public var collapsibleMinIntervalSeconds = 0 { didSet { minIntervalSetByApp = true } }
    private var minIntervalSetByApp = false
    /// `true` while the current load asks Google for a collapsible banner (`collapsible` on and the
    /// frequency cap allows it).
    @objc public private(set) var requestsCollapsible = false
    /// The current load asked for a collapsible banner and no collapsible ad has filled it yet;
    /// the first one that does counts against the cap.
    private var collapsibleExpansionPending = false
    /// How a filled banner says it is collapsible (seam for tests).
    internal var isCollapsibleFill: (BannerView) -> Bool = { $0.isCollapsible }
    /// User control on the anchor. Set before `attach(to:)`.
    /// - none: no control, the banner stays.
    /// - collapse: chevron tab, collapses/expands (refresh pauses while collapsed). Not shown
    ///   when `collapsible` is on, since Google's chevron would sit next to ours.
    /// - close: × tab, removes the banner and keeps it hidden for this ad config for the rest of
    ///   the app session (re-attaching does nothing).
    @objc(AUAnchoredBannerControlStyle) public enum ControlStyle: Int { case none, collapse, close }
    @objc public var controlStyle: ControlStyle = .collapse { didSet { controlSetByApp = true } }
    private var controlSetByApp = false
    /// Kept for the first prototype API: `false` == `.none`.
    @objc public var showsCollapseTab: Bool {
        get { controlStyle != .none }
        set { controlStyle = newValue ? .collapse : .none }
    }
    @objc public private(set) var isCollapsed = false
    /// `true` while the first request of this attach came back empty (bar, tab and inset hidden).
    @objc public private(set) var isEmpty = false
    /// Called after the user closed the anchor (`.close` style).
    @objc public var onClose: (() -> Void)?
    /// Ad configs the user closed in this app session.
    private static var closedAdConfigIds = Set<String>()
    private static let closedUntilKeyPrefix = "au_anchor_closed_until_"
    /// Forgets every close (session and persisted durations).
    @objc public static func resetClosedForSession() {
        closedAdConfigIds.removeAll()
        let defaults = UserDefaults.standard
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(closedUntilKeyPrefix) {
            defaults.removeObject(forKey: key)
        }
    }
    /// `true` while a close by the user still applies (see `closeDuration`).
    @objc public var isClosedForSession: Bool {
        if Self.closedAdConfigIds.contains(adConfigId) { return true }
        if let until = UserDefaults.standard.object(forKey: Self.closedUntilKeyPrefix + adConfigId) as? Date {
            return until > Date()
        }
        return false
    }

    /// How long a close (× tab) lasts:
    /// - session: until the app restarts (default)
    /// - page: until the anchor is attached again (next screen)
    /// - timed: `closeDurationSeconds`, survives app restarts
    @objc(AUAnchoredBannerCloseDuration) public enum CloseDuration: Int { case session, page, timed }
    @objc public var closeDuration: CloseDuration = .session { didSet { closeDurationSetByApp = true } }
    /// Seconds for `.timed`.
    @objc public var closeDurationSeconds: TimeInterval = 0
    private var closeDurationSetByApp = false

    /// Show only after the user scrolled this many points (0 = no scroll condition). The scroll
    /// view is found in the host's hierarchy; without one, the condition is skipped.
    @objc public var showAfterScrollPoints: CGFloat = 0 { didSet { scrollTriggerSetByApp = true } }
    private var scrollTriggerSetByApp = false
    /// Show only after this many seconds (0 = no delay). With both set, the first one wins.
    @objc public var showAfterSeconds: TimeInterval = 0 { didSet { delayTriggerSetByApp = true } }
    private var delayTriggerSetByApp = false
    /// Scroll view watched for `showAfterScrollPoints`; found automatically when `nil`.
    @objc public weak var triggerScrollView: UIScrollView?
    private var scrollObservation: NSKeyValueObservation?
    private var triggerGeneration = 0
    /// `true` while the anchor waits for its show condition.
    @objc public private(set) var isWaitingForTrigger = false
    /// Forgets the expanded collapsible ads counted in this app session (all ad configs).
    @objc public static func resetCollapsibleCapForSession() { CollapsibleCap.reset() }
    /// Called after the user collapsed (`true`) or expanded (`false`) the anchor.
    @objc public var onCollapseChanged: ((Bool) -> Void)?
    /// Google banner callbacks, forwarded after the anchor has handled them.
    @objc public weak var delegate: GoogleMobileAds.BannerViewDelegate?

    /// The owner of the inner banner, e.g. to report page impressions or pause refresh. An
    /// `onAdSizeChanged` set on it before `attach(to:)` keeps being called.
    @objc public let banner: AURemoteConfigBannerView

    static let tabHeight: CGFloat = 22
    private static let tabWidth: CGFloat = 44
    /// HIG minimum touch target.
    private static let minTouch: CGFloat = 44

    private weak var host: UIViewController?
    /// The config is known and the banner was asked to load (attach may have to wait for it).
    private var started = false
    private var hasFill = false
    private var configObserver: NSObjectProtocol?
    private var publisherSizeHandler: ((CGSize) -> Void)?
    private var loadedWidth: CGFloat = 0
    private lazy var events = Events(owner: self)

    private let adContainer = UIView()
    /// Bar background from the banner edge to the screen edge (behind the home indicator), with a
    /// hairline, so the anchor reads as docked like a tab bar. Creatives shorter than the slot
    /// sit centered on it.
    private let backdrop = UIView()
    private let hairline = UIView()
    private let tab = TabButton(type: .system)
    private var appliedInset: CGFloat = 0
    private var adHeight: CGFloat = 0
    private var heightConstraint: NSLayoutConstraint!
    /// Pins the anchor to the host's safe-area edge; its constant cancels our own inset, so the
    /// anchor sits on the system edge whatever the system inset is.
    private var edgeConstraint: NSLayoutConstraint?
    /// Everything that depends on host and position; rebuilt per attach.
    private var attachConstraints: [NSLayoutConstraint] = []

    @objc public init(adConfigId: String) {
        self.adConfigId = adConfigId
        self.banner = AURemoteConfigBannerView(adConfigId: adConfigId)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        clipsToBounds = false
        backdrop.translatesAutoresizingMaskIntoConstraints = false
        hairline.translatesAutoresizingMaskIntoConstraints = false
        adContainer.translatesAutoresizingMaskIntoConstraints = false
        adContainer.clipsToBounds = true
        tab.translatesAutoresizingMaskIntoConstraints = false
        addSubview(backdrop)
        addSubview(adContainer)
        addSubview(hairline)
        addSubview(tab)

        tab.layer.cornerRadius = 8
        tab.layer.shadowColor = UIColor.black.cgColor
        tab.layer.shadowOpacity = 0.15
        tab.layer.shadowRadius = 2
        // Added once: an action per attach made one tap toggle several times.
        tab.addAction(UIAction { [weak self] _ in self?.tabTapped() }, for: .touchUpInside)

        let height = heightAnchor.constraint(equalToConstant: 0)
        heightConstraint = height
        NSLayoutConstraint.activate([
            height,
            adContainer.topAnchor.constraint(equalTo: topAnchor),
            adContainer.bottomAnchor.constraint(equalTo: bottomAnchor),
            backdrop.leadingAnchor.constraint(equalTo: leadingAnchor),
            backdrop.trailingAnchor.constraint(equalTo: trailingAnchor),
            hairline.leadingAnchor.constraint(equalTo: leadingAnchor),
            hairline.trailingAnchor.constraint(equalTo: trailingAnchor),
            hairline.heightAnchor.constraint(equalToConstant: 1 / UIScreen.main.scale),
            tab.widthAnchor.constraint(equalToConstant: Self.tabWidth),
            tab.heightAnchor.constraint(equalToConstant: Self.tabHeight),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // The tab hangs outside our bounds; let it (and its enlarged touch area) receive touches.
    public override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        if !tab.isHidden, tab.frame.inset(by: tab.touchOutsets.negated).contains(point) { return true }
        return super.point(inside: point, with: event)
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        // Rotation / split view: the anchored size depends on the width, so load for the new one.
        let width = adContainer.bounds.width
        guard started, loadedWidth > 0, width > 0, abs(width - loadedWidth) > 0.5 else { return }
        loadedWidth = width
        DispatchQueue.main.async { [weak self] in self?.reloadForCurrentWidth() }
    }

    /// Adds the anchor to `host.view`, pinned to the safe-area edge, and loads the ad. If the
    /// remote config has not arrived yet, nothing shows until it does.
    @MainActor
    @objc public func attach(to host: UIViewController) {
        detach()
        guard !isClosedForSession else { return }
        self.host = host
        isCollapsed = false
        isEmpty = false
        hasFill = false
        if AudienzzRemoteConfig.shared.remoteConfig(for: adConfigId) != nil {
            start()
        } else {
            AULogEvent.logDebug("[AUAnchoredBannerView] \(adConfigId): no config yet, waiting")
            configObserver = NotificationCenter.default.addObserver(
                forName: .auAdUnitConfigsDidChange, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.host != nil, !self.started,
                          AudienzzRemoteConfig.shared.remoteConfig(for: self.adConfigId) != nil else { return }
                    self.start()
                }
            }
        }
    }

    /// Removes the anchor, destroys the banner and gives the host its safe area back.
    @MainActor
    @objc public func detach() {
        removeConfigObserver()
        cancelTrigger()
        if started {
            banner.destroy()
            banner.onAdSizeChanged = publisherSizeHandler
            publisherSizeHandler = nil
        }
        started = false
        loadedWidth = 0
        NSLayoutConstraint.deactivate(attachConstraints)
        attachConstraints = []
        edgeConstraint = nil
        heightConstraint.constant = 0
        setInset(0)
        removeFromSuperview()
        host = nil
    }

    /// Collapse or expand programmatically (the tab calls this too).
    @MainActor
    @objc public func setCollapsed(_ collapsed: Bool, animated: Bool = true) {
        guard collapsed != isCollapsed else { return }
        isCollapsed = collapsed
        if collapsed { banner.pauseSmartRefresh() } else { banner.resumeSmartRefresh() }
        let changes = { [self] in
            relayout()
            superview?.layoutIfNeeded()
        }
        if collapsed {
            if animated {
                UIView.animate(withDuration: 0.25, animations: changes) { _ in
                    if self.isCollapsed { self.adContainer.isHidden = true }
                }
            } else {
                changes()
                adContainer.isHidden = true
            }
        } else {
            adContainer.isHidden = false
            animated ? UIView.animate(withDuration: 0.25, animations: changes) : changes()
        }
        updateTab()
        onCollapseChanged?(collapsed)
    }

    /// Re-applies the colors to an attached anchor.
    @MainActor
    @objc public func applyAppearance() {
        let background = appearance.backgroundColor ?? remoteAppearance.backgroundColor
        backdrop.backgroundColor = background ?? .secondarySystemBackground
        hairline.backgroundColor = appearance.hairlineColor ?? remoteAppearance.hairlineColor ?? .separator
        tab.backgroundColor = appearance.tabBackgroundColor ?? remoteAppearance.tabBackgroundColor
            ?? background ?? .secondarySystemBackground
        tab.tintColor = appearance.tabIconColor ?? remoteAppearance.tabIconColor ?? .label
    }

    /// Closes the anchor for the rest of the session (the × tab calls this).
    @MainActor
    @objc public func close() {
        guard host != nil else { return }
        switch closeDuration {
        case .session: Self.closedAdConfigIds.insert(adConfigId)
        case .page: break
        case .timed:
            UserDefaults.standard.set(Date().addingTimeInterval(closeDurationSeconds),
                                      forKey: Self.closedUntilKeyPrefix + adConfigId)
        }
        UIView.animate(withDuration: 0.2, animations: { self.alpha = 0 }) { _ in
            self.detach()
            self.alpha = 1
            self.onClose?()
        }
    }

    // MARK: - Private

    /// The control actually shown (see `ControlStyle.collapse`).
    private var effectiveControl: ControlStyle {
        controlStyle == .collapse && requestsCollapsible ? .none : controlStyle
    }

    /// Decides whether the next load asks for a collapsible banner. Runs before every load with a
    /// new `collapsible_request_id` (attach, width change); refreshes keep the decision.
    private func updateCollapsibleRequest() {
        requestsCollapsible = collapsible && CollapsibleCap.allows(
            adConfigId,
            maxPerSession: collapsibleMaxPerSession,
            minIntervalSeconds: collapsibleMinIntervalSeconds)
        collapsibleExpansionPending = requestsCollapsible
        banner.collapsiblePlacement = requestsCollapsible ? (position == .bottom ? "bottom" : "top") : nil
        if collapsible && !requestsCollapsible {
            AULogEvent.logDebug("[AUAnchoredBannerView] \(adConfigId): collapsible capped, normal anchor")
        }
    }

    private func removeConfigObserver() {
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
        configObserver = nil
    }

    /// Runs once the config is known: shows now, or waits for the show condition.
    @MainActor
    private func start() {
        guard let host, host.view != nil else { return }
        removeConfigObserver()
        applyRemoteAnchorConfig()
        if showAfterScrollPoints > 0 || showAfterSeconds > 0 {
            armTrigger(host)
        } else {
            show()
        }
    }

    /// Waits for the first show condition (scroll distance or delay), then shows.
    @MainActor
    private func armTrigger(_ host: UIViewController) {
        cancelTrigger()
        isWaitingForTrigger = true
        let generation = triggerGeneration
        let fire: () -> Void = { [weak self] in
            guard let self, self.triggerGeneration == generation, self.host != nil, !self.started else { return }
            self.cancelTrigger()
            self.show()
        }
        let scrollView = showAfterScrollPoints > 0
            ? (triggerScrollView ?? Self.findScrollView(in: host.view)) : nil
        if let scrollView {
            let start = scrollView.contentOffset.y
            let distance = showAfterScrollPoints
            scrollObservation = scrollView.observe(\.contentOffset, options: [.new]) { view, _ in
                let offset = view.contentOffset.y
                guard abs(offset - start) >= distance else { return }
                DispatchQueue.main.async { fire() }
            }
        }
        if showAfterSeconds > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + showAfterSeconds) { fire() }
        } else if scrollView == nil {
            AULogEvent.logDebug("[AUAnchoredBannerView] \(adConfigId): no scroll view, showing now")
            fire()
        }
    }

    private func cancelTrigger() {
        triggerGeneration += 1
        isWaitingForTrigger = false
        scrollObservation?.invalidate()
        scrollObservation = nil
    }

    /// The largest vertically scrollable view in `root` (breadth-first).
    static func findScrollView(in root: UIView) -> UIScrollView? {
        var queue = [root]
        var best: UIScrollView?
        while !queue.isEmpty {
            let view = queue.removeFirst()
            if let sv = view as? UIScrollView, !sv.isHidden, sv.alpha > 0,
               sv.contentSize.height > sv.bounds.height || sv.alwaysBounceVertical {
                let area = sv.bounds.width * sv.bounds.height
                if area > (best.map { $0.bounds.width * $0.bounds.height } ?? -1) { best = sv }
            }
            queue.append(contentsOf: view.subviews.filter { !($0 is AUAnchoredBannerView) })
        }
        return best
    }

    /// `30m`, `24h`, `7d` (case-insensitive) → seconds; `nil` for anything else. Public for the
    /// bridges, which read the same values.
    public static func parseDuration(_ raw: String) -> TimeInterval? {
        let value = raw.uppercased().trimmingCharacters(in: .whitespaces)
        guard let unit = value.last, let n = Double(value.dropLast()), n > 0 else { return nil }
        switch unit {
        case "M": return n * 60
        case "H": return n * 3600
        case "D": return n * 86400
        default: return nil
        }
    }

    /// Lays the anchor out and loads.
    @MainActor
    private func show() {
        guard let host, let root = host.view else { return }
        started = true
        root.addSubview(self)

        let bottom = position == .bottom
        let guide = root.safeAreaLayoutGuide
        let edge = bottom
            ? bottomAnchor.constraint(equalTo: guide.bottomAnchor, constant: appliedInset)
            : topAnchor.constraint(equalTo: guide.topAnchor, constant: -appliedInset)
        edgeConstraint = edge
        attachConstraints = [
            edge,
            leadingAnchor.constraint(equalTo: root.leadingAnchor),
            trailingAnchor.constraint(equalTo: root.trailingAnchor),
            // The bar spans the screen; the ad and the tab stay inside the horizontal safe area
            // (landscape: rounded corners, camera housing), as Google's adaptive sizing expects.
            adContainer.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
            adContainer.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
            tab.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -12),
            // Backdrop spans the banner plus the system inset down/up to the screen edge.
            bottom ? backdrop.topAnchor.constraint(equalTo: topAnchor)
                   : backdrop.topAnchor.constraint(equalTo: root.topAnchor),
            bottom ? backdrop.bottomAnchor.constraint(equalTo: root.bottomAnchor)
                   : backdrop.bottomAnchor.constraint(equalTo: bottomAnchor),
            bottom ? hairline.topAnchor.constraint(equalTo: topAnchor)
                   : hairline.bottomAnchor.constraint(equalTo: bottomAnchor),
            bottom ? tab.bottomAnchor.constraint(equalTo: topAnchor)
                   : tab.topAnchor.constraint(equalTo: bottomAnchor),
        ]
        NSLayoutConstraint.activate(attachConstraints)

        tab.layer.maskedCorners = bottom
            ? [.layerMinXMinYCorner, .layerMaxXMinYCorner]
            : [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        tab.layer.shadowOffset = CGSize(width: 0, height: bottom ? -1 : 1)
        // Enlarged away from the ad only, so the tab never takes the ad's own taps.
        let extra = Self.minTouch - Self.tabHeight
        tab.touchOutsets = bottom
            ? UIEdgeInsets(top: extra, left: 0, bottom: 0, right: 0)
            : UIEdgeInsets(top: 0, left: 0, bottom: extra, right: 0)
        updateCollapsibleRequest()
        applyAppearance()
        updateTab()
        root.layoutIfNeeded()
        // Reserve the expected anchored height up front: a zero-height slot would never pass the
        // SDK's visibility gate, and the inset should not jump after the first creative.
        adHeight = largeAnchoredAdaptiveBanner(width: adContainer.bounds.width).size.height
        relayout()

        publisherSizeHandler = banner.onAdSizeChanged
        let publisher = publisherSizeHandler
        banner.onAdSizeChanged = { [weak self] size in
            self?.adHeight = size.height
            self?.relayout()
            publisher?(size)
        }
        loadedWidth = adContainer.bounds.width
        banner.load(in: adContainer, rootViewController: host, delegate: events)
    }

    @MainActor
    private func reloadForCurrentWidth() {
        guard started, let host else { return }
        superview?.layoutIfNeeded()
        hasFill = false
        setEmpty(false)
        // The new load gets a new collapsible request id, i.e. it may expand again: ask the cap.
        updateCollapsibleRequest()
        updateTab()
        adHeight = largeAnchoredAdaptiveBanner(width: adContainer.bounds.width).size.height
        relayout()
        // Coalesces when the adaptive size did not change.
        banner.load(in: adContainer, rootViewController: host, delegate: events)
    }

    private func tabTapped() {
        if effectiveControl == .close { close() } else { setCollapsed(!isCollapsed) }
    }

    /// Backend `anchorConfig` for this ad config. Only fills what the app did not set itself.
    private func applyRemoteAnchorConfig() {
        remoteAppearance = Appearance()
        guard let remote = AudienzzRemoteConfig.shared.remoteConfig(for: adConfigId)?.anchorConfig else { return }
        if !positionSetByApp, let p = remote.position?.uppercased() {
            if p == "TOP" { position = .top } else if p == "BOTTOM" { position = .bottom }
            positionSetByApp = false
        }
        if !controlSetByApp, let c = remote.control?.uppercased() {
            switch c {
            case "NONE": controlStyle = .none
            case "COLLAPSE": controlStyle = .collapse
            case "CLOSE": controlStyle = .close
            default: break
            }
            controlSetByApp = false
        }
        if !collapsibleSetByApp, let c = remote.collapsible {
            collapsible = c
            collapsibleSetByApp = false
        }
        if !maxPerSessionSetByApp, let m = remote.collapsibleMaxPerSession {
            collapsibleMaxPerSession = max(0, m)
            maxPerSessionSetByApp = false
        }
        if !minIntervalSetByApp, let m = remote.collapsibleMinIntervalSeconds {
            collapsibleMinIntervalSeconds = max(0, m)
            minIntervalSetByApp = false
        }
        if !closeDurationSetByApp, let raw = remote.closeDuration?.uppercased() {
            if raw == "SESSION" { closeDuration = .session }
            else if raw == "PAGE" { closeDuration = .page }
            else if let seconds = Self.parseDuration(raw) {
                closeDuration = .timed
                closeDurationSeconds = seconds
            }
            closeDurationSetByApp = false
        }
        if !scrollTriggerSetByApp, let points = remote.showAfterScrollPoints, points > 0 {
            showAfterScrollPoints = CGFloat(points)
            scrollTriggerSetByApp = false
        }
        if !delayTriggerSetByApp, let seconds = remote.showAfterSeconds, seconds > 0 {
            showAfterSeconds = seconds
            delayTriggerSetByApp = false
        }
        if let colors = remote.colors {
            func dyn(_ pair: RemoteAdConfiguration.AnchorConfig.ColorPair?) -> UIColor? {
                Appearance.dynamic(light: pair?.light, dark: pair?.dark)
            }
            remoteAppearance.backgroundColor = dyn(colors.background)
            remoteAppearance.hairlineColor = dyn(colors.hairline)
            remoteAppearance.tabBackgroundColor = dyn(colors.tab)
            remoteAppearance.tabIconColor = dyn(colors.icon)
        }
    }

    private func updateTab() {
        let control = effectiveControl
        tab.isHidden = control == .none || isEmpty
        // Bottom anchor: "down" hides it, "up" brings it back. Mirrored for top.
        let hideIcon = position == .bottom ? "chevron.down" : "chevron.up"
        let showIcon = position == .bottom ? "chevron.up" : "chevron.down"
        let cfg = UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
        let name = control == .close ? "xmark" : (isCollapsed ? showIcon : hideIcon)
        tab.setImage(UIImage(systemName: name, withConfiguration: cfg), for: .normal)
        tab.accessibilityLabel = control == .close ? "Close ad" : (isCollapsed ? "Expand ad" : "Collapse ad")
    }

    /// Empty = the first request of this attach failed: no bar, no tab, no inset, touches pass
    /// through. The slot keeps its reserved height so the visibility gate still lets a refresh run.
    private func setEmpty(_ empty: Bool) {
        guard empty != isEmpty else { return }
        isEmpty = empty
        backdrop.isHidden = empty
        hairline.isHidden = empty
        isUserInteractionEnabled = !empty
        updateTab()
        relayout()
    }

    private func relayout() {
        let visible = isCollapsed ? 0 : adHeight
        heightConstraint.constant = visible
        let tabSpace: CGFloat = effectiveControl != .none ? Self.tabHeight : 0
        setInset(isEmpty ? 0 : visible + tabSpace)
    }

    private func setInset(_ inset: CGFloat) {
        guard let host else { appliedInset = 0; return }
        if position == .bottom {
            host.additionalSafeAreaInsets.bottom += inset - appliedInset
            edgeConstraint?.constant = inset
        } else {
            host.additionalSafeAreaInsets.top += inset - appliedInset
            edgeConstraint?.constant = -inset
        }
        appliedInset = inset
    }

    fileprivate func adReceived(_ bannerView: BannerView) {
        hasFill = true
        setEmpty(false)
        // Google expands a collapsible ad once per request id: count the first collapsible fill.
        if collapsibleExpansionPending, isCollapsibleFill(bannerView) {
            collapsibleExpansionPending = false
            CollapsibleCap.record(adConfigId)
        }
    }

    fileprivate func adFailed() {
        // A failed refresh keeps showing the previous creative; only a slot that never filled is empty.
        if !hasFill { setEmpty(true) }
    }

    /// Google callbacks for the anchor, then the publisher's `delegate`. Separate so the anchor's
    /// public surface does not grow by the delegate protocol.
    final class Events: NSObject, GoogleMobileAds.BannerViewDelegate {
        private weak var owner: AUAnchoredBannerView?
        init(owner: AUAnchoredBannerView) { self.owner = owner }

        func bannerViewDidReceiveAd(_ bannerView: BannerView) {
            owner?.adReceived(bannerView)
            owner?.delegate?.bannerViewDidReceiveAd?(bannerView)
        }

        func bannerView(_ bannerView: BannerView, didFailToReceiveAdWithError error: Error) {
            owner?.adFailed()
            owner?.delegate?.bannerView?(bannerView, didFailToReceiveAdWithError: error)
        }

        func bannerViewDidRecordImpression(_ bannerView: BannerView) {
            owner?.delegate?.bannerViewDidRecordImpression?(bannerView)
        }

        func bannerViewDidRecordClick(_ bannerView: BannerView) {
            owner?.delegate?.bannerViewDidRecordClick?(bannerView)
        }

        func bannerViewWillPresentScreen(_ bannerView: BannerView) {
            owner?.delegate?.bannerViewWillPresentScreen?(bannerView)
        }

        func bannerViewWillDismissScreen(_ bannerView: BannerView) {
            owner?.delegate?.bannerViewWillDismissScreen?(bannerView)
        }

        func bannerViewDidDismissScreen(_ bannerView: BannerView) {
            owner?.delegate?.bannerViewDidDismissScreen?(bannerView)
        }
    }

    /// The tab; its touch area reaches `touchOutsets` beyond the visible 44x22 pill.
    private final class TabButton: UIButton {
        var touchOutsets = UIEdgeInsets.zero
        override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
            bounds.inset(by: touchOutsets.negated).contains(point)
        }
    }

    // Exposed for tests.
    internal var eventsForTesting: Events { events }
}

/// Expanded Google collapsible anchors per ad config in this app session. Memory only: nothing
/// is written to the device, the count starts over with the next app launch.
enum CollapsibleCap {
    private struct Entry { var count = 0; var last: Date? }
    private static var entries: [String: Entry] = [:]
    /// Clock (seam for tests).
    static var now: () -> Date = Date.init

    static func allows(_ adConfigId: String, maxPerSession: Int, minIntervalSeconds: Int) -> Bool {
        guard let entry = entries[adConfigId] else { return true }
        if maxPerSession > 0, entry.count >= maxPerSession { return false }
        if minIntervalSeconds > 0, let last = entry.last,
           now().timeIntervalSince(last) < TimeInterval(minIntervalSeconds) { return false }
        return true
    }

    static func record(_ adConfigId: String) {
        entries[adConfigId, default: Entry()].count += 1
        entries[adConfigId]?.last = now()
    }

    static func reset() {
        entries.removeAll()
        now = Date.init
    }
}

private extension UIEdgeInsets {
    var negated: UIEdgeInsets { UIEdgeInsets(top: -top, left: -left, bottom: -bottom, right: -right) }
}

extension UIColor {
    /// `#RGB`, `#RRGGBB` or `#RRGGBBAA` (leading `#` optional). `nil` for empty/invalid input.
    convenience init?(auHex: String?) {
        guard var h = auHex?.trimmingCharacters(in: .whitespaces), !h.isEmpty else { return nil }
        if h.hasPrefix("#") { h.removeFirst() }
        if h.count == 3 { h = h.map { "\($0)\($0)" }.joined() }
        if h.count == 6 { h += "FF" }
        guard h.count == 8, let v = UInt64(h, radix: 16) else { return nil }
        self.init(red: CGFloat((v >> 24) & 0xFF) / 255, green: CGFloat((v >> 16) & 0xFF) / 255,
                  blue: CGFloat((v >> 8) & 0xFF) / 255, alpha: CGFloat(v & 0xFF) / 255)
    }
}

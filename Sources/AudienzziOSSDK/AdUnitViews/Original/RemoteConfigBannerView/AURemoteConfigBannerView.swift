//
//  AURemoteConfigBannerView.swift
//  AudienzziOSSDK
//
//  Created by Maksym Ovcharuk on 27.10.2025.
//

import UIKit
import PrebidMobile
import GoogleMobileAds

/**
 AURemoteConfigBannerView.
 Ad view for demand banner based on the remote configuration.
 */
@objcMembers
public class AURemoteConfigBannerView: VisibleView, AUSlotTargetingOwner {
    /// Stable logical placement, shared with replacement native ads.
    public lazy var requestContext = AUAdRequestContext()

    /// This ad's key-values: the ad config's `targeting` plus any the publisher adds (same key: both
    /// values are sent). Shared
    /// with the banner built once the config arrives, so keys added before then are kept.
    public let slotTargeting = AUSlotTargeting()

    internal var adConfigId: String

    public var bannerParameters: AUBannerParameters?
    public var videoParameters: AUVideoParameters?

    /// The size the slot now shows, in points: once per load, and again whenever it changes (GAM
    /// resized the creative, or the banner was sized to the Prebid creative). A fluid slot reports
    /// the container's width. For hosts that lay the container out themselves (React Native,
    /// Flutter) and so cannot rely on the constraints this view installs. Called on the main
    /// thread; a size from a banner this view has since retired is never reported.
    public var onAdSizeChanged: ((CGSize) -> Void)?

    /// Whether the host sizes the container itself from ``onAdSizeChanged`` (React Native, which
    /// lays the container out with Yoga). When `true` this view constrains only the banner inside
    /// the container: it adds no width or height constraint to the container and, on a resize,
    /// lays out the container's own subtree rather than its superview. Otherwise Auto Layout and
    /// the host's layout both sized the container, and every resize laid the host's view out twice.
    /// Defaults to `false`, where the container follows the ad. Set it before `load(in:)`.
    @objc public var hostSizesContainer = false

    /// Error domain of the failures this view reports itself (not Google's).
    public static let errorDomain = "com.audienzz.sdk"
    /// Error code reported through the delegate's `bannerView(_:didFailToReceiveAdWithError:)`
    /// when the ad config's size mapping or fit filter leaves no GAM size for this slot: nothing is
    /// requested, and a banner shown before (e.g. before a rotation) has been removed, so the host
    /// can collapse the slot. Same code on Android and in the Flutter and React Native bridges.
    public static let noFittingSizeErrorCode = 1001

    // MARK: - Delivery settings
    //
    // Lazy loading and the prefetch margin are backend-driven only: the ad config's `lazyLoad` and
    // `prefetchDistanceDp`, else the SDK defaults. There is deliberately no publisher override, so
    // one placement behaves the same in every app and on every platform.

    /// Screen token applied to the underlying `AUBannerView` once it's built (see `setScreen`). A view
    /// controller is held weakly, like `AUBannerView.hostScreenOverride`, so a screen that owns this
    /// banner is not kept alive by it.
    private var pendingScreenKey: AnyObject? {
        get { strongScreenKey ?? weakScreenKey }
        set {
            screenKeySet = newValue != nil
            if newValue is UIViewController {
                weakScreenKey = newValue
                strongScreenKey = nil
            } else {
                strongScreenKey = newValue
                weakScreenKey = nil
            }
        }
    }
    private weak var weakScreenKey: AnyObject?
    private var strongScreenKey: AnyObject?
    /// A screen was set. When it was a view controller that is gone by the time the banner is built,
    /// the banner must belong to no screen, not fall back to the responder chain.
    private var screenKeySet = false

    private func applyScreenKey(to bannerView: AUBannerView) {
        guard screenKeySet else { return }
        if let pendingScreenKey {
            bannerView.hostScreenOverride = pendingScreenKey
        } else {
            bannerView.markHostScreenOverrideExpired()
        }
    }

    /// Publisher state requested before the inner banner existed.
    ///
    /// Remote config arrives asynchronously, so a host can legitimately stop or cover this banner
    /// while `bannerView` is still nil. Forwarding through an optional silently dropped those
    /// calls, and the banner built afterwards held neither — so a banner the publisher had stopped
    /// went on refreshing, and a reported cover was never applied.
    private var pendingPublisherStop = false
    private var pendingHostCover = false

    /// Set by `AUGalleryAds` before `load`: load eagerly whatever the ad config's `lazyLoad` says (a
    /// gallery slot is requested ahead of its page, while nothing is on screen for a viewport
    /// trigger to watch), and keep the ad across page transitions unless the ad config sets
    /// `config.refreshOnBack`.
    internal var galleryMode = false

    /// Set by `AUAnchoredBannerView` before `load` in inline mode: load at once whatever the ad
    /// config's `lazyLoad` says (the slot is 0 high until its first ad, so the viewport gate would
    /// never let it load).
    internal var loadsEagerly = false

    /// Held strongly: this class owns the banner's lifetime.
    ///
    /// It used to be `weak`, which meant the only thing keeping a banner alive was the container's
    /// subview list — so a second `load(in:)` simply added another one. Both stayed registered with
    /// the page coordinator and both kept their own refresh interval running, doubling the requests
    /// for a single placement while only the newest was visible.
    private var bannerView: AUBannerView?
    internal var loadGoogle: (AdManagerBannerView, Request) -> Void = { $0.load($1) }

    /// Google collapsible banner placement (`"bottom"` / `"top"`), or `nil` for a normal banner.
    /// Only Google demand can expand; a Prebid or direct creative serves as a plain banner.
    /// Set by ``AUAnchoredBannerView``; the backend has no field for it yet.
    @objc public var collapsiblePlacement: String?
    /// One id per load (not per refresh): Google expands a collapsible banner only for the first
    /// request carrying a given `collapsible_request_id`, so SDK refreshes stay collapsed.
    private var collapsibleRequestId = UUID().uuidString

    /// Exactly the constraints this class activated, so retiring a banner cannot deactivate a
    /// constraint the publisher put on their own container or on its other children.
    private var ownedConstraints: [NSLayoutConstraint] = []

    // MARK: Mediation partners (optional modules, e.g. AudienzzTeads)

    /// The partners attached to the current banner, each with its binding.
    private var mediationBindings: [(partner: AUBannerMediationPartner, binding: AUMediationSlotBinding)] = []
    /// `au_<partner>=1` for each attached partner: part of the slot's SDK layer.
    private var mediationKeyValues: [String: String] = [:]
    /// The size a partner gave the slot for its current creative.
    private var partnerSize: CGSize?
    /// A partner sized the slot since the current request went out. Counts the fill as the
    /// partner's even when Google reports a custom event under a generic adapter class name.
    private var partnerSizedThisLoad = false

    /// Identifies what an accepted load was for, so an identical repeat can be coalesced and a
    /// genuinely different one recognised as an intentional replacement.
    private struct LoadKey: Equatable {
        let adConfigId: String
        let container: ObjectIdentifier
        let rootViewController: ObjectIdentifier
        /// The size actually resolved for this load, not the size the caller asked for. Adaptive
        /// banners derive theirs from the container, so `nil` twice is not the same request twice.
        let resolvedSize: CGSize
        /// The resolved delivery settings. A refreshed ad config that changes them must not be
        /// coalesced into the banner built under the old values.
        let lazyLoad: Bool
        let prefetchMarginPoints: CGFloat
        let includeFluid: Bool
        /// Decides which constraints the banner was built with.
        let hostSizesContainer: Bool
        /// Clear distance and refresh on return, as resolved.
        let slotDistance: SlotDistanceSettings?
        /// The sizes requested after the fit filter. A container that rotates or resizes into
        /// another size set is a new load; a width change that keeps the sizes is not.
        let gamSizes: [String]
        let prebidSizes: [String]
        /// The `minWidthDp` of the matched `sizeMapping` rule, `nil` when none matched (or off).
        let sizeMappingRule: Int?
    }
    private var activeLoadKey: LoadKey?

    /// Everything one accepted load resolved, kept so a cleared slot can be rebuilt exactly as it
    /// was built (same ad config, sizes, container and screen). The host objects are weak: this
    /// view does not own them.
    private struct BuildPlan {
        let remoteConfig: RemoteAdConfiguration
        let gadSize: AdSize
        var initialLayoutSize: CGSize
        let includeFluid: Bool
        weak var container: UIView?
        weak var rootViewController: UIViewController?
        weak var delegate: GoogleMobileAds.BannerViewDelegate?
        let key: LoadKey
        /// What the caller passed to `load`, so a fit-filter change can load again the same way.
        let requestedSize: CGSize?
        /// The `au_bp` value, `nil` with the fit filter and the size mapping off. Updated when the
        /// slot is measured again with an unchanged size set (see ``fitFilterNeedsRebuild(request:)``).
        var fitBreakpoint: String?
        /// The `au_sm` value: `minWidthDp` of the matched size-mapping rule, `nil` when none matched.
        let sizeMappingValue: String?
        /// The window size the sizes were fitted to. Only a change of it (rotation, split view)
        /// triggers a re-check: after the first ad, a container without a host-set width takes the
        /// creative's width, which must not be read as a narrower slot.
        var fitWindowSize: CGSize?
        /// The slot width the sizes were fitted to.
        var fitWidth: CGFloat?
    }
    private var activePlan: BuildPlan?
    /// Whether the current no-fit state was already reported (see ``reportNoFittingSize``).
    private var reportedNoFittingSize = false
    /// After a no-fit there is no banner, so no refresh would ever measure the slot again. These
    /// watch the container and the root view until the next build or retirement (see
    /// ``watchSpaceAfterNoFit``).
    private var noFitObservations: [NSKeyValueObservation] = []

    /// Clear distance and refresh on return of the current banner (see
    /// ``resolvedSlotDistanceSettings(for:)``); `nil` when neither is on.
    private var slotZones: AUSlotDistanceZones?

    /// The size the slot shows now: the placeholder until a creative reports its own. A cleared
    /// slot is rebuilt at this size, so the page does not move.
    private var slotSize: CGSize = .zero

    /// Test seam: called with every banner this view builds, before `createAd`.
    internal var onBannerBuilt: ((AUBannerView) -> Void)?

    /// Bumped by every accepted load and every retirement. Asynchronous callbacks captured by a
    /// previous banner (`onLoadRequest`, `onAdSizeChanged`) compare against it and stand down, so a
    /// retired banner can neither drive the current GAM view nor resize the current container.
    private var loadGeneration: Int = 0

    /// Associate this banner with a screen the SDK can't infer from the view hierarchy (a SwiftUI
    /// destination, or a custom route). Pass the same token reported to
    /// `Audienzz.shared.pageImpression(token)`; matched by value. Call before or after `load(...)` —
    /// the underlying banner is built asynchronously, so the key is applied when ready.
    public func setScreen(_ screenKey: Any) {
        pendingScreenKey = screenKey as AnyObject
        if let bannerView { applyScreenKey(to: bannerView) }
    }

    /// Force a fresh auction now on the underlying banner, ignoring the remaining eligible refresh interval.
    /// Forwards to `AUBannerView.reloadAd()` — used by the RN/Flutter bridges to reload on screen
    /// change, and for a manual reload. No-op until the underlying banner has been built.
    @objc public func reloadAd() {
        bannerView?.reloadAd()
    }

    /// Publisher pause. Durable: nothing else clears it — a scroll back into view or a page
    /// impression will not resume refresh until `resumeAutoRefresh()` is called.
    ///
    /// This used to forward to the viewport pause, so scrolling the banner back on screen silently
    /// undid it. Use `pauseSmartRefresh()` for a visibility pause; that is what the bridges report.
    @objc public func stopAutoRefresh() {
        pendingPublisherStop = true
        bannerView?.adUnitConfiguration.stopAutoRefresh()
    }

    /// Clears the publisher pause. Refresh only actually resumes once nothing else is holding it
    /// (the banner is on the active page, visible, and the app is in the foreground).
    @objc public func resumeAutoRefresh() {
        pendingPublisherStop = false
        bannerView?.adUnitConfiguration.resumeAutoRefresh()
    }

    /// Viewport pause, for view layers that do their own visibility detection (React Native,
    /// Flutter). Independent of the publisher pause above.
    @objc public func pauseSmartRefresh() {
        pendingHostCover = true
        bannerView?.pauseSmartRefresh()
    }

    /// Viewport resume. Clears only the visibility reason.
    @objc public func resumeSmartRefresh() {
        pendingHostCover = false
        bannerView?.resumeSmartRefresh()
    }

    // MARK: - Init

    public init(adConfigId: String) {
        self.adConfigId = adConfigId
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - Public API
    /// High-level entry point for SDK users. Retain this owner (for example, as a view-controller
    /// property) for as long as the ad is used. The container retains the inner banner, not this
    /// owner; a local variable going out of scope would disable its Google-load and size callbacks.
    /// Report `pageImpression` before the first load and call `destroy()` when permanently finished.
    @MainActor
    public func load(
        in container: UIView,
        size: CGSize? = nil,
        rootViewController: UIViewController,
        delegate: GoogleMobileAds.BannerViewDelegate? = nil
    ) {
        // Resolved before the coalescing decision, because it is what a repeat has to match. A
        // container that has since been laid out wider produces a different adaptive size, and
        // treating that as a repeat left the banner pinned to the size it was first built for.
        guard var remoteConfig = AudienzzRemoteConfig.shared.remoteConfig(for: adConfigId) else {
            // Deliberately before any retirement: a momentarily missing config must not destroy a
            // banner that is working.
            AULogEvent.logDebug("[AURemoteConfigBannerView] \(adConfigId): no config yet, waiting")
            waitForConfig(PendingLoad(
                container: container, rootViewController: rootViewController, delegate: delegate, size: size
            ))
            return
        }
        stopWaitingForConfig()

        // Fit filter: from here on the config carries only the sizes that fit this slot, so every
        // use below (request sizes, Prebid primary size, placeholder height) sees the filtered list.
        // The size mapping runs first: its matched rule replaces the top-level lists, then the fit
        // filter (if any) cuts those.
        var fitBreakpoint: String?
        var fitSpace: AUSizeFitFilter.Space?
        var matchedRule: RemoteAdConfiguration.SizeMappingRule?
        if Self.sizeAdjustmentActive(remoteConfig) {
            let space = AUSizeFitFilter.space(container: container, rootViewController: rootViewController)
            fitSpace = space
            (remoteConfig, matchedRule) = Self.sizeAdjusted(remoteConfig, space: space)
            fitBreakpoint = space.width > 0 ? AUSizeFitFilter.breakpointValue(for: space) : nil
            if remoteConfig.gamConfig.adSizes.isEmpty {
                // Nothing fits: no request at all, adaptive or not (as on Android, which needs a
                // fixed GAM size). A banner built for a larger space would no longer fit either,
                // so it goes too.
                AULogEvent.logDebug(
                    "[AURemoteConfigBannerView] \(adConfigId): no configured size fits \(space) — not requesting"
                )
                retireCurrentBanner(reason: "no size fits")
                reportNoFittingSize(delegate: delegate, space: space)
                watchSpaceAfterNoFit(container: container, rootViewController: rootViewController,
                                     size: size, delegate: delegate, space: space)
                return
            }
        }

        let gadSize: AdSize

        if let adaptiveBannerConfig = remoteConfig.gamConfig.adaptiveBannerConfig, adaptiveBannerConfig.enabled {
            let adWidth: CGFloat = switch adaptiveBannerConfig.widthStrategy {
            case .fullWidth: container.bounds.width > 0 ? container.bounds.width : UIScreen.main.bounds.width
            case .custom: adaptiveBannerConfig.customWidth ?? 0
            default: adaptiveBannerConfig.customWidth ?? 0
            }

            if adaptiveBannerConfig.type?.uppercased() == "ANCHORED" {
                // The backend has offered ANCHORED since V2.4, but iOS used to fall through to
                // inline. Large anchored replaces the deprecated currentOrientationAnchored size:
                // 50-150 pt, at most 20% of the screen height. Fixed-size creatives (e.g. a Prebid
                // 320x50) still serve into it; verified 2026-11-30 with the bordertest line item.
                gadSize = largeAnchoredAdaptiveBanner(width: adWidth)
            } else if let maxHeight = adaptiveBannerConfig.maxHeight {
                gadSize = inlineAdaptiveBanner(width: adWidth, maxHeight: maxHeight)
            } else {
                gadSize = currentOrientationInlineAdaptiveBanner(width: adWidth)
            }
        } else {
            if let size = size, size.height > 0 {
                gadSize = adSizeFor(cgSize: size)
            } else if let firstSizeString = remoteConfig.gamConfig.adSizes.first,
                      let firstSize = CGSize.from(string: firstSizeString) {
                gadSize = adSizeFor(cgSize: firstSize)
            } else {
                gadSize = adSizeFor(cgSize: size ?? .zero)
            }
        }

        // Inline adaptive descriptors have zero height until Google returns a creative.
        // Give the lazy viewport gate a real placeholder; keep GAM's descriptor unchanged.
        let configuredHeight = remoteConfig.gamConfig.adSizes.compactMap { CGSize.from(string: $0) }
            .first(where: { $0.height > 0 })?.height ?? 50
        let placeholderHeight = gadSize.size.height > 0 ? gadSize.size.height : configuredHeight
        let initialLayoutSize = CGSize(width: gadSize.size.width, height: placeholderHeight)

        // Fluid is a GAM-only addition: Prebid keeps bidding on its fixed sizes. The fixed sizes still
        // give the slot its placeholder height for the lazy-load gate.
        let includeFluid = remoteConfig.gamConfig.includeFluid

        let requestedKey = LoadKey(
            adConfigId: adConfigId,
            container: ObjectIdentifier(container),
            rootViewController: ObjectIdentifier(rootViewController),
            resolvedSize: gadSize.size,
            lazyLoad: resolvedLazyLoad(for: remoteConfig),
            prefetchMarginPoints: resolvedPrefetchMarginPoints(for: remoteConfig),
            includeFluid: includeFluid,
            hostSizesContainer: self.hostSizesContainer,
            slotDistance: resolvedSlotDistanceSettings(for: remoteConfig, log: true),
            gamSizes: remoteConfig.gamConfig.adSizes,
            prebidSizes: remoteConfig.prebidConfig.adSizes,
            sizeMappingRule: matchedRule?.minWidthDp
        )
        // An identical repeat is a no-op, not a second banner. React Native re-runs this whenever
        // any prop changes, and a publisher may call it from a layout pass that fires more than
        // once; each of those used to leave another live banner behind.
        //
        // "Identical" also requires the banner we are holding to still be usable. A publisher that
        // clears the container's children detaches and destroys ours without telling us, and
        // coalescing against that corpse left the slot permanently empty.
        if activeLoadKey == requestedKey, let current = bannerView, current.superview === container,
           !current.refreshController.isDestroyed {
            AUAdTrace.log(placement: adConfigId, load: loadGeneration, event: .ownerCoalesced)
            return
        }
        // Anything else is an intentional replacement: retire first, then build.
        retireCurrentBanner(reason: bannerView == nil ? "first load" : "replaced")
        // A new load gets a new collapsible request id; a cleared slot that rebuilds keeps it.
        collapsibleRequestId = UUID().uuidString
        build(BuildPlan(
            remoteConfig: remoteConfig, gadSize: gadSize, initialLayoutSize: initialLayoutSize,
            includeFluid: includeFluid, container: container, rootViewController: rootViewController,
            delegate: delegate, key: requestedKey, requestedSize: size,
            fitBreakpoint: fitBreakpoint,
            sizeMappingValue: matchedRule.map { String($0.minWidthDp) },
            fitWindowSize: fitSpace == nil ? nil : AUSizeFitFilter.windowSize(container: container, rootViewController: rootViewController),
            fitWidth: fitSpace?.width
        ), continuesSlot: false)
    }

    /// Builds the banner for an accepted load, or rebuilds a cleared slot (`continuesSlot`). The
    /// previous banner must already be retired.
    @MainActor
    private func build(_ plan: BuildPlan, continuesSlot: Bool) {
        guard let container = plan.container, let rootViewController = plan.rootViewController else { return }
        let remoteConfig = plan.remoteConfig
        let gadSize = plan.gadSize
        let initialLayoutSize = plan.initialLayoutSize
        let includeFluid = plan.includeFluid
        let delegate = plan.delegate
        activeLoadKey = plan.key
        activePlan = plan
        reportedNoFittingSize = false
        noFitObservations = []
        slotSize = initialLayoutSize
        loadGeneration += 1
        let generation = loadGeneration
        AUAdTrace.log(placement: adConfigId, load: generation, event: .ownerAccepted)

        let gamBanner = AdManagerBannerView(adSize: gadSize)
        gamBanner.rootViewController = rootViewController
        gamBanner.delegate = delegate
        // Bridges need creative-size changes independently of load completion so their outer
        // layout can grow when an inline banner reports its height later.
        gamBanner.adSizeDelegate = delegate as? AdSizeDelegate
        gamBanner.adUnitID = remoteConfig.gamConfig.adUnitPath
        gamBanner.validAdSizes = Self.requestSizes(
            adaptiveSize: gadSize,
            gamConfig: remoteConfig.gamConfig,
            includeFluid: includeFluid
        )

        let gamRequest = AdManagerRequest()
        let ppid = PPIDManager.shared.getPPID()

        if let ppid = ppid {
            gamRequest.publisherProvidedID = ppid
        }

        let sortedSizes = remoteConfig.prebidConfig.adSizes
            .compactMap { CGSize.from(string: $0) }
            .sorted {
                ($0.width * $0.height) > ($1.width * $1.height)
            }

        // No Prebid sizes means the placement is sold through GAM alone. The ad unit still needs a
        // size to be built, so it takes GAM's; with header bidding off it is never sent.
        let headerBidding = !sortedSizes.isEmpty
        if !headerBidding {
            AULogEvent.logDebug("[AURemoteConfigBannerView] \(adConfigId) has no Prebid sizes — serving GAM-only")
        }

        let bannerView = AUBannerView(
            configId: remoteConfig.prebidConfig.placementId,
            adSize: sortedSizes.first ?? gadSize.size,
            adFormats: [.banner],
            isLazyLoad: resolvedLazyLoad(for: remoteConfig)
        )
        bannerView.headerBiddingEnabled = headerBidding
        bannerView.keepsAdAcrossPages = galleryMode && !remoteConfig.config.refreshOnBack
        bannerView.resizeToPrebidCreative = remoteConfig.config.resizeToPrebidCreative ?? true
        bannerView.requestContext = requestContext
        slotTargeting.setRemote(remoteConfig.targeting)
        let partners = AUMediationPartners.active { remoteConfig.mediationEnabled($0) }
        mediationKeyValues = Dictionary(
            partners.map { (AUMediationPartners.targetingKey(for: $0), "1") }, uniquingKeysWith: { $1 }
        )
        slotTargeting.setSdk(Self.sizeKeyValues(fitBreakpoint: plan.fitBreakpoint, sizeMapping: plan.sizeMappingValue)
            .merging(mediationKeyValues) { $1 })
        bannerView.slotTargeting = slotTargeting
        self.bannerView = bannerView
        // So the delivery trace reports the ad config the publisher configured, not the Prebid
        // placement id, and matches the owner lines above.
        bannerView.tracePlacement = adConfigId
        applyScreenKey(to: bannerView)

        // Routed through `adUnitConfiguration`, which is what owns the interval: it stores the value
        // for `AURefreshController` (and for analytics' `autorefresh_time`) without a Prebid floor.
        // The banner installs its observer in `createAd`, which has already run by the time
        // the remote config arrives, so this reaches the controller. A missing/null
        // `refreshTimeSeconds` means no periodic refresh, the same as an explicit 0.
        let configuredRefreshMs = Double(remoteConfig.config.refreshTimeSeconds ?? 0) * 1000
        bannerView.adUnitConfiguration.setAutoRefreshMillis(time: configuredRefreshMs)
        bannerView.smartRefresh = true
        bannerView.prefetchMarginPoints = resolvedPrefetchMarginPoints(for: remoteConfig)

        bannerView.continuesSlot = continuesSlot
        installSlotDistance(plan.key.slotDistance, on: bannerView, generation: generation)

        bannerView.addAdditionalSize(sizes: Array(sortedSizes.dropFirst()))
        bannerView.videoParameters = videoParameters
        bannerView.bannerParameters = bannerParameters
        
        bannerView.frame = CGRect(origin: .zero, size: initialLayoutSize)
        bannerView.translatesAutoresizingMaskIntoConstraints = false
        bannerView.backgroundColor = .clear
        // A fluid ad takes its width from Google's view, so that view spans the slot.
        bannerView.fillsWidthWithAdSubview = includeFluid
        container.addSubview(bannerView)

        let handler = AUBannerEventHandler(
            adUnitId: remoteConfig.gamConfig.adUnitPath,
            gamView: gamBanner
        )

        // Before createAd, which may issue the first request itself.
        attachMediation(partners, gamBanner: gamBanner, bannerView: bannerView, generation: generation)

        // Before createAd: a stop requested while config was resolving must be in place before the
        // banner can issue its first request.
        applyPendingPublisherState(to: bannerView)
        onBannerBuilt?(bannerView)

        // Installed BEFORE createAd, which may issue the first request itself (an eager banner).
        bannerView.onLoadRequest = { [weak self] gamRequest in
            // A retired banner's demand callback must not drive a GAM view that is no longer the
            // one on screen.
            guard let self, self.loadGeneration == generation else { return }
            // Rotation, split view or a resized container can change which sizes fit. Checked before
            // every Google load (refreshes included); a different size set is built anew instead.
            if self.fitFilterNeedsRebuild(request: gamRequest as? AdManagerRequest) {
                return
            }
            guard let request = gamRequest as? Request else {
                print("[AURemoteConfigBannerView] Failed to unwrap GAM request")
                return
            }
            // The delivery's own identity, not the owner's. Every other google.* line for this
            // load carries it, and mixing the two made a request impossible to pair with its
            // completion — the owner's counter was the same on every refresh.
            AUAdTrace.log(
                placement: self.adConfigId,
                delivery: self.bannerView?.pendingDeliveryId,
                event: .googleRequested
            )
            if remoteConfig.gamConfig.adaptiveBannerConfig?.enabled == true {
                // Layout and a previous creative's resize can turn adSize into a fixed size.
                // Restore the adaptive request descriptor without adSize's implicit request.
                // The outer AUBannerView keeps its nonzero lazy-loading placeholder.
                gamBanner.resize(gadSize)
            }
            if let placement = self.collapsiblePlacement {
                let extras = Extras()
                extras.additionalParameters = [
                    "collapsible": placement,
                    "collapsible_request_id": self.collapsibleRequestId,
                ]
                request.register(extras)
            }
            self.partnerSizedThisLoad = false
            self.mediationBindings.forEach { $0.binding.decorate(request) }
            self.loadGoogle(gamBanner, request)
        }

        bannerView.createAd(with: gamRequest, gamBanner: gamBanner, eventHandler: handler)

        // With fluid requested the slot spans the container the host sized; otherwise it is as wide
        // as the creative.
        let bannerWidthConstraint = includeFluid
            ? bannerView.widthAnchor.constraint(equalTo: container.widthAnchor)
            : bannerView.widthAnchor.constraint(equalToConstant: initialLayoutSize.width)
        let bannerHeightConstraint = bannerView.heightAnchor.constraint(equalToConstant: initialLayoutSize.height)
        let containerWidthConstraint = container.widthAnchor.constraint(equalToConstant: initialLayoutSize.width)
        // The host owns the container's width: the RN bridge lets React Native size the
        // view (full width), and native callers pin it themselves (e.g. leading+trailing).
        // Pinning the container to the creative's own width at required priority forced it
        // to the leading edge — so a creative narrower than the screen (e.g. 300x600 on a
        // tablet) rendered left-aligned instead of centered, and conflicted with a host that
        // already constrained the width. Demote it to a fallback: a host-provided width wins
        // and `centerXAnchor` centers the banner; if no width is supplied, this still sizes
        // the container to the ad.
        containerWidthConstraint.priority = .defaultLow
        let containerHeightConstraint = container.heightAnchor.constraint(equalToConstant: initialLayoutSize.height)

        let hostSizesContainer = self.hostSizesContainer
        var created = [
            bannerView.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            bannerView.topAnchor.constraint(equalTo: container.topAnchor),
            bannerWidthConstraint,
            bannerHeightConstraint
        ]
        if !hostSizesContainer {
            created += [containerWidthConstraint, containerHeightConstraint]
        }
        NSLayoutConstraint.activate(created)
        ownedConstraints = created

        // When GAM serves an ad at a different size than the initially declared slot
        // (e.g. a 300×600 direct campaign against a 300×250 Prebid bid), update the
        // bannerView and container constraints to match the actual rendered size so
        // the ad is neither clipped nor surrounded by blank space.
        bannerView.onAdSizeChanged = { [weak self, weak container] newSize in
            guard let self, self.loadGeneration == generation else { return }
            self.slotSize = newSize
            // A fluid slot keeps the container's width; only the creative's height applies.
            if !includeFluid {
                bannerWidthConstraint.constant = newSize.width
                containerWidthConstraint.constant = newSize.width
            }
            bannerHeightConstraint.constant = newSize.height
            containerHeightConstraint.constant = newSize.height
            if hostSizesContainer {
                // The host resizes the container when it hears the size below; only the banner
                // inside it is ours to lay out.
                container?.layoutIfNeeded()
            } else {
                // layoutIfNeeded on the superview ensures constraints attached to `container`
                // itself (not just inside it) are also resolved in the same layout pass.
                container?.superview?.layoutIfNeeded()
            }
            self.onAdSizeChanged?(newSize)
        }
    }
    
    @objc public func load(
        in container: UIView,
        width: CGFloat,
        height: CGFloat,
        rootViewController: UIViewController,
        delegate: GoogleMobileAds.BannerViewDelegate? = nil
    ) {
        let size = CGSize(width: width, height: height)
        load(in: container, size: size, rootViewController: rootViewController, delegate: delegate)
    }

    /// Releases the banner this view owns. Safe to call more than once, and safe to call when no
    /// banner was ever built. Leaves every other child of the container untouched.
    @objc public func destroy() {
        stopWaitingForConfig()
        retireCurrentBanner(reason: "disposed")
    }

    // MARK: - Load before the ad config arrived

    /// What the last `load` asked for while the ad config was not there yet. The host objects are
    /// weak: this view does not own them.
    private struct PendingLoad {
        weak var container: UIView?
        weak var rootViewController: UIViewController?
        weak var delegate: GoogleMobileAds.BannerViewDelegate?
        let size: CGSize?
    }
    private var pendingLoad: PendingLoad?
    private var configObserver: NSObjectProtocol?

    /// Loads again once the ad configs change and this placement's is among them.
    ///
    /// A `load` on a first launch (nothing cached) can run before the publisher's configs were
    /// fetched: a host that does not wait for the SDK's initialisation, or a bridge that loads as
    /// soon as its view is laid out. Without this the slot stayed empty until the host called
    /// `load` again, which a mounted React Native view never does. The last request wins; a later
    /// `load` that finds the config, and `destroy()`, end the wait.
    @MainActor
    private func waitForConfig(_ load: PendingLoad) {
        pendingLoad = load
        guard configObserver == nil else { return }
        configObserver = NotificationCenter.default.addObserver(
            forName: .auAdUnitConfigsDidChange, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let pending = self.pendingLoad,
                      AudienzzRemoteConfig.shared.remoteConfig(for: self.adConfigId) != nil else { return }
                self.stopWaitingForConfig()
                guard let container = pending.container,
                      let rootViewController = pending.rootViewController else { return }
                self.load(in: container, size: pending.size, rootViewController: rootViewController,
                          delegate: pending.delegate)
            }
        }
    }

    private func stopWaitingForConfig() {
        pendingLoad = nil
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
        configObserver = nil
    }

    deinit {
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
    }

    // MARK: - Private

    /// Retires the current banner: stops its refresh, deregisters it from the page coordinator,
    /// removes only the views and constraints this class created, and invalidates any callback a
    /// previous load left outstanding.
    private func retireCurrentBanner(reason: String) {
        loadGeneration += 1
        noFitObservations = []
        NSLayoutConstraint.deactivate(ownedConstraints)
        ownedConstraints.removeAll()
        activeLoadKey = nil
        activePlan = nil
        releaseMediation()
        guard let banner = bannerView else { return }
        AUAdTrace.log(placement: adConfigId, load: loadGeneration, event: .ownerRetired, detail: reason)
        banner.onLoadRequest = nil
        banner.mediationOwnsFillSize = nil
        banner.onAdSizeChanged = nil
        // First: removing the banner below reports it detached, which is not a distance to act on.
        banner.distanceObserver = nil
        slotZones = nil
        zonesCreativeLoadedAt = nil
        clearConfirmPending = false
        // destroy() stops the refresh controller and deregisters from the coordinator; the
        // removal takes only our own subview out of a container we do not own.
        banner.destroy()
        banner.removeFromSuperview()
        bannerView = nil
    }

    /// Applies whatever the host asked for while the inner banner was still being built.
    ///
    /// The stop goes on first, before `createAd` can request: installing it afterwards would let an
    /// eager banner issue one request the publisher had already stopped.
    private func applyPendingPublisherState(to banner: AUBannerView) {
        if pendingPublisherStop {
            banner.adUnitConfiguration.stopAutoRefresh()
        }
        if pendingHostCover {
            banner.pauseSmartRefresh()
        }
    }

    /// Tells the delegate once that nothing is requested because no size fits, so the host can
    /// collapse the slot. Once per no-fit state: React Native calls `load` on every layout pass, and
    /// a build resets it. Google's delegate API needs a banner, so it gets an unloaded placeholder.
    @MainActor
    private func reportNoFittingSize(delegate: GoogleMobileAds.BannerViewDelegate?, space: AUSizeFitFilter.Space) {
        guard !reportedNoFittingSize else { return }
        reportedNoFittingSize = true
        guard let delegate else { return }
        let error = NSError(
            domain: Self.errorDomain,
            code: Self.noFittingSizeErrorCode,
            userInfo: [NSLocalizedDescriptionKey: "No configured ad size fits the slot"]
        )
        delegate.bannerView?(GoogleMobileAds.BannerView(adSize: AdSizeBanner), didFailToReceiveAdWithError: error)
    }

    /// Loads again (same container, size and delegate) once the slot's space differs from `space`, the
    /// one nothing fitted: a rotation, split view or a host that resizes the container. A load that
    /// still finds nothing watches again and reports nothing new; one that fits builds the banner.
    @MainActor
    private func watchSpaceAfterNoFit(
        container: UIView,
        rootViewController: UIViewController,
        size: CGSize?,
        delegate: GoogleMobileAds.BannerViewDelegate?,
        space: AUSizeFitFilter.Space
    ) {
        let generation = loadGeneration
        let changed: () -> Void = { [weak self, weak container, weak rootViewController, weak delegate] in
            // Next main-loop turn: the bounds change arrives mid-layout.
            Task { @MainActor in
                guard let self, self.loadGeneration == generation,
                      let container, let rootViewController,
                      AUSizeFitFilter.space(container: container, rootViewController: rootViewController) != space
                else { return }
                AULogEvent.logDebug(
                    "[AURemoteConfigBannerView] \(self.adConfigId): slot space changed after no fit — measuring again"
                )
                self.load(in: container, size: size, rootViewController: rootViewController, delegate: delegate)
            }
        }
        noFitObservations = [container.layer, rootViewController.view.layer].map {
            $0.observe(\.bounds, options: [.new]) { _, _ in changed() }
        }
    }

    /// `config` with its GAM and Prebid size lists cut to what fits `space` (``AUSizeFitFilter``).
    internal static func fitFiltered(
        _ config: RemoteAdConfiguration,
        settings: RemoteAdConfiguration.FitFilter,
        space: AUSizeFitFilter.Space
    ) -> RemoteAdConfiguration {
        var filtered = config
        filtered.gamConfig.adSizes = AUSizeFitFilter.filter(config.gamConfig.adSizes, settings: settings, space: space)
        filtered.prebidConfig.adSizes = AUSizeFitFilter.filter(
            config.prebidConfig.adSizes, settings: settings, space: space
        )
        return filtered
    }

    /// Whether the fit filter or the size mapping is on: either needs the slot measured, checked
    /// again before every load, and rebuilt when the result changes.
    internal static func sizeAdjustmentActive(_ config: RemoteAdConfiguration) -> Bool {
        config.config.fitFilter != nil || config.config.sizeMapping != nil
    }

    /// `config` with the matched size-mapping rule's lists in place of the top-level ones (none
    /// matched: unchanged), then cut by the fit filter if it is on. Also returns the matched rule.
    internal static func sizeAdjusted(
        _ config: RemoteAdConfiguration,
        space: AUSizeFitFilter.Space
    ) -> (RemoteAdConfiguration, RemoteAdConfiguration.SizeMappingRule?) {
        var adjusted = config
        let rule = AUSizeMapping.match(config.config.sizeMapping, space: space)
        if let rule {
            adjusted.gamConfig.adSizes = rule.googleAdSizes
            adjusted.prebidConfig.adSizes = rule.prebidAdSizes
        }
        if let fitFilter = config.config.fitFilter {
            adjusted = fitFiltered(adjusted, settings: fitFilter, space: space)
        }
        return (adjusted, rule)
    }

    // MARK: - Mediation partners

    /// Attaches the partners on for this ad config to the new banner.
    @MainActor
    private func attachMediation(_ partners: [AUBannerMediationPartner], gamBanner: AdManagerBannerView,
                                 bannerView: AUBannerView, generation: Int) {
        guard !partners.isEmpty else { return }
        let slot = AURemoteMediationSlot(gamBannerView: gamBanner) { [weak self, weak gamBanner] heightForWidth in
            guard let self, let gamBanner, self.loadGeneration == generation else { return }
            self.applyPartnerSize(heightForWidth, gamBanner: gamBanner)
        }
        mediationBindings = partners.map { ($0, $0.attach(to: slot)) }
        AUDiagnostics.log("mediation", "slot", [
            ("slot", adConfigId), ("partners", partners.map(\.name).joined(separator: ",")),
        ])
        bannerView.mediationOwnsFillSize = { [weak self, weak gamBanner] filled in
            guard let self, let gamBanner, self.loadGeneration == generation else { return false }
            return self.mediationOwnsFill(filled, gamBanner: gamBanner)
        }
    }

    /// Sizes the banner to a partner's creative: the container's full width, the height the
    /// partner computes for it. A partner creative (Teads Media) has no fixed size: its aspect ratio
    /// arrives with the ad and may change while it plays. Resized through `resize(_:)`: Google
    /// reloads a banner whose frame is changed directly.
    @MainActor
    private func applyPartnerSize(_ heightForWidth: (CGFloat) -> CGFloat, gamBanner: AdManagerBannerView) {
        guard let banner = bannerView else { return }
        let containerWidth = activePlan?.container?.bounds.width ?? 0
        let width = containerWidth > 0 ? containerWidth : banner.bounds.width
        guard width > 0 else { return }
        let size = CGSize(width: width, height: max(0, heightForWidth(width)).rounded())
        partnerSize = size
        partnerSizedThisLoad = true
        gamBanner.resize(adSizeFor(cgSize: size))
        banner.onAdSizeChanged?(size)
        banner.setNeedsLayout()
        AUDiagnostics.log("mediation", "resize", [
            ("slot", adConfigId), ("width", Int(size.width)), ("height", Int(size.height)),
        ])
    }

    /// Whether the creative Google just delivered is a partner's, which keeps the partner's size.
    @MainActor
    private func mediationOwnsFill(_ filled: GoogleMobileAds.BannerView, gamBanner: AdManagerBannerView) -> Bool {
        let winner = AUMediationPartners.winner(of: filled.responseInfo)
        let owns = winner != nil || partnerSizedThisLoad
        let loaded = filled.responseInfo?.loadedAdNetworkResponseInfo
        AUDiagnostics.log("mediation", "fill", [
            ("slot", adConfigId),
            ("source", winner?.name ?? (owns ? mediationBindings.first?.partner.name : loaded?.adSourceName)),
            ("adapter", loaded?.adNetworkClassName),
        ])
        guard owns else {
            partnerSize = nil
            return false
        }
        if let partnerSize {
            gamBanner.resize(adSizeFor(cgSize: partnerSize))
            bannerView?.onAdSizeChanged?(partnerSize)
            bannerView?.setNeedsLayout()
        }
        return true
    }

    /// Detaches the partners from the banner that is about to go.
    private func releaseMediation() {
        mediationBindings.forEach { $0.binding.unbind() }
        mediationBindings = []
        mediationKeyValues = [:]
        partnerSize = nil
        partnerSizedThisLoad = false
    }

    /// `au_bp` when the fit filter or the size mapping is on, and `au_sm` when a size-mapping rule
    /// matched. SDK-owned (``AUSlotTargeting/sdkOwnedKeys``): the slot's SDK layer, so neither the ad
    /// config's `targeting` nor the publisher can add values under these names.
    internal static func sizeKeyValues(fitBreakpoint: String?, sizeMapping: String?) -> [String: String] {
        var values: [String: String] = [:]
        if let fitBreakpoint { values["au_bp"] = fitBreakpoint }
        if let sizeMapping { values["au_sm"] = sizeMapping }
        return values
    }

    /// Whether the slot's space now calls for another size set than the current banner was built
    /// with. If so, loads again on the next main-loop turn (which retires this banner) and returns
    /// `true`, so the caller must not load the current one. If the sizes stay the same but the slot
    /// measures differently (it is laid out now, narrower than the window it was first fitted to),
    /// `au_bp` follows the new width: on `request`, which is about to go out, and on every later one.
    @MainActor
    private func fitFilterNeedsRebuild(request: AdManagerRequest? = nil) -> Bool {
        guard let plan = activePlan, plan.fitWindowSize != nil,
              Self.sizeAdjustmentActive(plan.remoteConfig),
              let container = plan.container, let rootViewController = plan.rootViewController,
              let original = AudienzzRemoteConfig.shared.remoteConfig(for: adConfigId) else { return false }
        // Measure again when the window changed (rotation, split view), or when the container now
        // has a width of its own: neither the width the sizes were fitted to (often the window,
        // measured before the host laid the container out) nor the shown creative's width (which a
        // container without a host-set width takes, and which is no narrower slot).
        let windowChanged = AUSizeFitFilter.windowSize(container: container, rootViewController: rootViewController)
            != plan.fitWindowSize
        let own = container.bounds.width
        let hostWidthChanged = own > 0 && own != slotSize.width && own != plan.fitWidth
        guard windowChanged || hostWidthChanged else { return false }
        let space = AUSizeFitFilter.space(container: container, rootViewController: rootViewController,
                                          ignoringWidth: slotSize.width)
        let (refiltered, rule) = Self.sizeAdjusted(original, space: space)
        guard rule?.minWidthDp != plan.key.sizeMappingRule
                || refiltered.gamConfig.adSizes != plan.key.gamSizes
                || refiltered.prebidConfig.adSizes != plan.key.prebidSizes else {
            remeasured(space: space, container: container, rootViewController: rootViewController, request: request)
            return false
        }
        AULogEvent.logDebug(
            "[AURemoteConfigBannerView] \(adConfigId): size rule or fitting sizes changed for \(space) — rebuilding"
        )
        let generation = loadGeneration
        let requestedSize = plan.requestedSize
        let delegate = plan.delegate
        DispatchQueue.main.async { [weak self, weak container, weak rootViewController] in
            guard let self, self.loadGeneration == generation,
                  let container, let rootViewController else { return }
            // Retire first, so the container lets go of the old creative's width before it is measured.
            self.retireCurrentBanner(reason: "fitting sizes changed")
            container.superview?.layoutIfNeeded()
            self.load(in: container, size: requestedSize, rootViewController: rootViewController, delegate: delegate)
        }
        return true
    }

    /// The slot was measured again and still gets the same sizes: keep the new measurement, so it
    /// is not taken again before every request, and send `au_bp` for the width it has now.
    @MainActor
    private func remeasured(space: AUSizeFitFilter.Space, container: UIView,
                            rootViewController: UIViewController, request: AdManagerRequest?) {
        guard var plan = activePlan else { return }
        plan.fitWindowSize = AUSizeFitFilter.windowSize(container: container, rootViewController: rootViewController)
        plan.fitWidth = space.width
        let breakpoint = space.width > 0 ? AUSizeFitFilter.breakpointValue(for: space) : nil
        let changed = breakpoint != plan.fitBreakpoint
        plan.fitBreakpoint = breakpoint
        activePlan = plan
        guard changed else { return }
        slotTargeting.setSdk(Self.sizeKeyValues(fitBreakpoint: breakpoint, sizeMapping: plan.sizeMappingValue)
            .merging(mediationKeyValues) { $1 })
        if let request {
            var targeting = request.customTargeting ?? [:]
            targeting["au_bp"] = breakpoint
            request.customTargeting = targeting
        }
        AULogEvent.logDebug("[AURemoteConfigBannerView] \(adConfigId): slot measured \(space.width) wide — au_bp=\(breakpoint ?? "none")")
    }

    /// The sizes the GAM request sends (`sz`). `validAdSizes` is the whole list: Google does not add
    /// the banner's own `adSize` to it, so an adaptive size that lives only in `adSize` never
    /// reached GAM (requests showed the fixed sizes only). With adaptive banners on, the adaptive
    /// size goes first and the fixed sizes stay, so Prebid and direct line items on them keep
    /// matching; `includeReservationSizes: false` sends the adaptive size alone, as on Android.
    internal static func requestSizes(
        adaptiveSize: AdSize,
        gamConfig: RemoteAdConfiguration.GamConfig,
        includeFluid: Bool
    ) -> [NSValue] {
        let reservationSizes = gamConfig.adSizes
            .compactMap { CGSize.from(string: $0) }
            .map { nsValue(for: adSizeFor(cgSize: $0)) }
        let sizes: [NSValue]
        if let adaptive = gamConfig.adaptiveBannerConfig, adaptive.enabled {
            sizes = [nsValue(for: adaptiveSize)]
                + (adaptive.includeReservationSizes == false ? [] : reservationSizes)
        } else {
            sizes = reservationSizes
        }
        return sizes + (includeFluid ? [nsValue(for: AdSizeFluid)] : [])
    }

    /// Resolved lazy loading: the ad config, then ``defaultLazyLoad``.
    internal func resolvedLazyLoad(for remoteConfig: RemoteAdConfiguration) -> Bool {
        !galleryMode && !loadsEagerly && (remoteConfig.config.lazyLoad ?? Self.defaultLazyLoad)
    }

    /// Resolved prefetch margin in points: the ad config's `prefetchDistanceDp`, else 200. The
    /// backend sends `null` for placements nobody tuned, and released SDKs read that as 200 too;
    /// `0` turns prefetch off on every version.
    internal func resolvedPrefetchMarginPoints(for remoteConfig: RemoteAdConfiguration) -> CGFloat {
        CGFloat(remoteConfig.config.prefetchDistancePt ?? Self.defaultPrefetchDistancePt)
    }

    private static let defaultPrefetchDistancePt = 200

    /// Clear distance and refresh on return, resolved from the ad config.
    internal struct SlotDistanceSettings: Equatable {
        /// The effective prefetch distance (points, ≥ 0).
        let prefetch: CGFloat
        /// What counts as "back" for refresh on return: `refreshOnReturnDistanceDp`, else `prefetch`.
        let returnDistance: CGFloat
        /// `clearDistanceDp` when valid, else `nil` (off).
        let clear: CGFloat?
        /// `refreshOnReturnMinSeconds`; `nil` = off.
        let refreshOnReturnMinSeconds: TimeInterval?

        var isActive: Bool { clear != nil || refreshOnReturnMinSeconds != nil }
    }

    /// `nil` when neither feature is on. Both are off in gallery mode (which has its own page
    /// logic). A clear needs lazy loading: an eager placement (`lazyLoad: false`, what anchor and
    /// sticky placements use) would be rebuilt with nothing to bring its ad back. A clear distance
    /// that is not beyond both the prefetch and the return distance would clear a slot that is
    /// about to load or refresh. Either way the clear distance is ignored (`config-invalid`), as on
    /// Android. Refresh on return works for eager placements too.
    internal func resolvedSlotDistanceSettings(
        for remoteConfig: RemoteAdConfiguration, log: Bool = false
    ) -> SlotDistanceSettings? {
        guard !galleryMode else { return nil }
        let config = remoteConfig.config
        let prefetch = max(0, resolvedPrefetchMarginPoints(for: remoteConfig))
        let returnDistance = config.refreshOnReturnDistancePt.map { CGFloat($0) } ?? prefetch
        var clear = config.clearDistancePt.map { CGFloat($0) }
        if let value = clear,
           !(resolvedLazyLoad(for: remoteConfig) && value > prefetch && value > returnDistance) {
            if log {
                AUDiagnostics.log("slot", "config-invalid", [
                    ("slot", adConfigId), ("clearDistanceDp", Int(value)),
                    ("prefetchDistanceDp", Int(prefetch)), ("returnDistanceDp", Int(returnDistance)),
                ])
            }
            clear = nil
        }
        let settings = SlotDistanceSettings(
            prefetch: prefetch, returnDistance: returnDistance, clear: clear,
            refreshOnReturnMinSeconds: config.refreshOnReturnMinSeconds
        )
        return settings.isActive ? settings : nil
    }

    // MARK: - Clear distance and refresh on return

    /// Watches the banner's distance to the visible area when either feature is on; otherwise
    /// installs nothing, and the banner measures nothing.
    private func installSlotDistance(
        _ settings: SlotDistanceSettings?, on banner: AUBannerView, generation: Int
    ) {
        guard let settings else { return }
        banner.returnRefreshMinSeconds = settings.refreshOnReturnMinSeconds
        banner.returnRefreshOffscreen = settings.returnDistance > 0
        slotZones = AUSlotDistanceZones(returnDistance: settings.returnDistance, clearDistance: settings.clear)
        banner.distanceObserver = { [weak self, weak banner] distance in
            guard let self, let banner, self.loadGeneration == generation else { return }
            self.slotDistanceChanged(distance, banner: banner, generation: generation)
        }
    }

    private func slotDistanceChanged(_ distance: CGFloat, banner: AUBannerView, generation: Int) {
        // Only while the slot's page is the one in front: a page away (or leaving) and a backgrounded
        // app have their own release and recovery.
        guard banner.screenActive, !banner.holdPending, !banner.refreshController.isDestroyed,
              !Audienzz.shared.isAppBackgrounded, var zones = slotZones else { return }
        // Something to clear once the slot has started loading: an auction or a creative. Not
        // while a clear waits for confirmation, which re-arms itself if it stands down.
        if banner.initialLoadRequested, !zones.clearArmed, !clearConfirmPending { zones.armClear() }
        // Each creative's own first approach is not a return.
        if banner.creativeLoadedAt != zonesCreativeLoadedAt {
            zonesCreativeLoadedAt = banner.creativeLoadedAt
            zones.creativeLoaded()
        }
        let edges = zones.update(distance: distance)
        slotZones = zones
        for edge in edges {
            switch edge {
            case .returned:
                banner.slotReturned()
            case .leftReturn:
                banner.slotLeftReturnDistance()
            case .exceededClear:
                confirmClear(banner: banner, generation: generation)
            }
        }
    }

    /// How long a slot has to stay beyond the clear distance before it is cleared. A page's first
    /// layout pass or a navigation transition can put a slot far away for a moment (seen on a demo
    /// screen: both slots measured 6393 pt away while it was pushed, one of them ending up on
    /// screen). Clearing is not urgent, so it is confirmed against the geometry a moment later.
    internal var clearConfirmDelay: TimeInterval = 0.5
    private var clearConfirmPending = false
    /// The creative ``slotZones`` last saw (`AUBannerView.creativeLoadedAt`).
    private var zonesCreativeLoadedAt: TimeInterval?

    /// Re-measures after ``clearConfirmDelay`` and clears only if the slot is still beyond the
    /// clear distance on an active page; otherwise the clear is re-armed. Also keeps the rebuild
    /// out of the banner's own visibility evaluation, which must not see itself retired halfway.
    private func confirmClear(banner: AUBannerView, generation: Int) {
        clearConfirmPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + clearConfirmDelay) { [weak self, weak banner] in
            guard let self, self.loadGeneration == generation else { return }
            self.clearConfirmPending = false
            guard let banner, let clearDistance = self.slotZones?.clearDistance else { return }
            let distance = banner.currentDistanceToVisibleArea()
            // Hidden or detached (infinite) is no information: a hidden slot is never cleared.
            guard distance.isFinite, distance > clearDistance, banner.screenActive, !banner.holdPending,
                  !banner.refreshController.isDestroyed, !Audienzz.shared.isAppBackgrounded else {
                self.slotZones?.armClear()
                return
            }
            self.resetSlot(distance: distance)
        }
    }

    /// Clear: destroys the banner (its GAM view goes with it, which ends OMID) and builds a fresh,
    /// unloaded one in its place at the size the slot showed, with the same ad config and
    /// ``requestContext``. Nothing is requested until the new banner's own lazy trigger fires
    /// (back within the prefetch distance); that first auction continues the slot.
    @MainActor
    internal func resetSlot(distance: CGFloat) {
        guard var plan = activePlan, let banner = bannerView, plan.container != nil,
              plan.rootViewController != nil else { return }
        // Same keys as Android; an infinite distance (hidden, detached) is left out.
        AUDiagnostics.log("slot", "clear", [
            ("slot", adConfigId),
            ("distanceDp", distance.isFinite ? Int(distance) : nil),
            ("ageMs", banner.creativeLoadedAt.map { Int((banner.uptime() - $0) * 1000) }),
        ])
        if slotSize.width > 0, slotSize.height > 0 { plan.initialLayoutSize = slotSize }
        retireCurrentBanner(reason: "cleared")
        build(plan, continuesSlot: true)
    }

    /// Remote-config banners defer their auction until the slot approaches the viewport unless the
    /// ad config asks otherwise.
    ///
    /// This was briefly flipped to eager. That made every mounted placement auction on `load(...)`
    /// regardless of position, so a publisher opening an article bought fills for below-fold slots
    /// the reader might never approach — responses that can never become impressions, which is the
    /// delivery pattern we are trying to reduce, not create. Eager remains available per placement
    /// (`lazyLoad: false` on the ad config) for slots that are always on screen.
    internal static let defaultLazyLoad = true
}

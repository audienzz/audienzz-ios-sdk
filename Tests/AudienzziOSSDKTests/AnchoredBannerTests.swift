import XCTest
import UIKit
import GoogleMobileAds
@testable import AudienzziOSSDK

/// ANCHORED adaptive type → large anchored size; collapsible extras; AUAnchoredBannerView pinning.
@MainActor
final class AnchoredBannerTests: AudienzzLifecycleTestCase {
    private var window: UIWindow!
    private var host: UIViewController!
    private var anchor: AUAnchoredBannerView?
    private var owner: AURemoteConfigBannerView?

    private func makeConfig(type: String, anchorConfig: String? = nil, adaptiveExtra: String = "") throws -> RemoteAdConfiguration {
        let anchorField = anchorConfig.map { ",\"anchorConfig\":\($0)" } ?? ""
        return try JSONDecoder().decode(RemoteAdConfiguration.self, from: Data("""
        {"id":"anchor"\(anchorField), "config":{"adType":"banner","lazyLoad":false},
         "gamConfig":{"adUnitPath":"/test/anchor","adSizes":["320x50"],
           "adaptiveBannerConfig":{"enabled":true,"type":"\(type)","widthStrategy":"FULL_WIDTH"\(adaptiveExtra)}},
         "prebidConfig":{"placementId":"","adSizes":[]}}
        """.utf8))
    }

    private func install(type: String, anchorConfig: String? = nil, adaptiveExtra: String = "") throws {
        let config = try makeConfig(type: type, anchorConfig: anchorConfig, adaptiveExtra: adaptiveExtra)
        AudienzzRemoteConfig.shared.setAdUnitConfigsForTesting([config])
        makeHost()
    }

    private func makeHost() {
        host = UIViewController()
        window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = host
        window.isHidden = false
        host.view.layoutIfNeeded()
        Audienzz.shared.pageImpression(host)
    }

    override func tearDown() {
        MainActor.assumeIsolated {
            AUAnchoredBannerView.resetClosedForSession()
            AUAnchoredBannerView.resetCollapsibleCapForSession()
            anchor?.detach(); owner?.destroy()
            window?.isHidden = true
            anchor = nil; owner = nil; window = nil; host = nil
            AudienzzRemoteConfig.shared.setAdUnitConfigsForTesting(nil)
        }
        super.tearDown()
    }

    /// Loads through a plain owner and returns the GAM view + request handed to Google.
    private func loadOwner(type: String, collapsible: String? = nil, adaptiveExtra: String = "") throws -> (AdManagerBannerView, Request) {
        try install(type: type, adaptiveExtra: adaptiveExtra)
        let container = UIView(frame: CGRect(x: 0, y: 700, width: 390, height: 100))
        host.view.addSubview(container)
        let o = AURemoteConfigBannerView(adConfigId: "anchor")
        o.collapsiblePlacement = collapsible
        owner = o
        var got: (AdManagerBannerView, Request)?
        let requested = expectation(description: "reaches Google")
        o.loadGoogle = { view, req in got = (view, req); requested.fulfill() }
        o.load(in: container, rootViewController: host)
        let banner = try XCTUnwrap(container.subviews.compactMap { $0 as? AUBannerView }.first)
        banner.refreshVisibilityNow()
        wait(for: [requested], timeout: 2)
        return try XCTUnwrap(got)
    }

    func testAnchoredTypeRequestsLargeAnchoredSize() throws {
        let (google, _) = try loadOwner(type: "ANCHORED")
        XCTAssertEqual(google.adSize.size, largeAnchoredAdaptiveBanner(width: 390).size)
    }

    func testInlineTypeIsUnchanged() throws {
        let (google, _) = try loadOwner(type: "INLINE")
        XCTAssertNotEqual(google.adSize.size, largeAnchoredAdaptiveBanner(width: 390).size)
    }

    func testCollapsibleAddsExtras() throws {
        let (_, request) = try loadOwner(type: "ANCHORED", collapsible: "bottom")
        let extras = try XCTUnwrap(request.adNetworkExtras(for: Extras.self) as? Extras)
        XCTAssertEqual(extras.additionalParameters?["collapsible"] as? String, "bottom")
        XCTAssertNotNil(extras.additionalParameters?["collapsible_request_id"])
    }

    func testNoCollapsibleByDefault() throws {
        let (_, request) = try loadOwner(type: "ANCHORED")
        XCTAssertNil(request.adNetworkExtras(for: Extras.self))
    }

    func testAnchorPinsToBottomAndInsetsHost() throws {
        try install(type: "ANCHORED")
        let a = AUAnchoredBannerView(adConfigId: "anchor")
        a.banner.loadGoogle = { _, _ in }
        anchor = a
        a.attach(to: host)
        host.view.layoutIfNeeded()
        // Hidden until the first ad: the slot is reserved, but no bar, tab or inset yet.
        XCTAssertTrue(a.isEmpty)
        XCTAssertEqual(host.additionalSafeAreaInsets.bottom, 0, accuracy: 0.5)
        XCTAssertFalse(a.isUserInteractionEnabled)
        XCTAssertFalse(a.subviews.contains { $0 is UIButton && !$0.isHidden })
        XCTAssertGreaterThan(a.frame.height, 0, "the slot stays measurable for the viewport gate")
        a.eventsForTesting.bannerViewDidReceiveAd(AdManagerBannerView(adSize: AdSizeBanner))
        host.view.layoutIfNeeded()
        let expected = largeAnchoredAdaptiveBanner(width: 390).size.height
        XCTAssertEqual(a.frame.height, expected, accuracy: 0.5)
        XCTAssertEqual(a.frame.maxY, host.view.bounds.maxY - (host.view.safeAreaInsets.bottom - expected - AUAnchoredBannerView.tabHeight), accuracy: 0.5)
        let tab = AUAnchoredBannerView.tabHeight
        XCTAssertEqual(host.additionalSafeAreaInsets.bottom, expected + tab, accuracy: 0.5)
        a.detach()
        XCTAssertEqual(host.additionalSafeAreaInsets.bottom, 0, accuracy: 0.5)
        XCTAssertNil(a.superview)
    }

    func testCollapseHidesBannerAndShrinksInset() throws {
        try install(type: "ANCHORED")
        let a = AUAnchoredBannerView(adConfigId: "anchor")
        a.banner.loadGoogle = { _, _ in }
        anchor = a
        var reported: [Bool] = []
        a.onCollapseChanged = { reported.append($0) }
        a.attach(to: host)
        a.eventsForTesting.bannerViewDidReceiveAd(AdManagerBannerView(adSize: AdSizeBanner))
        let tab = AUAnchoredBannerView.tabHeight
        let expected = largeAnchoredAdaptiveBanner(width: 390).size.height

        a.setCollapsed(true, animated: false)
        host.view.layoutIfNeeded()
        XCTAssertTrue(a.isCollapsed)
        XCTAssertEqual(a.frame.height, 0, accuracy: 0.5)
        XCTAssertEqual(host.additionalSafeAreaInsets.bottom, tab, accuracy: 0.5)

        a.setCollapsed(false, animated: false)
        host.view.layoutIfNeeded()
        XCTAssertEqual(a.frame.height, expected, accuracy: 0.5)
        XCTAssertEqual(host.additionalSafeAreaInsets.bottom, expected + tab, accuracy: 0.5)
        XCTAssertEqual(reported, [true, false])
    }

    func testNoTabMeansNoTabInset() throws {
        try install(type: "ANCHORED")
        let a = AUAnchoredBannerView(adConfigId: "anchor")
        a.banner.loadGoogle = { _, _ in }
        a.showsCollapseTab = false
        anchor = a
        a.attach(to: host)
        a.eventsForTesting.bannerViewDidReceiveAd(AdManagerBannerView(adSize: AdSizeBanner))
        XCTAssertEqual(host.additionalSafeAreaInsets.bottom, largeAnchoredAdaptiveBanner(width: 390).size.height, accuracy: 0.5)
    }

    func testCloseRemovesAndStaysClosedForSession() throws {
        try install(type: "ANCHORED")
        let a = AUAnchoredBannerView(adConfigId: "anchor")
        a.banner.loadGoogle = { _, _ in }
        a.controlStyle = .close
        anchor = a
        let closed = expectation(description: "onClose")
        a.onClose = { closed.fulfill() }
        a.attach(to: host)
        XCTAssertNotNil(a.superview)
        a.close()
        wait(for: [closed], timeout: 2)
        XCTAssertNil(a.superview)
        XCTAssertEqual(host.additionalSafeAreaInsets.bottom, 0, accuracy: 0.5)
        XCTAssertTrue(a.isClosedForSession)

        // Same ad config again on a new screen: stays hidden.
        let b = AUAnchoredBannerView(adConfigId: "anchor")
        b.banner.loadGoogle = { _, _ in XCTFail("closed anchor must not request") }
        b.attach(to: host)
        XCTAssertNil(b.superview)
        XCTAssertEqual(host.additionalSafeAreaInsets.bottom, 0, accuracy: 0.5)
    }

    func testNoneStyleHasNoTab() throws {
        try install(type: "ANCHORED")
        let a = AUAnchoredBannerView(adConfigId: "anchor")
        a.banner.loadGoogle = { _, _ in }
        a.controlStyle = .none
        anchor = a
        a.attach(to: host)
        a.eventsForTesting.bannerViewDidReceiveAd(AdManagerBannerView(adSize: AdSizeBanner))
        XCTAssertFalse(a.subviews.contains { $0 is UIButton && !$0.isHidden })
        XCTAssertEqual(host.additionalSafeAreaInsets.bottom, largeAnchoredAdaptiveBanner(width: 390).size.height, accuracy: 0.5)
    }

    func testRegisterAdConfigsAddsAndReplaces() throws {
        AudienzzRemoteConfig.shared.setAdUnitConfigsForTesting(nil)
        let one = """
        {"id":7,"config":{"adType":"banner"},"gamConfig":{"adUnitPath":"/a","adSizes":["320x50"]},
         "prebidConfig":{"placementId":"","adSizes":[]},"anchorConfig":{"position":"TOP"}}
        """
        XCTAssertEqual(AudienzzRemoteConfig.shared.registerAdConfigs(json: Data(one.utf8)), 1)
        XCTAssertEqual(AudienzzRemoteConfig.shared.remoteConfig(for: "7")?.anchorConfig?.position, "TOP")

        // An array; the same id replaces the earlier config.
        let list = """
        [{"id":"7","config":{"adType":"banner"},"gamConfig":{"adUnitPath":"/b","adSizes":["320x50"]},
          "prebidConfig":{"placementId":"","adSizes":[]}},
         {"id":"8","config":{"adType":"banner"},"gamConfig":{"adUnitPath":"/c","adSizes":["320x50"]},
          "prebidConfig":{"placementId":"","adSizes":[]}}]
        """
        XCTAssertEqual(AudienzzRemoteConfig.shared.registerAdConfigs(json: Data(list.utf8)), 2)
        XCTAssertEqual(AudienzzRemoteConfig.shared.remoteConfig(for: "7")?.gamConfig.adUnitPath, "/b")
        XCTAssertNotNil(AudienzzRemoteConfig.shared.remoteConfig(for: "8"))

        XCTAssertEqual(AudienzzRemoteConfig.shared.registerAdConfigs(json: Data("{\"x\":1}".utf8)), 0)
        XCTAssertNotNil(AudienzzRemoteConfig.shared.remoteConfig(for: "8"))
    }

    func testRegisteredConfigStartsWaitingAnchor() throws {
        AudienzzRemoteConfig.shared.setAdUnitConfigsForTesting(nil)
        makeHost()
        let a = AUAnchoredBannerView(adConfigId: "anchor")
        a.banner.loadGoogle = { _, _ in }
        anchor = a
        a.attach(to: host)
        XCTAssertNil(a.superview, "nothing shows before the config is known")
        let json = """
        {"id":"anchor","config":{"adType":"banner","lazyLoad":false},
         "gamConfig":{"adUnitPath":"/test/anchor","adSizes":["320x50"]},
         "prebidConfig":{"placementId":"","adSizes":[]}}
        """
        AudienzzRemoteConfig.shared.registerAdConfigs(json: Data(json.utf8))
        XCTAssertTrue(a.superview === host.view)
    }

    func testHexParsing() {
        XCTAssertNil(UIColor(auHex: nil)); XCTAssertNil(UIColor(auHex: "")); XCTAssertNil(UIColor(auHex: "#12"))
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(auHex: "#FF000080")!.getRed(&r, green: &g, blue: &b, alpha: &a)
        XCTAssertEqual(r, 1, accuracy: 0.01); XCTAssertEqual(g, 0, accuracy: 0.01); XCTAssertEqual(a, 0.5, accuracy: 0.01)
        UIColor(auHex: "0f0")!.getRed(&r, green: &g, blue: &b, alpha: &a)
        XCTAssertEqual(g, 1, accuracy: 0.01); XCTAssertEqual(a, 1, accuracy: 0.01)
    }

    func testDynamicColorFollowsHostStyle() throws {
        let c = try XCTUnwrap(AUAnchoredBannerView.Appearance.dynamic(light: "#FFFFFF", dark: "#000000"))
        func white(_ style: UIUserInterfaceStyle) -> CGFloat {
            var w: CGFloat = 0, a: CGFloat = 0
            c.resolvedColor(with: UITraitCollection(userInterfaceStyle: style)).getWhite(&w, alpha: &a); return w
        }
        XCTAssertEqual(white(.light), 1, accuracy: 0.01)
        XCTAssertEqual(white(.dark), 0, accuracy: 0.01)
        // Light only → same in dark.
        let only = try XCTUnwrap(AUAnchoredBannerView.Appearance.dynamic(light: "#FFFFFF", dark: nil))
        var w: CGFloat = 0, a: CGFloat = 0
        only.resolvedColor(with: UITraitCollection(userInterfaceStyle: .dark)).getWhite(&w, alpha: &a)
        XCTAssertEqual(w, 1, accuracy: 0.01)
    }

    func testAppearanceIsApplied() throws {
        try install(type: "ANCHORED")
        let a = AUAnchoredBannerView(adConfigId: "anchor")
        a.banner.loadGoogle = { _, _ in }
        a.appearance.backgroundColor = .red
        a.appearance.tabIconColor = .blue
        anchor = a
        a.attach(to: host)
        let tab = try XCTUnwrap(a.subviews.compactMap { $0 as? UIButton }.first)
        XCTAssertEqual(tab.backgroundColor, .red)   // tab falls back to the bar color
        XCTAssertEqual(tab.tintColor, .blue)
        // the bar itself (backdrop) must take the color set after init
        XCTAssertTrue(a.subviews.contains { $0.backgroundColor == .red && !($0 is UIButton) })
    }

    func testRemoteAnchorConfigIsApplied() throws {
        try install(type: "ANCHORED", anchorConfig: """
        {"position":"BOTTOM","control":"CLOSE","colors":{"background":{"light":"#FF0000","dark":"#000000"},"icon":{"light":"#0000FF"}}}
        """)
        let a = AUAnchoredBannerView(adConfigId: "anchor")
        a.banner.loadGoogle = { _, _ in }
        anchor = a
        a.attach(to: host)
        XCTAssertEqual(a.controlStyle, .close)
        let tab = try XCTUnwrap(a.subviews.compactMap { $0 as? UIButton }.first)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, al: CGFloat = 0
        tab.backgroundColor!.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light)).getRed(&r, green: &g, blue: &b, alpha: &al)
        XCTAssertEqual(r, 1, accuracy: 0.01)
        tab.backgroundColor!.resolvedColor(with: UITraitCollection(userInterfaceStyle: .dark)).getRed(&r, green: &g, blue: &b, alpha: &al)
        XCTAssertEqual(r, 0, accuracy: 0.01)
    }

    func testAppValuesWinOverRemote() throws {
        try install(type: "ANCHORED", anchorConfig: """
        {"control":"CLOSE","colors":{"background":{"light":"#FF0000"}}}
        """)
        let a = AUAnchoredBannerView(adConfigId: "anchor")
        a.banner.loadGoogle = { _, _ in }
        a.controlStyle = .none
        a.appearance.backgroundColor = .green
        anchor = a
        a.attach(to: host)
        XCTAssertEqual(a.controlStyle, .none)
        XCTAssertEqual(a.appearance.backgroundColor, .green)
    }

    func testMalformedAnchorConfigDoesNotDropAdConfig() throws {
        try install(type: "ANCHORED", anchorConfig: "\"oops\"")
        XCTAssertNotNil(AudienzzRemoteConfig.shared.remoteConfig(for: "anchor"))
        XCTAssertNil(AudienzzRemoteConfig.shared.remoteConfig(for: "anchor")?.anchorConfig)
    }

    // MARK: - v2

    private func requestSizes(_ google: AdManagerBannerView) -> [CGSize] {
        (google.validAdSizes ?? []).map { adSizeFor(nsValue: $0).size }
    }

    /// `filled`: the first ad arrived (the bar, tab and inset only show from then on).
    private func attachedAnchor(filled: Bool = true, configure: (AUAnchoredBannerView) -> Void = { _ in }) throws -> AUAnchoredBannerView {
        try install(type: "ANCHORED")
        let a = AUAnchoredBannerView(adConfigId: "anchor")
        a.banner.loadGoogle = { _, _ in }
        configure(a)
        anchor = a
        a.attach(to: host)
        if filled { a.eventsForTesting.bannerViewDidReceiveAd(AdManagerBannerView(adSize: AdSizeBanner)) }
        host.view.layoutIfNeeded()
        return a
    }

    private var reserved: CGFloat { largeAnchoredAdaptiveBanner(width: 390).size.height }
    private var tabH: CGFloat { AUAnchoredBannerView.tabHeight }

    func testAnchoredRequestSendsAdaptiveSizeFirstPlusReservationSizes() throws {
        let (google, _) = try loadOwner(type: "ANCHORED")
        XCTAssertEqual(requestSizes(google), [largeAnchoredAdaptiveBanner(width: 390).size, CGSize(width: 320, height: 50)])
    }

    func testAnchoredWithoutReservationSizesSendsAdaptiveOnly() throws {
        let (google, _) = try loadOwner(type: "ANCHORED", adaptiveExtra: ",\"includeReservationSizes\":false")
        XCTAssertEqual(requestSizes(google), [largeAnchoredAdaptiveBanner(width: 390).size])
    }

    /// Inline adaptive follows the same rule (ios#76): its adaptive size first, never the large
    /// anchored size.
    func testInlineRequestSendsItsInlineSizeNotTheAnchoredOne() throws {
        let (google, _) = try loadOwner(type: "INLINE")
        let sizes = requestSizes(google)
        XCTAssertEqual(sizes.count, 2)
        XCTAssertEqual(sizes.first?.width, 390)
        XCTAssertNotEqual(sizes.first, largeAnchoredAdaptiveBanner(width: 390).size)
        XCTAssertEqual(sizes.last, CGSize(width: 320, height: 50))
    }

    /// viewDidAppear → attach, detach on leave, attach again on return: one tap still collapses.
    func testTabTogglesOnceAfterReattach() throws {
        let a = try attachedAnchor()
        a.detach()
        a.attach(to: host)
        let tab = try XCTUnwrap(a.subviews.compactMap { $0 as? UIButton }.first)
        tab.sendActions(for: .touchUpInside)
        XCTAssertTrue(a.isCollapsed)
        tab.sendActions(for: .touchUpInside)
        XCTAssertFalse(a.isCollapsed)
    }

    func testReattachDoesNotStackConstraints() throws {
        let a = try attachedAnchor()
        let before = a.constraints.count
        a.detach(); a.attach(to: host)
        a.detach(); a.attach(to: host)
        XCTAssertEqual(a.constraints.count, before)
    }

    /// Attached in viewDidLoad (no window, no safe area yet): ends up above the home indicator.
    func testAttachBeforeSafeAreaIsKnown() throws {
        AudienzzRemoteConfig.shared.setAdUnitConfigsForTesting([try makeConfig(type: "ANCHORED")])
        host = UIViewController()
        let a = AUAnchoredBannerView(adConfigId: "anchor")
        a.banner.loadGoogle = { _, _ in }
        a.controlStyle = .none
        anchor = a
        _ = host.view
        a.attach(to: host)
        window = UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = host
        window.isHidden = false
        host.view.layoutIfNeeded()
        a.eventsForTesting.bannerViewDidReceiveAd(AdManagerBannerView(adSize: AdSizeBanner))
        host.view.layoutIfNeeded()
        let system = window.safeAreaInsets.bottom
        XCTAssertGreaterThan(system, 0, "needs a simulator with a home indicator")
        XCTAssertEqual(a.frame.maxY, host.view.bounds.maxY - system, accuracy: 0.5)
        XCTAssertEqual(host.view.safeAreaInsets.bottom, system + a.frame.height, accuracy: 0.5)
    }

    /// Tab bar (or any later system inset change): the anchor moves with the safe area.
    func testFollowsSystemInsetChanges() throws {
        let a = try attachedAnchor()
        let system = host.view.safeAreaInsets.bottom - host.additionalSafeAreaInsets.bottom
        // Stand-in for a tab bar: the app adds 49 pt of its own.
        host.additionalSafeAreaInsets.bottom += 49
        host.view.layoutIfNeeded()
        XCTAssertEqual(a.frame.maxY, host.view.bounds.maxY - system - 49, accuracy: 0.5)
        XCTAssertEqual(host.additionalSafeAreaInsets.bottom - 49, reserved + tabH, accuracy: 0.5)
    }

    func testWaitsForConfigThenLoads() throws {
        AudienzzRemoteConfig.shared.setAdUnitConfigsForTesting(nil)
        makeHost()
        let a = AUAnchoredBannerView(adConfigId: "anchor")
        a.banner.loadGoogle = { _, _ in }
        anchor = a
        a.attach(to: host)
        XCTAssertNil(a.superview, "nothing shows before the config")
        XCTAssertEqual(host.additionalSafeAreaInsets.bottom, 0, accuracy: 0.5)

        AudienzzRemoteConfig.shared.setAdUnitConfigsForTesting([
            try makeConfig(type: "ANCHORED", anchorConfig: "{\"control\":\"CLOSE\"}")
        ])
        host.view.layoutIfNeeded()
        XCTAssertNotNil(a.superview)
        XCTAssertEqual(a.controlStyle, .close, "anchorConfig applied once the config arrives")
        a.eventsForTesting.bannerViewDidReceiveAd(AdManagerBannerView(adSize: AdSizeBanner))
        XCTAssertEqual(host.additionalSafeAreaInsets.bottom, reserved + tabH, accuracy: 0.5)
        func banners(_ v: UIView) -> [AUBannerView] { v.subviews.flatMap { ($0 as? AUBannerView).map { [$0] } ?? banners($0) } }
        XCTAssertEqual(banners(a).count, 1, "banner built")
    }

    func testDetachWhileWaitingStopsListening() throws {
        AudienzzRemoteConfig.shared.setAdUnitConfigsForTesting(nil)
        makeHost()
        let a = AUAnchoredBannerView(adConfigId: "anchor")
        anchor = a
        a.attach(to: host)
        a.detach()
        AudienzzRemoteConfig.shared.setAdUnitConfigsForTesting([try makeConfig(type: "ANCHORED")])
        XCTAssertNil(a.superview)
        XCTAssertEqual(host.additionalSafeAreaInsets.bottom, 0, accuracy: 0.5)
    }

    func testFirstNoFillHidesBarThenFillRestoresIt() throws {
        let a = try attachedAnchor(filled: false)
        let gam = AdManagerBannerView(adSize: AdSizeBanner)
        a.eventsForTesting.bannerView(gam, didFailToReceiveAdWithError: NSError(domain: "t", code: 1))
        XCTAssertTrue(a.isEmpty)
        XCTAssertEqual(host.additionalSafeAreaInsets.bottom, 0, accuracy: 0.5)
        XCTAssertFalse(a.isUserInteractionEnabled, "empty slot lets touches through")
        XCTAssertFalse(a.subviews.contains { $0 is UIButton && !$0.isHidden })
        XCTAssertEqual(a.frame.height, reserved, accuracy: 0.5, "slot kept so a refresh can still run")

        a.eventsForTesting.bannerViewDidReceiveAd(gam)
        XCTAssertFalse(a.isEmpty)
        XCTAssertEqual(host.additionalSafeAreaInsets.bottom, reserved + tabH, accuracy: 0.5)
        XCTAssertTrue(a.isUserInteractionEnabled)
    }

    func testFailedRefreshAfterFillKeepsBar() throws {
        let a = try attachedAnchor()
        let gam = AdManagerBannerView(adSize: AdSizeBanner)
        a.eventsForTesting.bannerViewDidReceiveAd(gam)
        a.eventsForTesting.bannerView(gam, didFailToReceiveAdWithError: NSError(domain: "t", code: 1))
        XCTAssertFalse(a.isEmpty)
        XCTAssertEqual(host.additionalSafeAreaInsets.bottom, reserved + tabH, accuracy: 0.5)
    }

    func testDelegateIsForwarded() throws {
        final class Spy: NSObject, GoogleMobileAds.BannerViewDelegate {
            var received = 0, failed = 0
            func bannerViewDidReceiveAd(_ bannerView: BannerView) { received += 1 }
            func bannerView(_ bannerView: BannerView, didFailToReceiveAdWithError error: Error) { failed += 1 }
        }
        let spy = Spy()
        let a = try attachedAnchor(filled: false) { $0.delegate = spy }
        let gam = AdManagerBannerView(adSize: AdSizeBanner)
        a.eventsForTesting.bannerView(gam, didFailToReceiveAdWithError: NSError(domain: "t", code: 1))
        a.eventsForTesting.bannerViewDidReceiveAd(gam)
        XCTAssertEqual(spy.failed, 1)
        XCTAssertEqual(spy.received, 1)
    }

    func testPublisherSizeHandlerIsChainedAndRestored() throws {
        var heard: [CGSize] = []
        let a = try attachedAnchor { $0.banner.onAdSizeChanged = { heard.append($0) } }
        a.banner.onAdSizeChanged?(CGSize(width: 320, height: 50))
        host.view.layoutIfNeeded()
        XCTAssertEqual(heard, [CGSize(width: 320, height: 50)])
        XCTAssertEqual(a.frame.height, 50, accuracy: 0.5, "slot shrinks to the creative")
        XCTAssertEqual(host.additionalSafeAreaInsets.bottom, 50 + tabH, accuracy: 0.5)

        a.detach()
        a.banner.onAdSizeChanged?(CGSize(width: 1, height: 1))
        XCTAssertEqual(heard.count, 2, "publisher handler back in place after detach")
    }

    func testCollapsibleHidesOurCollapseTab() throws {
        let a = try attachedAnchor { $0.collapsible = true }
        XCTAssertFalse(a.subviews.contains { $0 is UIButton && !$0.isHidden })
        XCTAssertEqual(host.additionalSafeAreaInsets.bottom, reserved, accuracy: 0.5)
    }

    func testCollapsibleKeepsCloseTab() throws {
        let a = try attachedAnchor { $0.collapsible = true; $0.controlStyle = .close }
        XCTAssertTrue(a.subviews.contains { $0 is UIButton && !$0.isHidden })
    }

    /// 44 pt touch target, grown away from the ad only.
    func testTabTouchAreaIs44ptAndStaysOffTheAd() throws {
        let a = try attachedAnchor()
        let tab = try XCTUnwrap(a.subviews.compactMap { $0 as? UIButton }.first)
        let x = tab.frame.midX
        XCTAssertTrue(a.hitTest(CGPoint(x: x, y: -40), with: nil) === tab, "44 pt above the bar edge")
        XCTAssertFalse(a.hitTest(CGPoint(x: x, y: 5), with: nil) === tab, "inside the ad stays the ad's")
    }

    /// Landscape on a notched phone: the ad is sized and placed inside the horizontal safe area.
    func testAdUsesHorizontalSafeArea() throws {
        try install(type: "ANCHORED")
        host.additionalSafeAreaInsets = UIEdgeInsets(top: 0, left: 44, bottom: 0, right: 44)
        host.view.layoutIfNeeded()
        let a = AUAnchoredBannerView(adConfigId: "anchor")
        var requested: AdManagerBannerView?
        a.banner.loadGoogle = { view, _ in requested = view }
        anchor = a
        a.attach(to: host)
        host.view.layoutIfNeeded()
        XCTAssertEqual(a.frame.width, 390, accuracy: 0.5, "bar spans the screen")
        func banners(_ v: UIView) -> [AUBannerView] { v.subviews.flatMap { ($0 as? AUBannerView).map { [$0] } ?? banners($0) } }
        let inner = try XCTUnwrap(banners(a).first)
        inner.refreshVisibilityNow()
        let exp = expectation(description: "google"); DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { exp.fulfill() }
        wait(for: [exp], timeout: 2)
        XCTAssertEqual(try XCTUnwrap(requested).adSize.size.width, 302, accuracy: 0.5)
        let tab = try XCTUnwrap(a.subviews.compactMap { $0 as? UIButton }.first)
        XCTAssertEqual(tab.frame.maxX, 390 - 44 - 12, accuracy: 0.5)
    }

    // MARK: - Collapsible frequency cap

    private var visibleTab: Bool { anchor?.subviews.contains { $0 is UIButton && !$0.isHidden } ?? false }

    private func collapsibleAnchor(max: Int = 0, interval: Int = 0, fillIsCollapsible: Bool = true) throws -> AUAnchoredBannerView {
        try attachedAnchor(filled: false) {
            $0.collapsible = true
            $0.collapsibleMaxPerSession = max
            $0.collapsibleMinIntervalSeconds = interval
            $0.isCollapsibleFill = { _ in fillIsCollapsible }
        }
    }

    private func fill(_ a: AUAnchoredBannerView) {
        a.eventsForTesting.bannerViewDidReceiveAd(AdManagerBannerView(adSize: AdSizeBanner))
    }

    private func reattach(_ a: AUAnchoredBannerView) {
        a.detach()
        a.attach(to: host)
        host.view.layoutIfNeeded()
    }

    func testNoCapKeepsAskingForCollapsible() throws {
        let a = try collapsibleAnchor()
        for _ in 0..<3 { fill(a); reattach(a) }
        XCTAssertTrue(a.requestsCollapsible)
        XCTAssertEqual(a.banner.collapsiblePlacement, "bottom")
    }

    func testMaxPerSessionTurnsLaterLoadsIntoNormalAnchor() throws {
        let a = try collapsibleAnchor(max: 1)
        XCTAssertTrue(a.requestsCollapsible)
        XCTAssertEqual(a.banner.collapsiblePlacement, "bottom")
        XCTAssertFalse(visibleTab, "Google's chevron, not ours")
        fill(a)
        reattach(a)
        fill(a)
        XCTAssertFalse(a.requestsCollapsible)
        XCTAssertNil(a.banner.collapsiblePlacement)
        XCTAssertTrue(visibleTab, "capped load is a normal anchor with our collapse tab")
        XCTAssertEqual(host.additionalSafeAreaInsets.bottom, reserved + tabH, accuracy: 0.5)
    }

    func testRefreshFillsOfOneLoadCountOnce() throws {
        let a = try collapsibleAnchor(max: 2)
        fill(a); fill(a); fill(a)
        reattach(a)
        XCTAssertTrue(a.requestsCollapsible, "one load = one expansion")
        fill(a)
        reattach(a)
        XCTAssertFalse(a.requestsCollapsible)
    }

    func testNonCollapsibleFillDoesNotCount() throws {
        let a = try collapsibleAnchor(max: 1, fillIsCollapsible: false)
        fill(a)
        reattach(a)
        XCTAssertTrue(a.requestsCollapsible)
    }

    func testMinIntervalBetweenExpansions() throws {
        var now = Date(timeIntervalSince1970: 1_000)
        CollapsibleCap.now = { now }
        let a = try collapsibleAnchor(interval: 60)
        fill(a)
        now += 59
        reattach(a)
        XCTAssertFalse(a.requestsCollapsible)
        fill(a)   // a normal anchor's fill must not restart the interval
        now += 2
        reattach(a)
        XCTAssertTrue(a.requestsCollapsible)
    }

    func testCapIsPerAdConfigAndResettable() throws {
        _ = try collapsibleAnchor(max: 1)
        CollapsibleCap.record("anchor")
        XCTAssertFalse(CollapsibleCap.allows("anchor", maxPerSession: 1, minIntervalSeconds: 0))
        XCTAssertTrue(CollapsibleCap.allows("other", maxPerSession: 1, minIntervalSeconds: 0))
        AUAnchoredBannerView.resetCollapsibleCapForSession()
        XCTAssertTrue(CollapsibleCap.allows("anchor", maxPerSession: 1, minIntervalSeconds: 0))
    }

    func testRemoteCapIsAppliedAndAppValueWins() throws {
        try install(type: "ANCHORED", anchorConfig: """
        {"collapsible":true,"collapsibleMaxPerSession":2,"collapsibleMinIntervalSeconds":300}
        """)
        let a = AUAnchoredBannerView(adConfigId: "anchor")
        a.banner.loadGoogle = { _, _ in }
        a.collapsibleMinIntervalSeconds = 0
        anchor = a
        a.attach(to: host)
        XCTAssertTrue(a.requestsCollapsible)
        XCTAssertEqual(a.collapsibleMaxPerSession, 2)
        XCTAssertEqual(a.collapsibleMinIntervalSeconds, 0, "app value wins")
    }

    func testCapDecisionIsReEvaluatedOnWidthReload() throws {
        let a = try collapsibleAnchor(max: 1)
        fill(a)
        host.additionalSafeAreaInsets.left += 40
        host.view.layoutIfNeeded()
        let exp = expectation(description: "reload"); DispatchQueue.main.async { exp.fulfill() }
        wait(for: [exp], timeout: 1)
        XCTAssertFalse(a.requestsCollapsible, "a new request id after rotation would expand again")
        XCTAssertNil(a.banner.collapsiblePlacement)
    }

    // MARK: - closeDuration / show triggers

    func testParseDuration() {
        XCTAssertEqual(AUAnchoredBannerView.parseDuration("30m"), 1800)
        XCTAssertEqual(AUAnchoredBannerView.parseDuration("24h"), 86400)
        XCTAssertEqual(AUAnchoredBannerView.parseDuration("7d"), 604800)
        XCTAssertNil(AUAnchoredBannerView.parseDuration("soon"))
        XCTAssertNil(AUAnchoredBannerView.parseDuration("0h"))
    }

    func testPageCloseShowsAgainOnNextAttach() throws {
        try install(type: "ANCHORED", anchorConfig: #"{"control":"CLOSE","closeDuration":"PAGE"}"#)
        let a = AUAnchoredBannerView(adConfigId: "anchor"); anchor = a
        a.attach(to: host)
        let closed = expectation(description: "closed"); a.onClose = { closed.fulfill() }
        a.close(); wait(for: [closed], timeout: 2)
        XCTAssertFalse(a.isClosedForSession)
        a.attach(to: host)
        XCTAssertNotNil(a.superview)
    }

    func testTimedCloseIsPersisted() throws {
        try install(type: "ANCHORED", anchorConfig: #"{"control":"CLOSE","closeDuration":"24h"}"#)
        let a = AUAnchoredBannerView(adConfigId: "anchor"); anchor = a
        a.attach(to: host)
        let closed = expectation(description: "closed"); a.onClose = { closed.fulfill() }
        a.close(); wait(for: [closed], timeout: 2)
        let until = try XCTUnwrap(UserDefaults.standard.object(forKey: "au_anchor_closed_until_anchor") as? Date)
        XCTAssertEqual(until.timeIntervalSinceNow, 86400, accuracy: 60)
        // A fresh view (as after an app restart) stays hidden.
        let b = AUAnchoredBannerView(adConfigId: "anchor")
        XCTAssertTrue(b.isClosedForSession)
        b.attach(to: host)
        XCTAssertNil(b.superview)
    }

    func testScrollTriggerWaitsForScroll() throws {
        try install(type: "ANCHORED", anchorConfig: #"{"showAfterScrollPoints":300}"#)
        let scroll = UIScrollView(frame: host.view.bounds)
        scroll.contentSize = CGSize(width: 390, height: 3000)
        host.view.addSubview(scroll)
        let a = AUAnchoredBannerView(adConfigId: "anchor"); anchor = a
        a.attach(to: host)
        XCTAssertNil(a.superview, "hidden until the user scrolls")
        scroll.contentOffset = CGPoint(x: 0, y: 100)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertNil(a.superview)
        scroll.contentOffset = CGPoint(x: 0, y: 320)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertNotNil(a.superview)
    }

    func testScrollTriggerWithoutScrollViewShowsImmediately() throws {
        try install(type: "ANCHORED", anchorConfig: #"{"showAfterScrollPoints":300}"#)
        let a = AUAnchoredBannerView(adConfigId: "anchor"); anchor = a
        a.attach(to: host)
        XCTAssertNotNil(a.superview)
    }

    func testDelayTrigger() throws {
        try install(type: "ANCHORED", anchorConfig: #"{"showAfterSeconds":0.2}"#)
        let a = AUAnchoredBannerView(adConfigId: "anchor"); anchor = a
        a.attach(to: host)
        XCTAssertNil(a.superview)
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        XCTAssertNotNil(a.superview)
    }

    func testDetachCancelsPendingTrigger() throws {
        try install(type: "ANCHORED", anchorConfig: #"{"showAfterSeconds":0.2}"#)
        let a = AUAnchoredBannerView(adConfigId: "anchor"); anchor = a
        a.attach(to: host)
        a.detach()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        XCTAssertNil(a.superview)
    }

    // MARK: - Inline mode

    /// A container above a stand-in for the app's own tab bar, sized by the anchor.
    private func inlineAnchor(position: AUAnchoredBannerView.Position = .bottom,
                              requested: XCTestExpectation? = nil) throws -> (AUAnchoredBannerView, UIView, [CGFloat]) {
        try install(type: "ANCHORED")
        let tabBar = UIView(); tabBar.translatesAutoresizingMaskIntoConstraints = false
        let container = UIView(); container.translatesAutoresizingMaskIntoConstraints = false
        host.view.addSubview(tabBar); host.view.addSubview(container)
        NSLayoutConstraint.activate([
            tabBar.leadingAnchor.constraint(equalTo: host.view.leadingAnchor),
            tabBar.trailingAnchor.constraint(equalTo: host.view.trailingAnchor),
            tabBar.bottomAnchor.constraint(equalTo: host.view.bottomAnchor),
            tabBar.heightAnchor.constraint(equalToConstant: 83),
            container.leadingAnchor.constraint(equalTo: host.view.leadingAnchor),
            container.trailingAnchor.constraint(equalTo: host.view.trailingAnchor),
            container.bottomAnchor.constraint(equalTo: tabBar.topAnchor),
        ])
        let a = AUAnchoredBannerView(adConfigId: "anchor")
        a.banner.loadGoogle = { _, _ in requested?.fulfill() }
        a.position = position
        anchor = a
        var heights: [CGFloat] = []
        a.onInlineHeightChanged = { heights.append($0) }
        a.attachInline(to: container, rootViewController: host)
        host.view.layoutIfNeeded()
        // Captured by value for the caller: read `heights` again through the returned closure.
        return (a, container, heights)
    }

    func testInlineIsZeroHighUntilTheFirstAdAndLoadsAtOnce() throws {
        let requested = expectation(description: "request without a viewport check")
        let (a, container, _) = try inlineAnchor(requested: requested)
        wait(for: [requested], timeout: 2)
        XCTAssertTrue(a.isInline)
        XCTAssertTrue(a.isEmpty)
        XCTAssertEqual(container.frame.height, 0, accuracy: 0.5)
        XCTAssertEqual(host.additionalSafeAreaInsets.bottom, 0, accuracy: 0.5)
    }

    func testInlineFillTakesAdPlusTabAboveTheTabBar() throws {
        var heights: [CGFloat] = []
        let (a, container, _) = try inlineAnchor()
        a.onInlineHeightChanged = { heights.append($0) }
        fill(a)
        host.view.layoutIfNeeded()
        XCTAssertFalse(a.isEmpty)
        XCTAssertEqual(container.frame.height, reserved + tabH, accuracy: 0.5)
        XCTAssertEqual(container.frame.maxY, host.view.bounds.maxY - 83, accuracy: 0.5, "above the app's tab bar")
        XCTAssertEqual(heights.last ?? 0, reserved + tabH, accuracy: 0.5)
        XCTAssertEqual(host.additionalSafeAreaInsets.bottom, 0, accuracy: 0.5, "inline never touches the safe area")
        let tab = try XCTUnwrap(a.subviews.compactMap { $0 as? UIButton }.first)
        XCTAssertFalse(tab.isHidden)
        XCTAssertEqual(tab.frame.minY, 0, accuracy: 0.5, "tab inside the anchor, on top")
        XCTAssertTrue(a.isUserInteractionEnabled)
    }

    func testInlineTopPositionPutsTheTabBelow() throws {
        let (a, container, _) = try inlineAnchor(position: .top)
        fill(a)
        host.view.layoutIfNeeded()
        let tab = try XCTUnwrap(a.subviews.compactMap { $0 as? UIButton }.first)
        XCTAssertEqual(tab.frame.maxY, container.bounds.height, accuracy: 0.5)
    }

    func testInlineCollapseKeepsOnlyTheTab() throws {
        let (a, container, _) = try inlineAnchor()
        fill(a)
        a.setCollapsed(true, animated: false)
        host.view.layoutIfNeeded()
        XCTAssertEqual(container.frame.height, tabH, accuracy: 0.5)
        a.setCollapsed(false, animated: false)
        host.view.layoutIfNeeded()
        XCTAssertEqual(container.frame.height, reserved + tabH, accuracy: 0.5)
    }

    func testInlineNoFillStaysZeroAndDetachReportsZero() throws {
        var heights: [CGFloat] = []
        let (a, container, _) = try inlineAnchor()
        a.onInlineHeightChanged = { heights.append($0) }
        a.eventsForTesting.bannerView(AdManagerBannerView(adSize: AdSizeBanner),
                                      didFailToReceiveAdWithError: NSError(domain: "t", code: 1))
        host.view.layoutIfNeeded()
        XCTAssertEqual(container.frame.height, 0, accuracy: 0.5)
        fill(a)
        a.detach()
        XCTAssertEqual(heights.last ?? -1, 0, accuracy: 0.5)
        XCTAssertNil(a.superview)
    }

    func testDockedAttachAfterInlineUsesTheSafeAreaAgain() throws {
        let (a, _, _) = try inlineAnchor()
        a.attach(to: host)
        fill(a)
        host.view.layoutIfNeeded()
        XCTAssertFalse(a.isInline)
        XCTAssertEqual(host.additionalSafeAreaInsets.bottom, reserved + tabH, accuracy: 0.5)
    }
}

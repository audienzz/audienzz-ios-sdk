import XCTest
import UIKit
import GoogleMobileAds
@testable import AudienzziOSSDK

/// `config.fitFilter`: only the configured sizes that fit the slot are requested.
@MainActor
final class SizeFitFilterTests: AudienzzLifecycleTestCase {
    private let candidates = ["320x50", "300x250", "728x90", "800x250", "970x250"]
    private let standard = RemoteAdConfiguration.FitFilter(maxHeightRatio: 0.35, minWidthRatio: 0.5)

    private func fit(_ width: CGFloat, _ height: CGFloat,
                     _ settings: RemoteAdConfiguration.FitFilter? = nil) -> [String] {
        AUSizeFitFilter.filter(candidates, settings: settings ?? standard,
                               space: .init(width: width, viewportHeight: height))
    }

    // MARK: - The filter (acceptance table of the ticket)

    func testIPhonePortrait() {
        XCTAssertEqual(fit(393, 852), ["320x50", "300x250"])
    }

    func testIPhoneLandscapeKeepsOnlyTheLeaderboard() {
        // 250-tall sizes exceed 35 % of 393; 320x50 is narrower than half of 852.
        XCTAssertEqual(fit(852, 393), ["728x90"])
    }

    func testIPadPortrait() {
        XCTAssertEqual(fit(820, 1180), ["728x90", "800x250"])
    }

    func testIPadLandscape() {
        XCTAssertEqual(fit(1180, 820), ["728x90", "800x250", "970x250"])
    }

    func testMinWidthKeepsASmallSizeThatIsTheOnlyFit() {
        XCTAssertEqual(
            AUSizeFitFilter.filter(["320x50", "970x250"], settings: standard,
                                   space: .init(width: 800, viewportHeight: 1000)),
            ["320x50"]
        )
    }

    func testNothingFits() {
        XCTAssertEqual(fit(280, 852), [])
    }

    func testWithoutRatiosOnlyTheWidthCounts() {
        let widthOnly = RemoteAdConfiguration.FitFilter(maxHeightRatio: nil, minWidthRatio: nil)
        XCTAssertEqual(fit(393, 300, widthOnly), ["320x50", "300x250"])
    }

    func testOffOrUnmeasuredLeavesTheListAlone() {
        XCTAssertEqual(AUSizeFitFilter.filter(candidates, settings: nil, space: .init(width: 300, viewportHeight: 500)),
                       candidates)
        XCTAssertEqual(AUSizeFitFilter.filter(candidates, settings: standard, space: .init(width: 0, viewportHeight: 0)),
                       candidates)
    }

    func testBreakpointRoundsDownToTen() {
        XCTAssertEqual(AUSizeFitFilter.breakpointValue(for: .init(width: 393, viewportHeight: 852)), "390")
        XCTAssertEqual(AUSizeFitFilter.breakpointValue(for: .init(width: 1180, viewportHeight: 820)), "1180")
    }

    // MARK: - Config parsing

    private func config(fitFilter: String?) throws -> RemoteAdConfiguration {
        let field = fitFilter.map { ",\"fitFilter\":\($0)" } ?? ""
        return try JSONDecoder().decode(RemoteAdConfiguration.self, from: Data("""
        {"id":"fit", "config":{"adType":"banner","lazyLoad":true\(field)},
         "gamConfig":{"adUnitPath":"/test/fit","adSizes":["320x50","300x250","728x90","970x250"]},
         "prebidConfig":{"placementId":"p","adSizes":["320x50","300x250","728x90","970x250"]},
         "targeting":{"position":"top"}}
        """.utf8))
    }

    func testAbsentBlockIsOff() throws {
        XCTAssertNil(try config(fitFilter: nil).config.fitFilter)
    }

    func testBlockIsRead() throws {
        let filter = try XCTUnwrap(try config(fitFilter: #"{"maxHeightRatio":0.35,"minWidthRatio":0.5}"#).config.fitFilter)
        XCTAssertEqual(filter.maxHeightRatio, 0.35)
        XCTAssertEqual(filter.minWidthRatio, 0.5)
    }

    func testOutOfRangeOrMalformedRatiosAreDroppedNotFatal() throws {
        let filter = try XCTUnwrap(try config(fitFilter: #"{"maxHeightRatio":1.5,"minWidthRatio":"half"}"#).config.fitFilter)
        XCTAssertNil(filter.maxHeightRatio)
        XCTAssertNil(filter.minWidthRatio)
        XCTAssertNil(try config(fitFilter: "\"yes\"").config.fitFilter, "a malformed block is off, the config survives")
    }

    func testCacheRoundTripKeepsTheBlock() throws {
        let original = try config(fitFilter: #"{"maxHeightRatio":0.35}"#)
        let decoded = try JSONDecoder().decode(RemoteAdConfiguration.self, from: JSONEncoder().encode(original))
        XCTAssertEqual(decoded.config.fitFilter, original.config.fitFilter)
    }

    // MARK: - The banner

    private var owner: AURemoteConfigBannerView!
    private var window: UIWindow!
    private var container: UIView!
    private var host: UIViewController!
    private var google: AdManagerBannerView?

    override func tearDown() {
        MainActor.assumeIsolated {
            owner?.destroy()
            window?.isHidden = true
            owner = nil; window = nil; container = nil; host = nil; google = nil
            AudienzzRemoteConfig.shared.setAdUnitConfigsForTesting(nil)
        }
        super.tearDown()
    }

    /// Loads the slot in a window of `width` x `height` with a full-width container.
    private func loadSlot(fitFilter: String?, width: CGFloat, height: CGFloat,
                          delegate: GoogleMobileAds.BannerViewDelegate? = nil) throws {
        AudienzzRemoteConfig.shared.setAdUnitConfigsForTesting([try config(fitFilter: fitFilter)])
        host = UIViewController()
        window = UIWindow(frame: CGRect(x: 0, y: 0, width: width, height: height))
        window.rootViewController = host
        window.isHidden = false
        container = UIView()
        container.translatesAutoresizingMaskIntoConstraints = false
        host.view.addSubview(container)
        NSLayoutConstraint.activate([
            container.leadingAnchor.constraint(equalTo: host.view.leadingAnchor),
            container.trailingAnchor.constraint(equalTo: host.view.trailingAnchor),
            container.topAnchor.constraint(equalTo: host.view.topAnchor, constant: 100),
        ])
        host.view.layoutIfNeeded()
        Audienzz.shared.pageImpression(host)
        owner = AURemoteConfigBannerView(adConfigId: "fit")
        owner.loadGoogle = { [unowned self] view, _ in google = view }
        owner.load(in: container, rootViewController: host, delegate: delegate)
    }

    private final class FailureSpy: NSObject, GoogleMobileAds.BannerViewDelegate {
        var errors: [NSError] = []
        func bannerView(_ bannerView: GoogleMobileAds.BannerView, didFailToReceiveAdWithError error: Error) {
            errors.append(error as NSError)
        }
    }

    private var banner: AUBannerView? { container.subviews.compactMap { $0 as? AUBannerView }.first }

    private func requestedGamSizes() throws -> [String] {
        let view = try XCTUnwrap(banner?.eventHandler?.gamView)
        return (view.validAdSizes ?? []).map {
            let size = adSizeFor(nsValue: $0).size
            return "\(Int(size.width))x\(Int(size.height))"
        }
    }

    func testPhoneRequestsOnlyFittingSizes() throws {
        try loadSlot(fitFilter: #"{"maxHeightRatio":0.35,"minWidthRatio":0.5}"#, width: 393, height: 852)
        XCTAssertEqual(try requestedGamSizes(), ["320x50", "300x250"])
        // Prebid's primary size is the largest one that fits, not the largest configured.
        XCTAssertEqual(banner?.adSize, CGSize(width: 300, height: 250))
        XCTAssertEqual(owner.slotTargeting.effective["au_bp"], ["390"])
        XCTAssertEqual(owner.slotTargeting.effective["position"], ["top"], "the config's own key-values stay")
    }

    func testTabletRequestsTheWideSizes() throws {
        try loadSlot(fitFilter: #"{"maxHeightRatio":0.35,"minWidthRatio":0.5}"#, width: 1180, height: 820)
        XCTAssertEqual(try requestedGamSizes(), ["728x90", "970x250"])
        XCTAssertEqual(banner?.adSize, CGSize(width: 970, height: 250))
    }

    func testOffRequestsEverythingAsBefore() throws {
        try loadSlot(fitFilter: nil, width: 393, height: 852)
        XCTAssertEqual(try requestedGamSizes(), ["320x50", "300x250", "728x90", "970x250"])
        XCTAssertNil(owner.slotTargeting.effective["au_bp"])
    }

    func testNothingFitsBuildsNoBanner() throws {
        try loadSlot(fitFilter: #"{"maxHeightRatio":0.01}"#, width: 393, height: 852)
        XCTAssertNil(banner)
        XCTAssertNil(google)
    }

    /// The host learns that nothing is requested, so it can collapse the slot: once per no-fit
    /// state, again after a banner was shown in between.
    func testNothingFitsIsReportedOnceAsAFailure() throws {
        let spy = FailureSpy()
        try loadSlot(fitFilter: #"{"maxHeightRatio":0.05}"#, width: 393, height: 852, delegate: spy)
        XCTAssertEqual(spy.errors.map(\.code), [AURemoteConfigBannerView.noFittingSizeErrorCode])
        XCTAssertEqual(spy.errors.first?.domain, AURemoteConfigBannerView.errorDomain)
        owner.load(in: container, rootViewController: host, delegate: spy)
        XCTAssertEqual(spy.errors.count, 1, "a repeated load in the same state reports nothing new")

        // Taller window: 0.05 x 1000 = 50 lets the 320x50 fit, so a banner is built.
        window.frame = CGRect(x: 0, y: 0, width: 393, height: 1000)
        host.view.layoutIfNeeded()
        owner.load(in: container, rootViewController: host, delegate: spy)
        XCTAssertNotNil(banner)

        window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        host.view.layoutIfNeeded()
        owner.load(in: container, rootViewController: host, delegate: spy)
        XCTAssertNil(banner, "the banner that no longer fits is removed")
        XCTAssertEqual(spy.errors.count, 2)
    }

    /// After a no-fit there is no banner, so no refresh would ever measure the slot again: the view
    /// watches it and builds the banner once a size fits, without another `load` from the host.
    func testASlotWhereNothingFittedIsBuiltOnceItsSpaceAllowsASize() throws {
        let spy = FailureSpy()
        try loadSlot(fitFilter: #"{"maxHeightRatio":0.05}"#, width: 393, height: 852, delegate: spy)
        XCTAssertNil(banner)
        // Taller window: 0.05 x 1000 = 50 lets the 320x50 fit.
        window.frame = CGRect(x: 0, y: 0, width: 393, height: 1000)
        window.layoutIfNeeded()
        host.view.layoutIfNeeded()
        let built = expectation(for: NSPredicate { [unowned self] _, _ in
            MainActor.assumeIsolated { self.banner != nil }
        }, evaluatedWith: nil)
        wait(for: [built], timeout: 2)
        XCTAssertEqual(spy.errors.count, 1, "building reports nothing")
    }

    func testAResizeAfterWhichStillNothingFitsStaysQuiet() throws {
        let spy = FailureSpy()
        try loadSlot(fitFilter: #"{"maxHeightRatio":0.01}"#, width: 393, height: 852, delegate: spy)
        window.frame = CGRect(x: 0, y: 0, width: 852, height: 393)
        window.layoutIfNeeded()
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        XCTAssertNil(banner)
        XCTAssertEqual(spy.errors.count, 1, "the same no-fit state is reported once")
    }

    func testADestroyedSlotIsNotBuiltOnALaterResize() throws {
        try loadSlot(fitFilter: #"{"maxHeightRatio":0.05}"#, width: 393, height: 852)
        owner.destroy()
        window.frame = CGRect(x: 0, y: 0, width: 393, height: 1000)
        window.layoutIfNeeded()
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        XCTAssertNil(banner)
    }

    func testAPublisherCannotSetTheBreakpointKey() throws {
        try loadSlot(fitFilter: #"{"maxHeightRatio":0.35}"#, width: 393, height: 852)
        owner.addSlotTargeting(key: "au_bp", value: "1")
        XCTAssertEqual(owner.slotTargeting.effective["au_bp"], ["390"])
    }

    func testAWiderContainerLoadsAgainWithTheNewSizes() throws {
        try loadSlot(fitFilter: #"{"maxHeightRatio":0.35,"minWidthRatio":0.5}"#, width: 393, height: 852)
        let first = try XCTUnwrap(banner)
        // Rotation: the window and the container get wider and shorter.
        window.frame = CGRect(x: 0, y: 0, width: 852, height: 393)
        host.view.layoutIfNeeded()
        owner.load(in: container, rootViewController: host)
        let second = try XCTUnwrap(banner)
        XCTAssertFalse(first === second, "a different size set is a new banner")
        XCTAssertEqual(try requestedGamSizes(), ["728x90"])
        XCTAssertEqual(owner.slotTargeting.effective["au_bp"], ["850"])
    }

    /// The first request of a lazy banner (and every refresh) checks the space again: a banner built
    /// for portrait that only reaches its request after rotation is rebuilt for the new space
    /// instead of requesting sizes that no longer fit.
    func testRotationBeforeTheRequestRebuildsInsteadOfRequesting() throws {
        try loadSlot(fitFilter: #"{"maxHeightRatio":0.35,"minWidthRatio":0.5}"#, width: 393, height: 852)
        let portrait = try XCTUnwrap(banner)
        XCTAssertNil(google, "lazy: nothing requested yet")
        let portraitGoogle = try XCTUnwrap(portrait.eventHandler?.gamView)
        window.frame = CGRect(x: 0, y: 0, width: 852, height: 393)
        host.view.layoutIfNeeded()
        portrait.refreshVisibilityNow()
        // The request comes after Prebid's (asynchronous) auction; the rebuild one main-loop turn later.
        let rebuilt = expectation(for: NSPredicate { [unowned self] _, _ in
            MainActor.assumeIsolated { self.banner.map { $0 !== portrait } ?? false }
        }, evaluatedWith: nil)
        wait(for: [rebuilt], timeout: 5)
        let landscape = try XCTUnwrap(banner)
        XCTAssertFalse(portrait === landscape)
        XCTAssertEqual(try requestedGamSizes(), ["728x90"])
        XCTAssertFalse(google === portraitGoogle, "the portrait banner never reached Google")
    }

    func testAWidthChangeThatKeepsTheSizesKeepsTheAd() throws {
        try loadSlot(fitFilter: #"{"maxHeightRatio":0.35,"minWidthRatio":0.5}"#, width: 393, height: 852)
        let first = try XCTUnwrap(banner)
        window.frame = CGRect(x: 0, y: 0, width: 414, height: 852)
        host.view.layoutIfNeeded()
        owner.load(in: container, rootViewController: host)
        XCTAssertTrue(first === banner, "same sizes: the live ad stays")
    }

    /// A container without a host-set width takes the first creative's width. That must not read as
    /// a narrower slot at the next request: the window did not change, so nothing is rebuilt.
    func testACreativeSizedContainerIsNotANarrowerSlot() throws {
        AudienzzRemoteConfig.shared.setAdUnitConfigsForTesting(
            [try config(fitFilter: #"{"maxHeightRatio":0.35,"minWidthRatio":0.5}"#)]
        )
        host = UIViewController()
        window = UIWindow(frame: CGRect(x: 0, y: 0, width: 820, height: 1180))
        window.rootViewController = host
        window.isHidden = false
        container = UIView()
        container.translatesAutoresizingMaskIntoConstraints = false
        host.view.addSubview(container)
        NSLayoutConstraint.activate([
            container.centerXAnchor.constraint(equalTo: host.view.centerXAnchor),
            container.topAnchor.constraint(equalTo: host.view.topAnchor, constant: 100),
        ])
        host.view.layoutIfNeeded()
        Audienzz.shared.pageImpression(host)
        owner = AURemoteConfigBannerView(adConfigId: "fit")
        let requested = expectation(description: "the first request reaches Google")
        owner.loadGoogle = { [unowned self] view, _ in google = view; requested.fulfill() }
        owner.load(in: container, rootViewController: host)
        let first = try XCTUnwrap(banner)
        XCTAssertEqual(try requestedGamSizes(), ["728x90"])
        host.view.layoutIfNeeded()
        first.refreshVisibilityNow()
        wait(for: [requested], timeout: 5)
        XCTAssertTrue(first === banner, "no rebuild for a container that took the creative's width")
    }

    /// Found in the iPad simulator: `load` in `viewWillAppear` runs before the host lays the slot out,
    /// so the window width stands in for it. A padded slot (788 of 820) must be fitted again at its
    /// first request, and only once.
    func testASlotLaidOutAfterLoadIsFittedAgainOnce() throws {
        AudienzzRemoteConfig.shared.setAdUnitConfigsForTesting([try JSONDecoder().decode(
            RemoteAdConfiguration.self, from: Data("""
            {"id":"fit", "config":{"adType":"banner","lazyLoad":true,
             "fitFilter":{"maxHeightRatio":0.35,"minWidthRatio":0.5}},
             "gamConfig":{"adUnitPath":"/test/fit","adSizes":["728x90","800x250"]},
             "prebidConfig":{"placementId":"p","adSizes":["728x90","800x250"]}}
            """.utf8))])
        host = UIViewController()
        window = UIWindow(frame: CGRect(x: 0, y: 0, width: 820, height: 1180))
        window.rootViewController = host
        window.isHidden = false
        container = UIView()
        container.translatesAutoresizingMaskIntoConstraints = false
        host.view.addSubview(container)
        NSLayoutConstraint.activate([
            container.leadingAnchor.constraint(equalTo: host.view.leadingAnchor, constant: 16),
            container.trailingAnchor.constraint(equalTo: host.view.trailingAnchor, constant: -16),
            container.topAnchor.constraint(equalTo: host.view.topAnchor, constant: 100),
        ])
        Audienzz.shared.pageImpression(host)
        owner = AURemoteConfigBannerView(adConfigId: "fit")
        let requested = expectation(description: "the refitted banner reaches Google")
        owner.loadGoogle = { [unowned self] view, _ in google = view; requested.fulfill() }
        owner.load(in: container, rootViewController: host)  // not laid out yet: width 0
        let first = try XCTUnwrap(banner)
        XCTAssertEqual(try requestedGamSizes(), ["728x90", "800x250"], "fitted to the 820 window")
        host.view.layoutIfNeeded()
        first.refreshVisibilityNow()
        wait(for: [requested], timeout: 5)
        let refitted = try XCTUnwrap(banner)
        XCTAssertFalse(first === refitted, "refitted once for the laid-out width")
        XCTAssertEqual(try requestedGamSizes(), ["728x90"], "800 doesn't fit the 788 slot")
        XCTAssertEqual(owner.slotTargeting.effective["au_bp"], ["780"])
    }

    /// Found on the iPhone demo: the slot is laid out narrower than the window it was first fitted to,
    /// but the same sizes fit. No rebuild, yet `au_bp` follows the laid-out width, on the request that
    /// is about to go out as well as on later ones.
    func testASlotLaidOutNarrowerWithTheSameSizesUpdatesTheBreakpoint() throws {
        AudienzzRemoteConfig.shared.setAdUnitConfigsForTesting([try JSONDecoder().decode(
            RemoteAdConfiguration.self, from: Data("""
            {"id":"fit", "config":{"adType":"banner","lazyLoad":true,
             "fitFilter":{"maxHeightRatio":0.35,"minWidthRatio":0.5}},
             "gamConfig":{"adUnitPath":"/test/fit","adSizes":["320x50","300x250"]},
             "prebidConfig":{"placementId":"p","adSizes":["320x50","300x250"]}}
            """.utf8))])
        host = UIViewController()
        window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        window.rootViewController = host
        window.isHidden = false
        container = UIView()
        container.translatesAutoresizingMaskIntoConstraints = false
        host.view.addSubview(container)
        NSLayoutConstraint.activate([
            container.leadingAnchor.constraint(equalTo: host.view.leadingAnchor, constant: 16),
            container.trailingAnchor.constraint(equalTo: host.view.trailingAnchor, constant: -16),
            container.topAnchor.constraint(equalTo: host.view.topAnchor, constant: 100),
        ])
        Audienzz.shared.pageImpression(host)
        owner = AURemoteConfigBannerView(adConfigId: "fit")
        var sentRequest: Request?
        let requested = expectation(description: "the request reaches Google")
        owner.loadGoogle = { [unowned self] view, request in
            google = view; sentRequest = request; requested.fulfill()
        }
        owner.load(in: container, rootViewController: host)  // not laid out yet: the 402 window
        let first = try XCTUnwrap(banner)
        XCTAssertEqual(owner.slotTargeting.effective["au_bp"], ["400"], "fitted to the window")
        host.view.layoutIfNeeded()  // the slot is 370 wide
        first.refreshVisibilityNow()
        wait(for: [requested], timeout: 5)
        XCTAssertTrue(first === banner, "the same sizes fit: no rebuild")
        XCTAssertEqual(try requestedGamSizes(), ["320x50", "300x250"])
        XCTAssertEqual(owner.slotTargeting.effective["au_bp"], ["370"])
        XCTAssertEqual((sentRequest as? AdManagerRequest)?.customTargeting?["au_bp"] as? String, "370",
                       "the request already going out carries the laid-out width")
    }

    func testTheSameSpaceIsCoalesced() throws {
        try loadSlot(fitFilter: #"{"maxHeightRatio":0.35,"minWidthRatio":0.5}"#, width: 393, height: 852)
        let first = try XCTUnwrap(banner)
        owner.load(in: container, rootViewController: host)
        XCTAssertTrue(first === banner)
    }
}

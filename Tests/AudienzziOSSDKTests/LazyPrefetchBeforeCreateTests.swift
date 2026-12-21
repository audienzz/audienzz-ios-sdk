import XCTest
import UIKit
import GoogleMobileAds
@testable import AudienzziOSSDK

/// A lazy banner that is in the view hierarchy before `createAd` gives it a request.
///
/// `AURemoteConfigBannerView` (and so every RN / Flutter remote-config slot) adds the banner to its
/// container first and creates the ad afterwards. The first visibility evaluation fired the one-shot
/// prefetch trigger while the banner had no request yet; the hook bailed and the trigger was spent.
/// The slot then waited until it was ≥20% on screen, so `prefetchDistanceDp` did nothing on iOS.
final class LazyPrefetchBeforeCreateTests: AudienzzLifecycleTestCase {

    private var window: UIWindow!
    private var scroll: UIScrollView!
    private var view: AUBannerView!
    private var loads = 0

    override func setUp() {
        super.setUp()
        Audienzz.shared.pageImpression("A")
        window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        scroll = UIScrollView(frame: window.bounds)
        scroll.contentSize = CGSize(width: 390, height: 6000)
        window.addSubview(scroll)
        window.isHidden = false
    }

    override func tearDown() {
        view?.destroy()
        window.isHidden = true
        window = nil
        super.tearDown()
    }

    private func settle(_ seconds: TimeInterval = 0.2) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    /// A lazy banner at `top` in the scroll content, attached and evaluated before `createAd`.
    private func attachLazyBanner(top: CGFloat, margin: CGFloat) {
        // Invalid config yields an immediate Prebid completion without any live ad request.
        view = AUBannerView(configId: "", adSize: CGSize(width: 320, height: 50), adFormats: [.banner], isLazyLoad: true)
        view.setScreen("A")
        view.prefetchMarginPoints = margin
        view.onLoadRequest = { [weak self] _ in
            self?.loads += 1
            self?.view.notifyAdLoadCompleted(rendered: true)
        }
        view.frame = CGRect(x: 0, y: top, width: 320, height: 50)
        scroll.addSubview(view)
        settle()
    }

    func testBannerInsidePrefetchZoneLoadsOnCreateWithoutBeingVisible() {
        // 156 pt below the screen: inside a 700 pt margin, nowhere near 20% visible.
        attachLazyBanner(top: 1000, margin: 700)
        XCTAssertEqual(loads, 0, "control — no request yet, nothing to load")
        XCTAssertFalse(view.isViewCurrentlyVisible)

        view.createAd(with: AdManagerRequest(), gamBanner: UIView())
        settle()

        XCTAssertEqual(loads, 1, "the prefetch zone that fired before createAd must still start the load")
    }

    func testBannerOutsidePrefetchZoneLoadsWhenScrolledIntoIt() {
        attachLazyBanner(top: 3000, margin: 700)
        view.createAd(with: AdManagerRequest(), gamBanner: UIView())
        settle()
        XCTAssertEqual(loads, 0, "far below the margin: stays lazy")

        // Viewport bottom 2344 + 700 margin reaches 3044: in the zone, still off screen.
        scroll.contentOffset = CGPoint(x: 0, y: 1500)
        settle()

        XCTAssertFalse(view.isViewCurrentlyVisible)
        XCTAssertEqual(loads, 1, "entering the prefetch zone by scrolling loads the banner")
    }

    func testPrefetchZoneFiresOnlyOnceAfterTheBannerLoaded() {
        attachLazyBanner(top: 1000, margin: 700)
        view.createAd(with: AdManagerRequest(), gamBanner: UIView())
        settle()
        XCTAssertEqual(loads, 1)

        scroll.contentOffset = CGPoint(x: 0, y: 3000)
        settle()
        scroll.contentOffset = CGPoint(x: 0, y: 400)
        settle()

        XCTAssertEqual(loads, 1, "a loaded banner is not loaded again by re-entering the zone")
    }

    func testBannerOnAnInactivePageWaitsAndLoadsWhenThePageReturns() {
        attachLazyBanner(top: 1000, margin: 700)
        Audienzz.shared.pageImpression("B")
        view.createAd(with: AdManagerRequest(), gamBanner: UIView())
        settle()
        XCTAssertEqual(loads, 0, "its page is not the one on screen")

        Audienzz.shared.pageImpression("A")
        settle()

        XCTAssertEqual(loads, 1, "back on its page, the banner in the prefetch zone loads without being visible")
        XCTAssertFalse(view.isViewCurrentlyVisible)
    }
}

import XCTest
import UIKit
import GoogleMobileAds
@testable import AudienzziOSSDK

/// `clearDistanceDp`: a slot that gets far away loses its ad (the GAM view is destroyed, which ends
/// OMID) but keeps its size, and auctions again in the same slot when it comes back.
@MainActor
final class SlotClearTests: AudienzzLifecycleTestCase {

    private var feed: SlotFeedFixture!

    /// Le Temps: prefetch 700, clear 2000.
    private static let leTemps = #"{"adType": "banner", "prefetchDistanceDp": 700, "clearDistanceDp": 2000}"#

    override func tearDown() {
        MainActor.assumeIsolated {
            feed?.tearDown()
            feed = nil
        }
        super.tearDown()
    }

    /// Loads the slot on screen, has Google deliver a 300x250 creative and returns its views.
    private func loadedSlot(config: String = leTemps, hostSizesContainer: Bool = false) throws
        -> (AUBannerView, AdManagerBannerView) {
        feed = try SlotFeedFixture(config: config, hostSizesContainer: hostSizesContainer)
        XCTAssertEqual(feed.googleRequests.count, 1, "control — the slot loads on screen")
        let banner = try XCTUnwrap(feed.banner)
        let google = try XCTUnwrap(feed.lastGoogleView)
        banner.onAdSizeChanged?(CGSize(width: 300, height: 250))
        feed.completeGoogle()
        XCTAssertTrue(banner.showsCreative)
        return (banner, google)
    }

    func testFarAwayTheAdIsDestroyedAndTheSlotKeepsItsSize() throws {
        weak var oldGoogle: AdManagerBannerView?
        weak var oldBanner: AUBannerView?
        try autoreleasepool {
            let (banner, google) = try loadedSlot()
            oldGoogle = google
            oldBanner = banner
        }

        feed.scroll(slotTopAt: -2300)  // the slot's bottom is 2050 pt above the screen
        feed.settle()

        let rebuilt = try XCTUnwrap(feed.banner)
        XCTAssertFalse(rebuilt === oldBanner, "a fresh, unloaded banner takes the slot")
        XCTAssertNil(oldBanner, "the cleared banner is released")
        XCTAssertNil(oldGoogle, "its GAM view is gone, and OMID with it")
        XCTAssertEqual(feed.container.subviews.compactMap { $0 as? AUBannerView }.count, 1)
        XCTAssertEqual(rebuilt.bounds.size, CGSize(width: 300, height: 250), "the slot keeps its size")
        XCTAssertEqual(feed.container.bounds.height, 250, "the page does not move")
        XCTAssertFalse(rebuilt.initialLoadRequested)
        XCTAssertEqual(feed.googleRequests.count, 1, "nothing is requested far away")
    }

    func testNoRequestUntilTheSlotIsBackWithinThePrefetchDistance() throws {
        _ = try loadedSlot()
        feed.scroll(slotTopAt: -2300)
        feed.settle()
        let rebuilt = try XCTUnwrap(feed.banner)

        feed.scroll(slotTopAt: -1500)  // 1250 pt above: inside clear, outside prefetch
        XCTAssertEqual(feed.googleRequests.count, 1)
        XCTAssertFalse(rebuilt.initialLoadRequested)

        feed.scroll(slotTopAt: -900)  // 650 pt above: within prefetch
        XCTAssertEqual(feed.googleRequests.count, 2, "one auction as the slot comes back within 700 pt")
        XCTAssertTrue(feed.banner === rebuilt)
    }

    func testTheNextAuctionContinuesTheSlot() throws {
        _ = try loadedSlot()
        let first = try XCTUnwrap(feed.googleRequests.first)
        XCTAssertEqual(feed.auctions.first?.isRefresh, false, "control — the very first load")
        XCTAssertEqual(feed.targeting(first, "hb_refresh_count"), "0")

        feed.scroll(slotTopAt: -2300)
        feed.settle()
        feed.scroll(slotTopAt: -600)

        XCTAssertEqual(feed.googleRequests.count, 2)
        let auction = try XCTUnwrap(feed.auctions.last)
        XCTAssertNotNil(auction.banner)
        XCTAssertTrue(auction.banner === feed.banner)
        XCTAssertTrue(auction.isRefresh, "is_refresh=true: the slot has loaded before")
        XCTAssertEqual(auction.slotReload, 1, "slot_reload=1")
        let request = try XCTUnwrap(feed.googleRequests.last)
        XCTAssertEqual(feed.targeting(request, "au_slot"), feed.targeting(first, "au_slot"), "the same slot")
        XCTAssertEqual(feed.targeting(request, "hb_refresh_count"), "1", "the slot's second request")
    }

    func testAMomentFarAwayIsNotAClear() throws {
        let (banner, _) = try loadedSlot()
        // A layout pass or a transition puts the slot far away and straight back.
        feed.scrollView.contentOffset = CGPoint(x: 0, y: feed.slotY + 2300)
        feed.scrollView.contentOffset = .zero
        feed.settle()
        XCTAssertTrue(feed.banner === banner, "confirmed against the geometry a moment later")

        feed.scroll(slotTopAt: -2300)
        feed.settle()
        XCTAssertFalse(feed.banner === banner, "re-armed: a real departure still clears")
    }

    func testClearingDuringAnAuctionDropsIt() throws {
        feed = try SlotFeedFixture(config: Self.leTemps)
        XCTAssertEqual(feed.googleRequests.count, 1)
        feed.completeGoogle()
        // A second auction is waiting on Prebid when the reader flings the slot away.
        feed.holdDemand = true
        feed.banner?.reloadAd()
        XCTAssertEqual(feed.heldDemand.count, 1)
        let cleared = feed.banner

        feed.scroll(slotTopAt: -2300)
        feed.settle()
        XCTAssertFalse(feed.banner === cleared)
        feed.releaseHeldDemand()

        XCTAssertEqual(feed.googleRequests.count, 1, "the cleared auction never reaches Google")
        XCTAssertFalse(feed.banner?.initialLoadRequested ?? true)
    }

    func testAnAuctionThatHasNotFinishedIsClearedToo() throws {
        feed = try SlotFeedFixture(config: Self.leTemps)
        XCTAssertEqual(feed.googleRequests.count, 1, "Google is loading, not answered yet")
        let loading = feed.banner

        feed.scroll(slotTopAt: -2300)
        feed.settle()

        XCTAssertFalse(feed.banner === loading, "a creative still on its way is not left to render far away")
    }

    func testAHiddenSlotIsNeverCleared() throws {
        let (banner, _) = try loadedSlot()
        feed.container.isHidden = true
        feed.scroll(slotTopAt: -2300)
        feed.settle()
        XCTAssertTrue(feed.banner === banner, "hidden is no distance: it was not scrolled away")

        feed.container.isHidden = false
        feed.scroll(slotTopAt: -2400)
        feed.settle()
        XCTAssertFalse(feed.banner === banner, "control — visible and far away, it is cleared")
    }

    func testAnUnloadedSlotIsNotRebuiltOverAndOver() throws {
        feed = try SlotFeedFixture(config: Self.leTemps, slotY: 5000)
        let unloaded = try XCTUnwrap(feed.banner)
        XCTAssertFalse(unloaded.initialLoadRequested)

        feed.scroll(slotTopAt: 4000)
        feed.scroll(slotTopAt: 3500)
        feed.settle()

        XCTAssertTrue(feed.banner === unloaded, "nothing loaded, nothing to clear")
    }

    func testNothingIsClearedWhileThePageIsAway() throws {
        let (banner, _) = try loadedSlot()
        Audienzz.shared.pageImpression("article")
        XCTAssertFalse(banner.screenActive)

        feed.scroll(slotTopAt: -2300)
        feed.settle()

        XCTAssertTrue(feed.banner === banner, "a page away has its own release")
    }

    func testAHostSizedContainerGetsNoConstraintsFromTheRebuild() throws {
        _ = try loadedSlot(hostSizesContainer: true)
        feed.scroll(slotTopAt: -2300)
        feed.settle()

        let sizing = feed.container.constraints.filter {
            ($0.firstItem as? UIView) === feed.container && $0.secondItem == nil && $0.priority == .required
        }
        XCTAssertEqual(sizing, [], "React Native keeps the container's size itself")
        XCTAssertEqual(feed.banner?.bounds.size, CGSize(width: 300, height: 250))
    }

    func testAnIdenticalLoadAfterAClearKeepsTheRebuiltBanner() throws {
        _ = try loadedSlot()
        feed.scroll(slotTopAt: -2300)
        feed.settle()
        let rebuilt = feed.banner

        feed.owner.load(in: feed.container, rootViewController: feed.host)

        XCTAssertTrue(feed.banner === rebuilt, "React Native re-runs load on every prop change")
    }

    func testClearIsLoggedWithDistanceAndAge() throws {
        var lines: [String] = []
        let oldEnabled = AUDiagnostics.isEnabled, oldSink = AUDiagnostics.sink
        AUDiagnostics.isEnabled = true
        AUDiagnostics.sink = { lines.append($0) }
        defer { AUDiagnostics.isEnabled = oldEnabled; AUDiagnostics.sink = oldSink }

        _ = try loadedSlot()
        feed.scroll(slotTopAt: -2300)
        feed.settle()

        let clear = try XCTUnwrap(lines.first { $0.hasPrefix("AUDZ slot clear ") })
        XCTAssertTrue(clear.hasPrefix("AUDZ slot clear slot=slot distanceDp=2050 ageMs="), clear)
    }

    // MARK: - Off

    func testWithoutAClearDistanceNothingIsMeasured() throws {
        feed = try SlotFeedFixture(config: #"{"adType": "banner", "prefetchDistanceDp": 700}"#)
        XCTAssertNil(feed.banner?.distanceObserver, "no feature, no cost")
    }

    func testAnEagerPlacementIsNeverCleared() throws {
        feed = try SlotFeedFixture(
            config: #"{"adType": "banner", "lazyLoad": false, "clearDistanceDp": 2000}"#)
        XCTAssertNil(feed.banner?.distanceObserver, "anchor and sticky placements are eager")
    }
}

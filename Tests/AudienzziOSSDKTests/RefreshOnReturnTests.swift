import XCTest
import UIKit
import GoogleMobileAds
@testable import AudienzziOSSDK

/// `refreshOnReturnMinSeconds` / `refreshOnReturnDistanceDp`: a slot that still shows its ad
/// refreshes when it comes back, if the ad is old enough.
@MainActor
final class RefreshOnReturnTests: AudienzzLifecycleTestCase {

    private var feed: SlotFeedFixture!
    private var lines: [String] = []
    private var oldEnabled = false
    private var oldSink: (String) -> Void = { _ in }

    /// finanzen.net: prefetch 700 for the first load, refresh when back on screen after 10 s.
    private static let onScreen = #"""
    {"adType": "banner", "prefetchDistanceDp": 700, "refreshOnReturnMinSeconds": 10,
     "refreshOnReturnDistanceDp": 0}
    """#

    override func setUp() {
        super.setUp()
        MainActor.assumeIsolated {
            lines = []
            oldEnabled = AUDiagnostics.isEnabled
            oldSink = AUDiagnostics.sink
            AUDiagnostics.isEnabled = true
            AUDiagnostics.sink = { [unowned self] in lines.append($0) }
        }
    }

    override func tearDown() {
        MainActor.assumeIsolated {
            AUDiagnostics.isEnabled = oldEnabled
            AUDiagnostics.sink = oldSink
            feed?.tearDown()
            feed = nil
        }
        super.tearDown()
    }

    /// The slot loads on screen; Google fills it (or not).
    private func loadedSlot(_ config: String = onScreen, filled: Bool = true) throws -> AUBannerView {
        feed = try SlotFeedFixture(config: config)
        XCTAssertEqual(feed.googleRequests.count, 1, "control — the first load")
        feed.completeGoogle(filled: filled)
        return try XCTUnwrap(feed.banner)
    }

    private func age(_ banner: AUBannerView, by seconds: TimeInterval) {
        banner.creativeLoadedAt = banner.uptime() - seconds
    }

    private func line(_ prefix: String) -> String? {
        lines.first { $0.hasPrefix(prefix) }
    }

    // MARK: - Return distance 0

    func testAnOldAdRefreshesOnceTheSlotIsBackOnScreen() throws {
        let banner = try loadedSlot()
        age(banner, by: 11)

        feed.scroll(slotTopAt: -400)  // fully above the screen
        feed.scroll(slotTopAt: 300)   // back
        XCTAssertEqual(feed.googleRequests.count, 1, "the dwell has not passed yet")
        feed.settle(0.4)

        XCTAssertEqual(feed.googleRequests.count, 2, "one refresh on return")
        XCTAssertEqual(feed.auctions.last?.isRefresh, true)
        XCTAssertNotNil(line("AUDZ slot returnRefresh slot=slot ageMs=11"), "\(lines)")
        XCTAssertFalse(banner.blankedForReload, "the ad stays until its replacement arrives")
    }

    func testAYoungAdIsKept() throws {
        let banner = try loadedSlot()
        age(banner, by: 3)

        feed.scroll(slotTopAt: -400)
        feed.scroll(slotTopAt: 300)
        feed.settle(0.4)

        XCTAssertEqual(feed.googleRequests.count, 1)
        XCTAssertNotNil(line("AUDZ slot returnSkip slot=slot reason=young ageMs=3"), "\(lines)")
    }

    func testScrollingPastDoesNotRefresh() throws {
        let banner = try loadedSlot()
        age(banner, by: 30)

        feed.scroll(slotTopAt: -400)
        feed.scroll(slotTopAt: 300)
        feed.scroll(slotTopAt: 1200)  // gone again within the dwell
        feed.settle(0.4)

        XCTAssertEqual(feed.googleRequests.count, 1, "the slot was only passed through")

        feed.scroll(slotTopAt: 300)  // back for good: the pending return completes
        feed.settle(0.4)
        XCTAssertEqual(feed.googleRequests.count, 2)
    }

    func testTheFirstApproachIsNotAReturn() throws {
        feed = try SlotFeedFixture(config: Self.onScreen, slotY: 2000)
        XCTAssertEqual(feed.googleRequests.count, 0, "control — 1156 pt below, beyond the prefetch distance")
        feed.scroll(slotTopAt: 1300)  // 456 pt below: prefetched, never seen
        XCTAssertEqual(feed.googleRequests.count, 1)
        feed.completeGoogle()
        let banner = try XCTUnwrap(feed.banner)
        age(banner, by: 60)

        feed.scroll(slotTopAt: 300)
        feed.settle(0.4)

        XCTAssertEqual(feed.googleRequests.count, 1, "refreshing an ad nobody has seen yet hurts viewability")
    }

    func testACreativeLoadedWhileAwayWaitsForItsOwnFirstApproach() throws {
        let banner = try loadedSlot()
        feed.scroll(slotTopAt: -400)
        // A new creative arrives while the slot is away.
        age(banner, by: 60)
        feed.scroll(slotTopAt: -500)

        feed.scroll(slotTopAt: 300)
        feed.settle(0.4)
        XCTAssertEqual(feed.googleRequests.count, 1, "the new creative has not been seen yet")

        feed.scroll(slotTopAt: -400)
        feed.scroll(slotTopAt: 300)
        feed.settle(0.4)
        XCTAssertEqual(feed.googleRequests.count, 2, "control — its own return refreshes it")
    }

    func testAReturnThatNeverBecomesEligibleIsDropped() throws {
        let banner = try loadedSlot()
        age(banner, by: 30)
        let height = banner.bounds.height
        XCTAssertGreaterThan(height, 10)

        feed.scroll(slotTopAt: -400)
        feed.scroll(slotTopAt: -(height - 3))  // 3 pt peek: back, but not refresh-eligible
        feed.settle(0.4)
        XCTAssertEqual(feed.googleRequests.count, 1)
        feed.scroll(slotTopAt: -400)

        XCTAssertNotNil(line("AUDZ slot returnSkip slot=slot reason=not-eligible ageMs=30"), "\(lines)")
        XCTAssertFalse(banner.returnDwellPending)
    }

    func testADestroyedBannerIsNotLoaded() throws {
        let banner = try loadedSlot()
        age(banner, by: 30)
        banner.destroy()
        XCTAssertFalse(banner.refreshOnReturn())
        XCTAssertNotNil(line("AUDZ slot returnSkip slot=slot reason=not-loaded"), "\(lines)")
    }

    func testAnEagerPlacementRefreshesOnReturnToo() throws {
        let banner = try loadedSlot(#"""
        {"adType": "banner", "lazyLoad": false, "refreshOnReturnMinSeconds": 10,
         "refreshOnReturnDistanceDp": 0, "clearDistanceDp": 2000}
        """#)
        age(banner, by: 11)
        feed.scroll(slotTopAt: -2500)
        feed.settle()
        XCTAssertTrue(feed.banner === banner, "no clear without lazy loading")
        feed.scroll(slotTopAt: 300)
        feed.settle(0.4)
        XCTAssertEqual(feed.googleRequests.count, 2)
    }

    func testANoFillSlotKeepsItsOwnRetries() throws {
        let banner = try loadedSlot(filled: false)
        XCTAssertFalse(banner.showsCreative)

        feed.scroll(slotTopAt: -400)
        feed.scroll(slotTopAt: 300)
        feed.settle(0.4)

        XCTAssertEqual(feed.googleRequests.count, 1)
        XCTAssertNotNil(line("AUDZ slot returnSkip slot=slot reason=no-creative"), "\(lines)")
    }

    func testAReturnBeforeTheFirstCreativeIsNoCreative() throws {
        // A page transition can move a slot out and back while its first creative is on its way.
        feed = try SlotFeedFixture(config: Self.onScreen)
        let banner = try XCTUnwrap(feed.banner)
        XCTAssertFalse(banner.showsCreative)

        feed.scroll(slotTopAt: -400)
        feed.scroll(slotTopAt: 300)

        XCTAssertNotNil(line("AUDZ slot returnSkip slot=slot reason=no-creative"), "\(lines)")
        XCTAssertFalse(banner.returnDwellPending, "nothing waits to be reported as not-eligible later")
    }

    func testNothingStartsWhileAnAuctionIsInFlight() throws {
        let banner = try loadedSlot()
        age(banner, by: 30)
        feed.holdDemand = true
        banner.reloadAd()
        XCTAssertEqual(feed.heldDemand.count, 1)

        feed.scroll(slotTopAt: -400)
        feed.scroll(slotTopAt: 300)
        feed.settle(0.4)

        XCTAssertEqual(feed.auctions.count, 2, "no second auction next to the one in flight")
        XCTAssertNotNil(line("AUDZ slot returnSkip slot=slot reason=inflight"), "\(lines)")
    }

    func testTheReturnRefreshRestartsThePeriodicInterval() throws {
        let banner = try loadedSlot(#"""
        {"adType": "banner", "refreshTimeSeconds": 30, "refreshOnReturnMinSeconds": 10,
         "refreshOnReturnDistanceDp": 0}
        """#)
        age(banner, by: 11)
        feed.scroll(slotTopAt: -400)
        feed.scroll(slotTopAt: 300)
        feed.settle(0.4)
        XCTAssertEqual(feed.googleRequests.count, 2)
        XCTAssertTrue(banner.refreshController.hasRequestInFlight)
        XCTAssertFalse(banner.refreshController.hasRefreshClock, "the interval restarts when it completes")
    }

    // MARK: - Return distance above 0

    func testAboveZeroTheRefreshStartsOffScreen() throws {
        let banner = try loadedSlot(#"""
        {"adType": "banner", "prefetchDistanceDp": 700, "refreshOnReturnMinSeconds": 10}
        """#)
        age(banner, by: 11)

        feed.scroll(slotTopAt: -1200)  // 1150 pt above: beyond the return distance (= prefetch, 700)
        feed.scroll(slotTopAt: -600)   // 550 pt above: back within it, still off screen
        XCTAssertTrue(banner.refreshController.blockReasons.contains(.notVisible), "control — off screen")

        XCTAssertEqual(feed.googleRequests.count, 2, "refreshed where it came back, ready before it is seen")
    }

    func testAboveZeroAYoungAdIsKept() throws {
        let banner = try loadedSlot(#"""
        {"adType": "banner", "prefetchDistanceDp": 700, "refreshOnReturnMinSeconds": 10,
         "refreshOnReturnDistanceDp": 300}
        """#)
        age(banner, by: 5)
        feed.scroll(slotTopAt: -1200)
        feed.scroll(slotTopAt: -400)
        XCTAssertEqual(feed.googleRequests.count, 1)
    }

    func testPeriodicRefreshStillWaitsForTheScreen() throws {
        // The exemption is the return refresh's alone.
        let banner = try loadedSlot(#"""
        {"adType": "banner", "prefetchDistanceDp": 700, "refreshOnReturnMinSeconds": 10}
        """#)
        feed.scroll(slotTopAt: -800)
        XCTAssertFalse(banner.canStartAuction(.periodicRefresh))
        XCTAssertTrue(banner.canStartAuction(.returnRefresh))
    }

    func testAtZeroTheReturnRefreshIsNotExemptFromTheScreen() throws {
        let banner = try loadedSlot()
        feed.scroll(slotTopAt: -800)
        XCTAssertFalse(banner.canStartAuction(.returnRefresh))
    }

    func testNothingHappensWhileThePageIsAway() throws {
        let banner = try loadedSlot()
        age(banner, by: 30)
        feed.scroll(slotTopAt: -400)
        Audienzz.shared.pageImpression("article")
        feed.scroll(slotTopAt: 300)
        feed.settle(0.4)
        XCTAssertEqual(feed.googleRequests.count, 1)
    }

    // MARK: - Public hooks (Flutter plugin)

    private static let hostDriven = #"""
    {"adType": "banner", "prefetchDistanceDp": 700}
    """#

    func testTheHostCanRefreshAnOldAdOffScreen() throws {
        let banner = try loadedSlot(Self.hostDriven)
        age(banner, by: 11)
        feed.scroll(slotTopAt: -400)  // off screen: the host decided the slot is back anyway

        XCTAssertTrue(banner.refreshOnReturn(minSeconds: 10))
        XCTAssertEqual(feed.googleRequests.count, 2)
        XCTAssertEqual(feed.auctions.last?.isRefresh, true)
    }

    func testTheHostRefreshKeepsAYoungAd() throws {
        let banner = try loadedSlot(Self.hostDriven)
        age(banner, by: 3)

        XCTAssertFalse(banner.refreshOnReturn(minSeconds: 10))
        XCTAssertEqual(feed.googleRequests.count, 1)
        XCTAssertNotNil(line("AUDZ slot returnSkip slot=slot reason=young ageMs=3"), "\(lines)")
    }

    func testMarkContinuesSlotMakesTheFirstAuctionAReload() {
        let banner = AUBannerView(configId: "c", adSize: CGSize(width: 320, height: 50),
                                  adFormats: [.banner], isLazyLoad: false)
        banner.markContinuesSlot()
        XCTAssertTrue(banner.continuesSlot)
        XCTAssertFalse(banner.isInitialAutorefresh)
        XCTAssertEqual(banner.slotReloadCount, 1)
    }
}

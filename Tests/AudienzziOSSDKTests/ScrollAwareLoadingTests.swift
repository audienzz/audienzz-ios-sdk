/*   Copyright 2018-2025 Audienzz.org, Inc.

 Licensed under the Apache License, Version 2.0 (the "License");
 you may not use this file except in compliance with the License.
 You may obtain a copy of the License at

 http://www.apache.org/licenses/LICENSE-2.0

 Unless required by applicable law or agreed to in writing, software
 distributed under the License is distributed on an "AS IS" BASIS,
 WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 See the License for the specific language governing permissions and
 limitations under the License.
 */

import XCTest
import GoogleMobileAds
import PrebidMobile
@testable import AudienzziOSSDK

/// The scroll-aware loading decision without any view: speeds, thresholds, projection, idle.
final class ScrollMotionPolicyTests: XCTestCase {

    func testHoldSpeedIsTheTimeToCrossTheViewportInTheMinimumDwell() {
        XCTAssertEqual(AUScrollMotionPolicy(minDwellMillis: 1_000).holdSpeed(viewport: 800, slot: 250), 1_050,
                       accuracy: 0.01)
        XCTAssertEqual(AUScrollMotionPolicy(minDwellMillis: 2_000).holdSpeed(viewport: 800, slot: 250), 525,
                       accuracy: 0.01)
        XCTAssertEqual(AUScrollMotionPolicy(minDwellMillis: 0).holdSpeed(viewport: 800, slot: 250), 1_050,
                       accuracy: 0.01, "a non-positive dwell falls back to the default")
    }

    func testReadingSpeedNeverHolds() {
        var policy = AUScrollMotionPolicy(minDwellMillis: 1_000)
        XCTAssertEqual(policy.holdSpeed(viewport: 100, slot: 50), AUScrollMotionPolicy.floorPointsPerSecond)
        XCTAssertFalse(policy.evaluate(speed: 399, viewport: 100, slot: 50, onScreenAtRest: false))
        XCTAssertFalse(policy.isHolding)
    }

    func testAFlingHoldsAndSlowingDownReleasesWithHysteresis() {
        var policy = AUScrollMotionPolicy(minDwellMillis: 1_000)
        XCTAssertTrue(policy.evaluate(speed: 3_000, viewport: 800, slot: 250, onScreenAtRest: false))
        XCTAssertFalse(policy.evaluate(speed: 1_000, viewport: 800, slot: 250, onScreenAtRest: false),
                       "just under the hold speed is still above the release speed")
        XCTAssertTrue(policy.isHolding)
        XCTAssertTrue(policy.evaluate(speed: 600, viewport: 800, slot: 250, onScreenAtRest: false))
        XCTAssertFalse(policy.isHolding)
    }

    func testAFlingComingToRestOnScreenIsNeverHeld() {
        var policy = AUScrollMotionPolicy(minDwellMillis: 1_000)
        XCTAssertFalse(policy.evaluate(speed: 5_000, viewport: 800, slot: 250, onScreenAtRest: true))
        _ = policy.evaluate(speed: 5_000, viewport: 800, slot: 250, onScreenAtRest: false)
        XCTAssertTrue(policy.evaluate(speed: 5_000, viewport: 800, slot: 250, onScreenAtRest: true))
        XCTAssertFalse(policy.isHolding)
    }

    func testProjectionFollowsTheScrollViewDeceleration() {
        let normal = UIScrollView.DecelerationRate.normal.rawValue
        XCTAssertEqual(AUScrollMotionPolicy.projectedDistance(velocity: 0, decelerationRate: normal), 0)
        let distance = AUScrollMotionPolicy.projectedDistance(velocity: 3_000, decelerationRate: normal)
        XCTAssertEqual(distance, 3 * normal / (1 - normal), accuracy: 0.01)
        XCTAssertEqual(AUScrollMotionPolicy.projectedDistance(velocity: -3_000, decelerationRate: normal), -distance,
                       accuracy: 0.01)
        let fast = UIScrollView.DecelerationRate.fast.rawValue
        XCTAssertLessThan(AUScrollMotionPolicy.projectedDistance(velocity: 3_000, decelerationRate: fast), distance)
    }

    func testVelocityComesFromTheRecentWindow() {
        var estimator = AUScrollVelocityEstimator(window: 0.1)
        XCTAssertEqual(estimator.velocity, 0)
        estimator.add(time: 0, position: 1_000)
        XCTAssertEqual(estimator.velocity, 0, "one sample has no speed")
        estimator.add(time: 0.016, position: 952)
        estimator.add(time: 0.032, position: 904)
        XCTAssertEqual(estimator.velocity, -3_000, accuracy: 1)
        estimator.add(time: 0.3, position: 900)
        estimator.add(time: 0.316, position: 899)
        XCTAssertLessThan(abs(estimator.velocity), 300, "old samples no longer dominate")
    }
}

/// Scroll-aware loading on a real banner in a real scroll view: the fling hold, the prefetch-zone
/// gate, the drop between Prebid and GAM, and the host (bridge) API.
final class ScrollAwareLoadingTests: AudienzzLifecycleTestCase {

    private var window: UIWindow!
    private var scroll: UIScrollView!
    private var banner: AUBannerView!
    private var completions: [(ResultCode) -> Void] = []
    private var googleLoads = 0
    private var clock: TimeInterval = 0
    private var idle: (() -> Void)?

    override func tearDown() {
        banner?.removeFromSuperview()
        banner = nil
        window = nil
        completions = []
        super.tearDown()
    }

    private func spin(_ seconds: TimeInterval = 0.05) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    /// A lazy banner `slotTop` pt down a long scroll view, on a 390x844 screen, 200 pt margin.
    /// `tick` is how far the test clock advances per geometry sample.
    private func makeBanner(slotTop: CGFloat = 2_000, scrollAware: Bool = true, lazy: Bool = true,
                            tick: TimeInterval = 10) {
        window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        scroll = UIScrollView(frame: window.bounds)
        scroll.contentSize = CGSize(width: 390, height: 8_000)
        window.addSubview(scroll)
        window.isHidden = false
        banner = AUBannerView(configId: "config", adSize: CGSize(width: 300, height: 250),
                              adFormats: [.banner], isLazyLoad: lazy)
        banner.frame = CGRect(x: 0, y: slotTop, width: 300, height: 250)
        banner.prefetchMarginPoints = 200
        banner.scrollAwareLoading = scrollAware
        banner.demand = { [weak self] _, _, complete in self?.completions.append(complete) }
        banner.onLoadRequest = { [weak self] _ in self?.googleLoads += 1 }
        scroll.addSubview(banner)
        banner.createAd(with: AdManagerRequest(), gamBanner: UIView())
        if banner.scrollMotionTracker != nil {
            // A controllable clock and idle timer in place of CACurrentMediaTime / the main queue.
            banner.scrollMotionTracker = AUScrollMotionTracker(
                minDwellMillis: 1_000,
                now: { [weak self] in
                    guard let self else { return 0 }
                    self.clock += tick
                    return self.clock
                },
                scheduleIdle: { [weak self] _, block in
                    self?.idle = block
                    return DispatchWorkItem {}
                },
                onHoldChanged: { [weak banner] hold, speed, holdSpeed in
                    banner?.onMotionHoldChanged(hold: hold, speed: speed, holdSpeed: holdSpeed)
                }
            )
        }
        spin()
    }

    private func scrollTo(_ y: CGFloat) {
        scroll.contentOffset = CGPoint(x: 0, y: y)
    }

    /// Answers auction `index` with no bids, failing (rather than crashing) if it never started.
    private func answer(_ index: Int, file: StaticString = #filePath, line: UInt = #line) {
        guard completions.indices.contains(index) else {
            XCTFail("auction \(index) never started", file: file, line: line)
            return
        }
        completions[index](.prebidDemandNoBids)
    }

    private var held: Bool { banner.refreshController.blockReasons.contains(.fastScroll) }

    // MARK: - Native geometry

    func testASlotThatLeftThePrefetchZoneBeforePrebidAnsweredNeverReachesGAM() {
        makeBanner()
        XCTAssertEqual(completions.count, 0, "far below the fold: nothing yet")
        scrollTo(1_100) // slot at 900 pt: inside the 200 pt margin
        XCTAssertEqual(completions.count, 1)

        scrollTo(0)
        answer(0)
        spin()
        XCTAssertEqual(googleLoads, 0, "dropped before GAM")
        XCTAssertFalse(banner.refreshController.hasRequestInFlight)

        scrollTo(1_100)
        XCTAssertEqual(completions.count, 2, "the re-armed prefetch trigger takes a fresh auction")
        answer(1)
        spin()
        XCTAssertEqual(googleLoads, 1)
    }

    func testWithTheFlagOffASlotThatLeftTheZoneStillLoadsGAM() {
        makeBanner(scrollAware: false)
        scrollTo(1_100)
        XCTAssertEqual(completions.count, 1)
        scrollTo(0)
        answer(0)
        spin()
        XCTAssertEqual(googleLoads, 1)
    }

    func testAnEagerBannerIsNeverDropped() {
        makeBanner(lazy: false)
        XCTAssertEqual(completions.count, 1)
        answer(0)
        spin()
        XCTAssertEqual(googleLoads, 1, "eager banners are out of scope")
    }

    func testAFlingPastTheSlotHoldsItAndStoppingInRangeLoads() {
        // 4000 pt down, flung at ~3100 pt/s: even the projected stop leaves it below the screen.
        makeBanner(slotTop: 4_000, tick: 0.016)
        var offset: CGFloat = 0
        while offset < 3_000 {
            offset += 50
            scrollTo(offset)
        }
        XCTAssertTrue(held, "flinging past holds the slot")
        XCTAssertEqual(completions.count, 0, "it reached the prefetch zone mid-fling but must not auction")

        idle?() // scrolling stops with the slot 1000 pt down: inside the zone
        spin()
        XCTAssertFalse(held)
        XCTAssertEqual(completions.count, 1, "released in range: the first load starts")
    }

    func testAFlingThatWillStopWithTheSlotOnScreenIsNotHeld() {
        makeBanner(slotTop: 2_000, tick: 0.016)
        var offset: CGFloat = 0
        for _ in 0..<6 {
            offset += 50
            scrollTo(offset)
        }
        XCTAssertFalse(held, "the projected stop puts the slot on screen: prefetch as usual")
    }

    // MARK: - Host-reported motion (Flutter / React Native)

    func testAHostFlingHoldsTheFirstLoadAndReleasingInRangeLoads() {
        makeBanner()
        banner.setHostMotionState(hold: true, inZone: true)
        XCTAssertTrue(held)
        XCTAssertEqual(completions.count, 0)
        banner.setHostMotionState(hold: false, inZone: true)
        XCTAssertFalse(held)
        XCTAssertEqual(completions.count, 1)
        answer(0)
        spin()
        XCTAssertEqual(googleLoads, 1)
    }

    func testAHostReleaseOutOfRangeKeepsTheFirstLoadPending() {
        makeBanner()
        banner.setHostMotionState(hold: true, inZone: false)
        banner.setHostMotionState(hold: false, inZone: false)
        XCTAssertEqual(completions.count, 0)
        banner.setHostMotionState(hold: false, inZone: true)
        XCTAssertEqual(completions.count, 1, "coming into range takes the deferred first load")
    }

    func testAHostSlotScrolledAwayMidAuctionIsDroppedAndReloadsOnReturn() {
        makeBanner()
        banner.setHostMotionState(hold: false, inZone: false)
        banner.setHostMotionState(hold: false, inZone: true)
        XCTAssertEqual(completions.count, 1)
        banner.setHostMotionState(hold: false, inZone: false)
        answer(0)
        spin()
        XCTAssertEqual(googleLoads, 0)
        banner.setHostMotionState(hold: false, inZone: true)
        XCTAssertEqual(completions.count, 2)
        answer(1)
        spin()
        XCTAssertEqual(googleLoads, 1)
    }

    func testAHostReleaseDoesNotClearAPublisherPause() {
        makeBanner()
        banner.refreshController.block(.publisher)
        banner.setHostMotionState(hold: true, inZone: true)
        banner.setHostMotionState(hold: false, inZone: true)
        XCTAssertTrue(banner.refreshController.blockReasons.contains(.publisher))
    }

    func testHostMotionIsIgnoredUnlessScrollAwareLoadingIsOn() {
        makeBanner(scrollAware: false)
        banner.setHostMotionState(hold: true, inZone: false)
        XCTAssertFalse(held)
    }
}

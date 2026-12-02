import XCTest
import UIKit
@testable import AudienzziOSSDK

/// `VisibleView.distanceObserver`: the signed distance to the visible area that clear distance and
/// refresh on return are decided from.
@MainActor
final class SlotDistanceTests: XCTestCase {

    private final class Probe: VisibleView {}

    private var window: UIWindow!
    private var reported: [CGFloat] = []

    override func setUp() {
        super.setUp()
        MainActor.assumeIsolated {
            window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
            window.isHidden = false
            reported = []
        }
    }

    override func tearDown() {
        MainActor.assumeIsolated {
            window.isHidden = true
            window = nil
        }
        super.tearDown()
    }

    private func settle() {
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    }

    private func observe(_ probe: Probe) {
        probe.distanceObserver = { [unowned self] in reported.append($0) }
    }

    /// A vertical feed: a 390x844 scroll view with an ad of 320x50 at `y` on a tall page.
    private func vertical(adAt y: CGFloat) -> (UIScrollView, Probe) {
        let scrollView = UIScrollView(frame: window.bounds)
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.contentSize = CGSize(width: 390, height: 10_000)
        window.addSubview(scrollView)
        let probe = Probe(frame: CGRect(x: 0, y: y, width: 320, height: 50))
        probe.prefetchMarginPoints = 0
        scrollView.addSubview(probe)
        observe(probe)
        settle()
        return (scrollView, probe)
    }

    func testBelowTheFoldTheDistanceIsTheGapToTheViewportBottom() {
        let (_, _) = vertical(adAt: 2000)
        XCTAssertEqual(reported.last, 2000 - 844)
    }

    func testScrollingTowardsTheSlotShrinksTheDistanceThenItGoesNegative() {
        let (scrollView, _) = vertical(adAt: 2000)
        scrollView.contentOffset = CGPoint(x: 0, y: 1000)
        XCTAssertEqual(reported.last, 2000 - 1000 - 844)
        scrollView.contentOffset = CGPoint(x: 0, y: 1200)
        XCTAssertEqual(reported.last, -44, "overlapping the viewport by 44 pt")
        scrollView.contentOffset = CGPoint(x: 0, y: 2050)
        XCTAssertEqual(reported.last, 0, "the bottom edge touches the viewport top")
        scrollView.contentOffset = CGPoint(x: 0, y: 3050)
        XCTAssertEqual(reported.last, 1000, "1000 pt above the viewport")
    }

    func testEachScrollStepIsStillOneEvaluation() {
        let (scrollView, probe) = vertical(adAt: 2000)
        let evaluations = probe.visibilityEvaluationCount
        let reports = reported.count
        for step in 1...10 { scrollView.contentOffset = CGPoint(x: 0, y: CGFloat(step) * 7) }
        XCTAssertEqual(probe.visibilityEvaluationCount - evaluations, 10)
        XCTAssertEqual(reported.count - reports, 10, "one distance per evaluation")
    }

    func testAHorizontalPagerMeasuresSideways() {
        let pager = UIScrollView(frame: CGRect(x: 0, y: 100, width: 390, height: 250))
        pager.contentSize = CGSize(width: 390 * 5, height: 250)
        window.addSubview(pager)
        let probe = Probe(frame: CGRect(x: 390 * 3 + 35, y: 0, width: 320, height: 250))
        probe.prefetchMarginPoints = 0
        pager.addSubview(probe)
        observe(probe)
        settle()
        XCTAssertEqual(reported.last, 390 * 3 + 35 - 390, "two and a bit pages to the right")
        pager.contentOffset = CGPoint(x: 390 * 3, y: 0)
        XCTAssertEqual(reported.last, -250,
                       "on screen; the larger axis wins: it overlaps the pager by its full height")
    }

    func testAPagerBelowTheFoldIsAsFarAwayAsThePager() {
        let feed = UIScrollView(frame: window.bounds)
        feed.contentInsetAdjustmentBehavior = .never
        feed.contentSize = CGSize(width: 390, height: 10_000)
        window.addSubview(feed)
        let pager = UIScrollView(frame: CGRect(x: 0, y: 3000, width: 390, height: 250))
        pager.contentSize = CGSize(width: 390 * 5, height: 250)
        feed.addSubview(pager)
        let probe = Probe(frame: CGRect(x: 35, y: 0, width: 320, height: 250))
        probe.prefetchMarginPoints = 0
        pager.addSubview(probe)
        observe(probe)
        settle()
        XCTAssertEqual(reported.last, 3000 - 844, "not infinity: the pager is merely below the fold")
    }

    func testHiddenTransparentOrCollapsedIsInfinitelyFar() {
        let (scrollView, probe) = vertical(adAt: 100)
        XCTAssertLessThan(reported.last ?? 0, 0)
        scrollView.isHidden = true
        XCTAssertEqual(reported.last, .infinity, "a hidden ancestor")
        scrollView.isHidden = false
        probe.alpha = 0
        XCTAssertEqual(reported.last, .infinity, "transparent")
        probe.alpha = 1
        XCTAssertLessThan(reported.last ?? 0, 0)
        probe.frame.size.height = 0
        XCTAssertEqual(reported.last, .infinity, "collapsed")
    }

    func testLeavingTheWindowIsInfinitelyFar() {
        let (scrollView, _) = vertical(adAt: 100)
        scrollView.removeFromSuperview()
        XCTAssertEqual(reported.last, .infinity)
    }

    func testNothingIsMeasuredWithoutAnObserver() {
        let (scrollView, probe) = vertical(adAt: 100)
        probe.distanceObserver = nil
        let reports = reported.count
        scrollView.contentOffset = CGPoint(x: 0, y: 30)
        XCTAssertEqual(reported.count, reports)
    }
}

import XCTest
@testable import AudienzziOSSDK

/// The state machine behind clear distance and refresh on return, without any views.
final class AUSlotDistanceZonesTests: XCTestCase {

    private func feed(_ zones: inout AUSlotDistanceZones, _ distances: [CGFloat]) -> [[AUSlotDistanceZones.Edge]] {
        distances.map { zones.update(distance: $0) }
    }

    func testTheFirstApproachIsNotAReturn() {
        var zones = AUSlotDistanceZones(returnDistance: 0, clearDistance: nil)
        XCTAssertEqual(feed(&zones, [1500, 700, 100, 0, -50]).flatMap { $0 }, [],
                       "a slot prefetched below the fold and then scrolled to has not been away")
    }

    func testComingBackAfterHavingBeenWithinAndThenBeyondIsAReturn() {
        var zones = AUSlotDistanceZones(returnDistance: 0, clearDistance: nil)
        XCTAssertEqual(feed(&zones, [-10, 30, 400, 5]), [[], [.leftReturn], [], []])
        XCTAssertEqual(zones.update(distance: 0), [.returned], "touching the visible area is back for 0")
        XCTAssertEqual(zones.update(distance: -20), [], "staying within is one return, not many")
        XCTAssertEqual(feed(&zones, [10, -1]), [[.leftReturn], [.returned]], "and every further round trip is another")
    }

    func testAReturnDistanceAboveZeroCountsBeforeTheSlotIsOnScreen() {
        var zones = AUSlotDistanceZones(returnDistance: 700, clearDistance: nil)
        XCTAssertEqual(feed(&zones, [650, 900, 701]).flatMap { $0 }, [.leftReturn])
        XCTAssertEqual(zones.update(distance: 700), [.returned])
    }

    func testANegativeReturnDistanceIsTreatedAsZero() {
        let zones = AUSlotDistanceZones(returnDistance: -5, clearDistance: nil)
        XCTAssertEqual(zones.returnDistance, 0)
    }

    func testClearNeedsArmingAndFiresOncePerArming() {
        var zones = AUSlotDistanceZones(returnDistance: 700, clearDistance: 2000)
        XCTAssertEqual(zones.update(distance: 5000), [], "nothing loaded yet: nothing to clear")
        zones.armClear()
        XCTAssertEqual(zones.update(distance: 2000), [], "at the clear distance is not beyond it")
        XCTAssertEqual(zones.update(distance: 2001), [.exceededClear])
        XCTAssertFalse(zones.clearArmed)
        XCTAssertEqual(zones.update(distance: 3000), [], "once")
        zones.armClear()
        XCTAssertEqual(zones.update(distance: 3000), [.exceededClear],
                       "armed while already beyond (an auction that finished far away) clears at once")
    }

    func testAnUnknownDistanceChangesNothing() {
        var zones = AUSlotDistanceZones(returnDistance: 0, clearDistance: 2000)
        zones.armClear()
        XCTAssertEqual(zones.update(distance: -10), [])
        XCTAssertEqual(zones.update(distance: .infinity), [], "hidden or detached was not scrolled away")
        XCTAssertTrue(zones.clearArmed)
        XCTAssertEqual(zones.update(distance: -10), [], "nor did it return")
        XCTAssertEqual(zones.update(distance: 2500), [.leftReturn, .exceededClear], "a real distance still counts")
    }

    func testANewCreativeWaitsForItsOwnFirstApproach() {
        var zones = AUSlotDistanceZones(returnDistance: 0, clearDistance: nil)
        XCTAssertEqual(feed(&zones, [-10, 300]), [[], [.leftReturn]])
        zones.creativeLoaded()  // loaded while away
        XCTAssertEqual(zones.update(distance: 0), [], "its first approach is not a return")
        XCTAssertEqual(feed(&zones, [300, 0]), [[.leftReturn], [.returned]])

        zones.creativeLoaded()  // loaded while within (a return refresh)
        XCTAssertEqual(feed(&zones, [300, -5]), [[.leftReturn], [.returned]], "within stays within")
    }

    func testWithoutAClearDistanceNothingIsCleared() {
        var zones = AUSlotDistanceZones(returnDistance: 0, clearDistance: nil)
        zones.armClear()
        XCTAssertEqual(zones.update(distance: .infinity), [])
    }

    func testNaNIsIgnored() {
        var zones = AUSlotDistanceZones(returnDistance: 0, clearDistance: 10)
        zones.armClear()
        XCTAssertEqual(zones.update(distance: .nan), [])
        XCTAssertTrue(zones.clearArmed)
    }
}

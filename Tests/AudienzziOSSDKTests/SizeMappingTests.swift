import XCTest
import UIKit
import GoogleMobileAds
@testable import AudienzziOSSDK

/// `config.sizeMapping`: the matched rule's lists replace the top-level ones, before the fit filter.
@MainActor
final class SizeMappingTests: AudienzzLifecycleTestCase {
    private typealias Rule = RemoteAdConfiguration.SizeMappingRule

    private let rules = [
        Rule(minWidthDp: 970, minHeightDp: 600, googleAdSizes: ["970x250", "800x250", "728x90"],
             prebidAdSizes: ["970x250", "800x250", "728x90"]),
        Rule(minWidthDp: 728, googleAdSizes: ["800x250", "728x90"], prebidAdSizes: ["800x250", "728x90"]),
        Rule(minWidthDp: 0, googleAdSizes: ["320x50", "300x250"], prebidAdSizes: ["320x50", "300x250"]),
    ]

    private func match(_ width: CGFloat, _ height: CGFloat, _ rules: [Rule]? = nil) -> Int? {
        AUSizeMapping.match(rules ?? self.rules, space: .init(width: width, viewportHeight: height))?.minWidthDp
    }

    // MARK: - Rule selection

    func testBoundaryWidthMatchesOneLessDoesNot() {
        XCTAssertEqual(match(728, 1000), 728)
        XCTAssertEqual(match(727, 1000), 0)
        XCTAssertEqual(match(970, 600), 970)
        XCTAssertEqual(match(969, 1000), 728)
    }

    func testAMinHeightMissFallsThroughToTheNextRule() {
        XCTAssertEqual(match(1180, 599), 728)
    }

    func testNoMatchUsesTheTopLevelLists() throws {
        let narrow = [Rule(minWidthDp: 728, googleAdSizes: ["728x90"], prebidAdSizes: ["728x90"])]
        XCTAssertNil(match(393, 852, narrow))
        let config = try self.config(mapping: #"[{"minWidthDp":728,"googleAdSizes":["728x90"]}]"#)
        let (adjusted, rule) = AURemoteConfigBannerView.sizeAdjusted(config, space: .init(width: 393, viewportHeight: 852))
        XCTAssertNil(rule)
        XCTAssertEqual(adjusted.gamConfig.adSizes, config.gamConfig.adSizes)
        XCTAssertEqual(adjusted.prebidConfig.adSizes, config.prebidConfig.adSizes)
    }

    func testUnsortedInputIsSorted() throws {
        XCTAssertEqual(match(800, 1000, rules.reversed()), 728)
        let decoded = try XCTUnwrap(try config(mapping: """
            [{"minWidthDp":0,"googleAdSizes":["320x50"]},{"minWidthDp":970,"googleAdSizes":["970x250"]},
             {"minWidthDp":728,"googleAdSizes":["728x90"]}]
            """).config.sizeMapping)
        XCTAssertEqual(decoded.map(\.minWidthDp), [970, 728, 0])
    }

    // MARK: - Config parsing

    private let topLevel = #"["320x50","300x250","728x90","970x250"]"#

    private func config(mapping: String?, fitFilter: String? = nil) throws -> RemoteAdConfiguration {
        let mappingField = mapping.map { ",\"sizeMapping\":\($0)" } ?? ""
        let fitField = fitFilter.map { ",\"fitFilter\":\($0)" } ?? ""
        return try JSONDecoder().decode(RemoteAdConfiguration.self, from: Data("""
        {"id":"sm", "config":{"adType":"banner","lazyLoad":true\(fitField)\(mappingField)},
         "gamConfig":{"adUnitPath":"/test/sm","adSizes":\(topLevel)},
         "prebidConfig":{"placementId":"p","adSizes":\(topLevel)},
         "targeting":{"position":"top"}}
        """.utf8))
    }

    func testAbsentOrEmptyIsOff() throws {
        XCTAssertNil(try config(mapping: nil).config.sizeMapping)
        XCTAssertNil(try config(mapping: "[]").config.sizeMapping)
        XCTAssertNil(try config(mapping: "\"yes\"").config.sizeMapping, "malformed: off, the config survives")
    }

    func testMalformedRulesAndSizesAreDropped() throws {
        let rules = try XCTUnwrap(try config(mapping: """
            [{"minWidthDp":-1,"googleAdSizes":["320x50"]},
             {"minWidthDp":"728","googleAdSizes":["728x90"]},
             {"minWidthDp":500.5,"googleAdSizes":["468x60"]},
             {"minWidthDp":400,"googleAdSizes":["bad","0x50"],"prebidAdSizes":[]},
             {"minWidthDp":300,"minHeightDp":0,"googleAdSizes":["300x250"]},
             {"minWidthDp":0,"googleAdSizes":["320x50","x",7,"300x250"]}]
            """).config.sizeMapping)
        XCTAssertEqual(rules, [Rule(minWidthDp: 0, googleAdSizes: ["320x50", "300x250"], prebidAdSizes: [])])
        XCTAssertNil(try config(mapping: #"[{"minWidthDp":-5,"googleAdSizes":["320x50"]}]"#).config.sizeMapping)
    }

    func testCacheRoundTripKeepsTheRules() throws {
        let original = try config(mapping: """
            [{"minWidthDp":728,"minHeightDp":500,"googleAdSizes":["728x90"]},{"minWidthDp":0,"prebidAdSizes":["320x50"]}]
            """)
        let decoded = try JSONDecoder().decode(RemoteAdConfiguration.self, from: JSONEncoder().encode(original))
        XCTAssertEqual(decoded.config.sizeMapping, original.config.sizeMapping)
        XCTAssertEqual(decoded.config.sizeMapping?.count, 2)
    }

    // MARK: - The banner

    private let standardMapping = """
        [{"minWidthDp":0,"googleAdSizes":["320x50","300x250"],"prebidAdSizes":["320x50","300x250"]},
         {"minWidthDp":970,"minHeightDp":600,"googleAdSizes":["970x250","800x250","728x90"],
          "prebidAdSizes":["970x250","800x250","728x90"]},
         {"minWidthDp":728,"googleAdSizes":["800x250","728x90"],"prebidAdSizes":["800x250","728x90"]}]
        """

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

    private func loadSlot(mapping: String?, fitFilter: String? = nil, width: CGFloat, height: CGFloat) throws {
        AudienzzRemoteConfig.shared.setAdUnitConfigsForTesting([try config(mapping: mapping, fitFilter: fitFilter)])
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
        owner = AURemoteConfigBannerView(adConfigId: "sm")
        owner.loadGoogle = { [unowned self] view, _ in google = view }
        owner.load(in: container, rootViewController: host)
    }

    private var banner: AUBannerView? { container.subviews.compactMap { $0 as? AUBannerView }.first }

    private func requestedGamSizes() throws -> [String] {
        let view = try XCTUnwrap(banner?.eventHandler?.gamView)
        return (view.validAdSizes ?? []).map {
            let size = adSizeFor(nsValue: $0).size
            return "\(Int(size.width))x\(Int(size.height))"
        }
    }

    func testMappingWithTheFitFilterOff() throws {
        try loadSlot(mapping: standardMapping, width: 820, height: 1180)
        XCTAssertEqual(try requestedGamSizes(), ["800x250", "728x90"])
        XCTAssertEqual(banner?.adSize, CGSize(width: 800, height: 250))
        XCTAssertEqual(owner.slotTargeting.effective["au_sm"], ["728"])
        XCTAssertEqual(owner.slotTargeting.effective["au_bp"], ["820"], "au_bp as with the fit filter")
        XCTAssertEqual(owner.slotTargeting.effective["position"], ["top"])
    }

    func testMappingWithTheFitFilterOnCutsTheChosenRule() throws {
        // 1000 x 500 misses the 970 rule's minHeight, so the 728 rule matches; its 800x250 is
        // taller than 35 % of 500 and is filtered out.
        try loadSlot(mapping: standardMapping, fitFilter: #"{"maxHeightRatio":0.35}"#, width: 1000, height: 500)
        XCTAssertEqual(try requestedGamSizes(), ["728x90"])
        XCTAssertEqual(owner.slotTargeting.effective["au_sm"], ["728"])
        XCTAssertEqual(owner.slotTargeting.effective["au_bp"], ["1000"])
    }

    func testAnEmptyPrebidListServesGamOnly() throws {
        try loadSlot(mapping: #"[{"minWidthDp":0,"googleAdSizes":["320x50"],"prebidAdSizes":[]}]"#,
                     width: 393, height: 852)
        XCTAssertEqual(try requestedGamSizes(), ["320x50"])
        XCTAssertEqual(banner?.headerBiddingEnabled, false)
    }

    func testAnEmptyGamListSendsNoRequest() throws {
        try loadSlot(mapping: #"[{"minWidthDp":0,"prebidAdSizes":["320x50"]}]"#, width: 393, height: 852)
        XCTAssertNil(banner)
        XCTAssertNil(google)
    }

    func testNoMatchKeepsTheTopLevelListsAndSendsNoAuSm() throws {
        try loadSlot(mapping: #"[{"minWidthDp":728,"googleAdSizes":["728x90"]}]"#, width: 393, height: 852)
        XCTAssertEqual(try requestedGamSizes(), ["320x50", "300x250", "728x90", "970x250"])
        XCTAssertNil(owner.slotTargeting.effective["au_sm"])
        XCTAssertEqual(owner.slotTargeting.effective["au_bp"], ["390"])
    }

    func testOffSendsNeitherKey() throws {
        try loadSlot(mapping: nil, width: 393, height: 852)
        XCTAssertNil(owner.slotTargeting.effective["au_sm"])
        XCTAssertNil(owner.slotTargeting.effective["au_bp"])
    }

    /// Rotation before the request switches the rule (0 → 728): rebuilt once, then the new banner's
    /// request goes out without another rebuild.
    func testARotationThatSwitchesTheRuleRebuildsExactlyOnce() throws {
        try loadSlot(mapping: standardMapping, width: 393, height: 852)
        let portrait = try XCTUnwrap(banner)
        XCTAssertEqual(owner.slotTargeting.effective["au_sm"], ["0"])
        let requested = expectation(description: "the rebuilt banner reaches Google")
        owner.loadGoogle = { [unowned self] view, _ in google = view; requested.fulfill() }
        window.frame = CGRect(x: 0, y: 0, width: 852, height: 393)
        host.view.layoutIfNeeded()
        portrait.refreshVisibilityNow()
        let rebuilt = expectation(for: NSPredicate { [unowned self] _, _ in
            MainActor.assumeIsolated { self.banner.map { $0 !== portrait } ?? false }
        }, evaluatedWith: nil)
        wait(for: [rebuilt], timeout: 5)
        let landscape = try XCTUnwrap(banner)
        landscape.refreshVisibilityNow()
        wait(for: [requested], timeout: 5)
        XCTAssertTrue(landscape === banner, "no second rebuild")
        XCTAssertEqual(try requestedGamSizes(), ["800x250", "728x90"])
        XCTAssertEqual(owner.slotTargeting.effective["au_sm"], ["728"])
        XCTAssertEqual(owner.slotTargeting.effective["au_bp"], ["850"])
    }
}

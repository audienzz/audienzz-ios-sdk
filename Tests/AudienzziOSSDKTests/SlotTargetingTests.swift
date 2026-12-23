import XCTest
import UIKit
import GoogleMobileAds
@testable import PrebidMobile
@testable import AudienzziOSSDK

/// Per-slot key-values (`position = wideboard_3`): GAM gets them between the global targeting and
/// the SDK's keys; Prebid gets them through the ad unit's own global ORTB, whose
/// `app.content.keywords` must carry the global key-values too because Prebid replaces a string
/// rather than merging it.
final class SlotTargetingTests: AudienzzLifecycleTestCase {

    private var window: UIWindow!

    override func setUp() {
        super.setUp()
        Audienzz.shared.pageImpression("article")
        window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.isHidden = false
        AUTargeting.shared.clearGlobalTargeting()
    }

    override func tearDown() {
        AUTargeting.shared.clearGlobalTargeting()
        MainActor.assumeIsolated { AudienzzRemoteConfig.shared.setAdUnitConfigsForTesting(nil) }
        window = nil
        super.tearDown()
    }

    private func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.3)) }

    private func keywords(_ ortb: String?) -> String? {
        AUSlotTargeting.globalKeywords(in: ortb)
    }

    // MARK: - The keyword string

    func testSlotKeywordsAreAppendedToTheGlobalOnes() {
        let merged = AUSlotTargeting.mergedKeywords(
            global: "department=accueil", slot: ["position": ["wideboard_3"]])
        XCTAssertEqual(merged, "department=accueil,position=wideboard_3")
    }

    func testWithoutGlobalKeywordsOnlyTheSlotsAreSent() {
        XCTAssertEqual(AUSlotTargeting.mergedKeywords(global: nil, slot: ["position": ["top"]]), "position=top")
        XCTAssertEqual(AUSlotTargeting.mergedKeywords(global: " ", slot: ["position": ["top"]]), "position=top")
    }

    func testASlotKeyReplacesTheGlobalKeyOfTheSameName() {
        let merged = AUSlotTargeting.mergedKeywords(
            global: "position=global, department=accueil, position=other",
            slot: ["position": ["wideboard_3"]])
        XCTAssertEqual(merged, "department=accueil,position=wideboard_3")
    }

    func testAGlobalSDKOwnedKeyIsDroppedFromTheKeywords() {
        let merged = AUSlotTargeting.mergedKeywords(
            global: "au_bp=9999,department=accueil", slot: ["position": ["top"]])
        XCTAssertEqual(merged, "department=accueil,position=top")
    }

    func testSDKOwnedKeysComeOnlyFromTheSDKLayer() {
        let slot = AUSlotTargeting()
        slot.setRemote(["au_bp": ["1"], "position": ["top"]])
        slot.add(key: "au_sm", value: "2")
        XCTAssertNil(slot.effective["au_bp"], "the ad config cannot set au_bp")
        XCTAssertNil(slot.effective["au_sm"], "nor the publisher au_sm")
        XCTAssertEqual(slot.effective["position"], ["top"])
        slot.setSdk(["au_bp": "390", "au_sm": "0", "other": "x"])
        XCTAssertEqual(slot.effective["au_bp"], ["390"])
        XCTAssertEqual(slot.effective["au_sm"], ["0"])
        XCTAssertNil(slot.effective["other"], "the SDK layer holds only SDK-owned keys")
        slot.setSdk([:])
        XCTAssertNil(slot.effective["au_bp"])
    }

    func testSeveralValuesBecomeOnePairEachInAStableOrder() {
        let merged = AUSlotTargeting.mergedKeywords(
            global: "keywordwithoutvalue", slot: ["b": ["2", "1"], "a": ["x"]])
        XCTAssertEqual(merged, "keywordwithoutvalue,a=x,b=1,b=2")
    }

    func testAnEmptySlotLeavesThePrebidAdUnitWithoutItsOwnConfig() {
        XCTAssertNil(AUSlotTargeting().prebidOrtb(globalOrtb: #"{"app":{"content":{"keywords":"a=b"}}}"#))
    }

    func testThePrebidConfigCarriesOnlyTheKeywords() throws {
        let slot = AUSlotTargeting()
        slot.add(key: "position", value: "wideboard_3")
        let ortb = try XCTUnwrap(slot.prebidOrtb(
            globalOrtb: #"{"source":{"schain":{"ver":"1.0"}},"app":{"content":{"keywords":"department=accueil"}}}"#))
        XCTAssertEqual(ortb, #"{"app":{"content":{"keywords":"department=accueil,position=wideboard_3"}}}"#,
                       "the schain stays in the global config; Prebid deep-merges the two")
    }

    /// What Prebid itself builds from the two configs: the slot string wins, everything else of the
    /// global config survives.
    func testPrebidsOwnMergeKeepsTheSchainAndSendsTheCombinedString() throws {
        let global = #"{"source":{"schain":{"ver":"1.0","complete":1}},"app":{"content":{"keywords":"department=accueil","language":"fr"}}}"#
        let slot = AUSlotTargeting()
        slot.add(key: "position", value: "wideboard_3")
        let merged = ArbitraryORTBService.merge(
            sdkORTB: ["imp": [["id": "1"]]], impORTB: nil,
            globalAdUnitORTB: slot.prebidOrtb(globalOrtb: global), globalORTB: global)
        let app = try XCTUnwrap(merged["app"] as? [String: Any])
        let content = try XCTUnwrap(app["content"] as? [String: Any])
        XCTAssertEqual(content["keywords"] as? String, "department=accueil,position=wideboard_3")
        XCTAssertEqual(content["language"] as? String, "fr")
        XCTAssertNotNil((merged["source"] as? [String: Any])?["schain"])
    }

    // MARK: - Layers and cleaning

    func testThePublisherAndTheAdConfigAddUp() {
        let slot = AUSlotTargeting()
        slot.setRemote(["position": ["from-config"], "zone": ["home"]])
        slot.add(key: "position", value: "from-app")
        XCTAssertEqual(slot.effective, ["position": ["from-app", "from-config"], "zone": ["home"]],
                       "a key both set sends the values of both")
        XCTAssertEqual(slot.gamTargeting["position"], "from-app,from-config")
        slot.clear()
        XCTAssertEqual(slot.effective, ["position": ["from-config"], "zone": ["home"]],
                       "clearing removes only the publisher's values")
    }

    func testAValueBothSetIsSentOnce() {
        let slot = AUSlotTargeting()
        slot.setRemote(["position": ["wideboard_3"]])
        slot.add(key: "position", values: ["wideboard_3", "top"])
        XCTAssertEqual(slot.effective["position"], ["top", "wideboard_3"])
        XCTAssertEqual(AUSlotTargeting.mergedKeywords(global: nil, slot: slot.effective),
                       "position=top,position=wideboard_3")
    }

    func testThePublishersRemoveAndUpdateLeaveTheAdConfigsValues() {
        let slot = AUSlotTargeting()
        slot.setRemote(["position": ["wideboard_3"]])
        slot.add(key: "position", value: "top")
        slot.update(key: "position", values: ["bottom"])
        XCTAssertEqual(slot.effective["position"], ["bottom", "wideboard_3"], "update replaces only the app's values")
        slot.update(key: "position", values: [])
        XCTAssertEqual(slot.effective["position"], ["wideboard_3"])
        slot.add(key: "position", value: "top")
        slot.remove(key: "position")
        XCTAssertEqual(slot.effective["position"], ["wideboard_3"], "remove takes only the app's values")
        slot.replace(with: ["position": ["top"]])
        slot.setRemote(nil)
        XCTAssertEqual(slot.effective["position"], ["top"], "a new ad config leaves the app's values")
    }

    func testSetReplacesOnlyThePublishersKeys() {
        let slot = AUSlotTargeting()
        slot.setRemote(["zone": ["home"]])
        slot.add(key: "old", value: "1")
        slot.replace(with: ["position": ["a", "b"], " ": ["x"], "e": []])
        XCTAssertEqual(slot.effective, ["position": ["a", "b"], "zone": ["home"]])
        slot.replace(with: [:])
        XCTAssertEqual(slot.effective, ["zone": ["home"]])
    }

    func testAddAndUpdateReplaceAKeysValuesLikeGlobalTargeting() {
        let slot = AUSlotTargeting()
        slot.add(key: "k", values: ["1", "2"])
        slot.add(key: "k", value: "2")
        XCTAssertEqual(slot.effective["k"], ["2"])
        slot.update(key: "k", values: ["3"])
        XCTAssertEqual(slot.effective["k"], ["3"])
        slot.update(key: "k", values: [])
        XCTAssertNil(slot.effective["k"])
    }

    func testKeysThatWouldBreakTheStringAreDroppedAndValuesSplit() {
        let slot = AUSlotTargeting()
        slot.add(key: "a,b", value: "x")
        slot.add(key: "a=b", value: "x")
        slot.add(key: " ", value: "x")
        slot.add(key: " k ", values: ["1, 2", " "])
        XCTAssertEqual(slot.effective, ["k": ["1", "2"]])
    }

    // MARK: - Auctions

    private func banner(headerBidding: Bool = true) -> (AUBannerView, () -> [AdManagerRequest]) {
        let banner = AUBannerView(configId: "", adSize: CGSize(width: 320, height: 50),
                                  adFormats: [.banner], isLazyLoad: false)
        banner.headerBiddingEnabled = headerBidding
        banner.hostScreenOverride = "article" as NSString
        banner.frame = CGRect(x: 0, y: 100, width: 320, height: 50)
        window.addSubview(banner)
        var sent: [AdManagerRequest] = []
        banner.onLoadRequest = { sent.append($0 as! AdManagerRequest) }
        return (banner, { sent })
    }

    func testABannerSendsItsKeyValuesToGamAndPrebid() {
        AUTargeting.shared.addGlobalTargeting(key: "department", value: "accueil")
        AUTargeting.shared.addGlobalTargeting(key: "position", value: "global")
        let (view, sent) = banner()
        defer { view.destroy() }
        view.addSlotTargeting(key: "position", value: "wideboard_3")
        view.addSlotTargeting(key: "au_sdk", value: "spoofed")
        view.createAd(with: AdManagerRequest(), gamBanner: UIView())
        settle()

        let gam = sent().first?.customTargeting
        XCTAssertEqual(gam?["position"] as? String, "wideboard_3", "the slot overrides the global key")
        XCTAssertEqual(gam?["department"] as? String, "accueil")
        XCTAssertTrue((gam?["au_sdk"] as? String)?.hasPrefix("ios") == true, "a slot cannot override SDK keys")
        // SDK keys are a GAM concept; Prebid gets the slot's keys as they are, like the global ones.
        XCTAssertEqual(keywords(view.adUnit.getGlobalOrtbConfig()),
                       "department=accueil,au_sdk=spoofed,position=wideboard_3")
    }

    func testAGlobalChangeReachesTheSlotStringAtTheNextAuction() {
        let (view, _) = banner()
        defer { view.destroy() }
        view.addSlotTargeting(key: "position", value: "top")
        view.createAd(with: AdManagerRequest(), gamBanner: UIView())
        settle()
        XCTAssertEqual(keywords(view.adUnit.getGlobalOrtbConfig()), "position=top")

        AUTargeting.shared.addGlobalTargeting(key: "department", value: "sport")
        view.clearSlotTargeting()
        view.addSlotTargeting(key: "position", value: "bottom")
        view.notifyAdLoadCompleted(rendered: true)
        view.reloadAd()
        settle()
        XCTAssertEqual(keywords(view.adUnit.getGlobalOrtbConfig()), "department=sport,position=bottom")
    }

    func testABannerWithoutKeyValuesLeavesThePrebidAdUnitAlone() {
        AUTargeting.shared.addGlobalTargeting(key: "department", value: "accueil")
        let (view, _) = banner()
        defer { view.destroy() }
        view.createAd(with: AdManagerRequest(), gamBanner: UIView())
        settle()
        XCTAssertNil(view.adUnit.getGlobalOrtbConfig())
    }

    func testAGamOnlyBannerStillSendsItsKeyValuesToGam() {
        let (view, sent) = banner(headerBidding: false)
        defer { view.destroy() }
        view.addSlotTargeting(key: "position", value: "wideboard_3")
        view.createAd(with: AdManagerRequest(), gamBanner: UIView())
        settle()
        XCTAssertEqual(sent().first?.customTargeting?["position"] as? String, "wideboard_3")
    }

    func testTheRemoteInterstitialSendsTheAdConfigsKeyValues() {
        AUTargeting.shared.addGlobalTargeting(key: "department", value: "accueil")
        let owner = AURemoteConfigInterstitial(adConfigId: "probe")
        defer { owner.destroy() }
        owner.configuration = { _ in ("", "/gam/int", [CGSize(width: 320, height: 480)]) }
        owner.remoteTargeting = { _ in ["position": ["interstitial"], "zone": ["home"]] }
        owner.isForeground = { true }
        owner.addSlotTargeting(key: "zone", value: "article")
        var sent: AdManagerRequest?
        var prebidOrtb: String?
        let realDemand = owner.demand
        owner.demand = { unit, request, reply in
            sent = request
            prebidOrtb = unit.getGlobalOrtbConfig()
            realDemand(unit, request, reply)
        }
        owner.loadOverride = { _ in }
        owner.prefetch { _ in }
        settle()
        XCTAssertEqual(sent?.customTargeting?["position"] as? String, "interstitial")
        XCTAssertEqual(sent?.customTargeting?["zone"] as? String, "article,home", "the two add up")
        XCTAssertEqual(keywords(prebidOrtb), "department=accueil,position=interstitial,zone=article,zone=home")
    }

    // MARK: - The ad config

    private static func decode(targeting: String) throws -> RemoteAdConfiguration {
        let json = """
        {"id": "x", "config": {"adType": "banner"},
         "gamConfig": {"adUnitPath": "/1234/unit", "adSizes": ["320x50"]},
         "prebidConfig": {"placementId": "placement", "adSizes": ["320x50"]}\(targeting)}
        """
        return try JSONDecoder().decode(RemoteAdConfiguration.self, from: Data(json.utf8))
    }

    func testTheAdConfigTargetingTakesStringsAndListsAndDropsTheRest() throws {
        let config = try Self.decode(targeting: """
        , "targeting": {"position": "wideboard_3", "zone": ["a", 1, "b"], "n": 5, "o": {"x": 1}, "e": []}
        """)
        XCTAssertEqual(config.targeting, ["position": ["wideboard_3"], "zone": ["a", "b"]])
    }

    func testAMissingOrMalformedTargetingNeverFailsTheConfig() throws {
        XCTAssertNil(try Self.decode(targeting: "").targeting)
        XCTAssertNil(try Self.decode(targeting: #", "targeting": "position=x""#).targeting)
        XCTAssertNil(try Self.decode(targeting: #", "targeting": null"#).targeting)
        XCTAssertNil(try Self.decode(targeting: #", "targeting": {}"#).targeting)
    }

    func testTheTargetingSurvivesTheConfigCache() throws {
        let config = try Self.decode(targeting: #", "targeting": {"position": "wideboard_3"}"#)
        let cached = try JSONDecoder().decode(RemoteAdConfiguration.self, from: JSONEncoder().encode(config))
        XCTAssertEqual(cached.targeting, ["position": ["wideboard_3"]])
    }

    func testTheRemoteBannerHandsTheAdConfigsKeyValuesToItsBanner() throws {
        let configs = try JSONDecoder().decode([RemoteAdConfiguration].self, from: Data("""
        [{"id": "slot", "config": {"adType": "banner", "lazyLoad": true},
          "gamConfig": {"adUnitPath": "/1234/unit", "adSizes": ["320x50"]},
          "prebidConfig": {"placementId": "placement", "adSizes": ["320x50"]},
          "targeting": {"position": "wideboard_3"}}]
        """.utf8))
        try MainActor.assumeIsolated {
            AudienzzRemoteConfig.shared.setAdUnitConfigsForTesting(configs)
            let host = UIViewController()
            window.rootViewController = host
            let container = UIView()
            host.view.addSubview(container)

            let view = AURemoteConfigBannerView(adConfigId: "slot")
            view.addSlotTargeting(key: "section", value: "home")
            view.load(in: container, size: CGSize(width: 320, height: 50), rootViewController: host)
            let built = try XCTUnwrap(container.subviews.compactMap { $0 as? AUBannerView }.first)
            defer { built.destroy() }
            XCTAssertEqual(built.getSlotTargeting(), ["position": ["wideboard_3"], "section": ["home"]],
                           "keys added before the config arrived are kept")
        }
    }

    // MARK: - The bridges' contract

    /// The React Native (Objective-C) and Flutter plugins reach the slot key-values by name, so they
    /// still build against SDKs without them. These are the names they use.
    func testTheBridgesCanReachTheSlotKeyValuesByName() {
        let owners: [NSObject] = [
            AUBannerView(configId: "", adSize: CGSize(width: 320, height: 50), adFormats: [.banner]),
            AURemoteConfigBannerView(adConfigId: "x"),
            AURemoteConfigInterstitial(adConfigId: "x"),
            AUInterstitialView(configId: "", isLazyLoad: false),
            AURewardedView(configId: "", isLazyLoad: false),
        ]
        for owner in owners {
            XCTAssertTrue(owner.responds(to: NSSelectorFromString("slotTargeting")), "\(type(of: owner))")
            let slot = owner.value(forKey: "slotTargeting") as? NSObject
            XCTAssertTrue(slot?.responds(to: NSSelectorFromString("replaceWith:")) == true, "\(type(of: owner))")
            _ = slot?.perform(NSSelectorFromString("replaceWith:"),
                              with: ["position": ["wideboard_3"]] as NSDictionary)
            XCTAssertEqual((slot as? AUSlotTargeting)?.effective, ["position": ["wideboard_3"]], "\(type(of: owner))")
        }
    }

    // MARK: - Global keywords cleanup

    func testClearingGlobalTargetingRemovesItsKeywordsFromPrebid() {
        AUTargeting.shared.addGlobalTargeting(key: "department", value: "accueil")
        XCTAssertEqual(keywords(Targeting.shared.getGlobalORTBConfig()), "department=accueil")
        AUTargeting.shared.removeGlobalTargeting(key: "department")
        XCTAssertNil(keywords(Targeting.shared.getGlobalORTBConfig()),
                     "the old string used to stay in every later bid request")
        AUTargeting.shared.addGlobalTargeting(key: "a", value: "1")
        AUTargeting.shared.clearGlobalTargeting()
        XCTAssertNil(keywords(Targeting.shared.getGlobalORTBConfig()))
    }

    func testKeywordsSomeoneElseSetAreLeftAlone() {
        AUTargeting.shared.addGlobalTargeting(key: "department", value: "accueil")
        AUTargeting.shared.setGlobalOrtbConfig(ortbConfig: #"{"app":{"content":{"keywords":"own=1"}}}"#)
        AUTargeting.shared.clearGlobalTargeting()
        XCTAssertEqual(keywords(Targeting.shared.getGlobalORTBConfig()), "own=1")
        Targeting.shared.setGlobalORTBConfig(nil)
    }
}

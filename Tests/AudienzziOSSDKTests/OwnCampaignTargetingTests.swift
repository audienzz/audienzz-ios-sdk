import XCTest
import UIKit
import GoogleMobileAds
import PrebidMobile
@testable import AudienzziOSSDK

/// `au_mediationExcl=1` is a contract with ad-ops: a GAM sponsorship line item targets it to serve own
/// campaigns (publisher self-bookings, any price) above AdX and the GAM floors. Getting it wrong
/// either hides those campaigns or lets any Xandr bid beat AdX.
final class OwnCampaignTargetingTests: AudienzzLifecycleTestCase {

    private let own = "794543854"
    private var cacheRequests: [URL] = []
    private var cacheBody: Data?
    private var savedFetchList: ((@escaping (Data?) -> Void) -> Void)!
    private var savedFetchCache: ((URL, @escaping (Data?) -> Void) -> Void)!
    private var savedTimeout: TimeInterval = 0
    private var savedResponseWait: TimeInterval = 0

    override func setUp() {
        super.setUp()
        let store = AUOwnCampaigns.shared
        savedFetchList = store.fetchList
        savedFetchCache = store.fetchCacheEntry
        savedTimeout = store.lookupTimeout
        savedResponseWait = store.responseWait
        store.responseWait = 0.05
        AUBidResponseCreatives.shared.reset()
        store.setIds([own], fetchedAt: Date())
        store.fetchList = { $0(nil) }
        cacheRequests = []
        cacheBody = #"{"adm":"<script></script>","crid":"794543854"}"#.data(using: .utf8)
        store.fetchCacheEntry = { [unowned self] url, completion in
            self.cacheRequests.append(url)
            let body = self.cacheBody
            DispatchQueue.global().async { completion(body) }
        }
    }

    override func tearDown() {
        let store = AUOwnCampaigns.shared
        store.fetchList = savedFetchList
        store.fetchCacheEntry = savedFetchCache
        store.lookupTimeout = savedTimeout
        store.responseWait = savedResponseWait
        AUBidResponseCreatives.shared.reset()
        Audienzz.shared.applyBackendMediationExclConfig(enabled: nil)
        store.setIds([], fetchedAt: .distantPast)
        super.tearDown()
    }

    private static func xandrTargeting(pb: String, bidder: String = "appnexus") -> [String: Any] {
        ["hb_bidder": bidder, "hb_pb": pb, "hb_size": "300x250",
         "hb_cache_host": "zne2-ib.adnxs.com", "hb_cache_path": "/prebid/cache",
         "hb_cache_id": "8024-5590"]
    }

    /// Loads one banner whose fake Prebid sets `targeting`; returns the request handed to GAM.
    private func gamRequest(prebid targeting: [String: Any], publisher: [String: String] = [:]) -> AdManagerRequest? {
        Audienzz.shared.pageImpression("article")
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.isHidden = false
        let banner = AUBannerView(configId: "placement", adSize: CGSize(width: 300, height: 250),
                                  adFormats: [.banner], isLazyLoad: false)
        defer { banner.destroy() }
        banner.hostScreenOverride = "article" as NSString
        banner.frame = CGRect(x: 0, y: 100, width: 300, height: 250)
        window.addSubview(banner)
        banner.demand = { _, request, reply in
            var t = request.customTargeting ?? [:]
            targeting.forEach { t[$0.key] = $0.value }
            request.customTargeting = t
            reply(.prebidDemandFetchSuccess)
        }
        var sent: AdManagerRequest?
        banner.onLoadRequest = { sent = $0 as? AdManagerRequest }
        let request = AdManagerRequest()
        request.customTargeting = publisher
        banner.createAd(with: request, gamBanner: UIView())
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        return sent
    }

    func testXandrWinOfAListedCreativeIsTagged() {
        let sent = gamRequest(prebid: Self.xandrTargeting(pb: "0.00"))
        XCTAssertEqual(sent?.customTargeting?["au_mediationExcl"] as? String, "1")
        XCTAssertEqual(sent?.customTargeting?["hb_pb"] as? String, "0.00", "Prebid's keys are untouched")
        XCTAssertEqual(cacheRequests.map(\.absoluteString),
                       ["https://zne2-ib.adnxs.com/prebid/cache?uuid=8024-5590"])
    }

    func testUnlistedCreativeIsNotTagged() {
        cacheBody = #"{"adm":"x","crid":"123"}"#.data(using: .utf8)
        let sent = gamRequest(prebid: Self.xandrTargeting(pb: "0.00"))
        XCTAssertNotNil(sent, "the request must still reach GAM")
        XCTAssertNil(sent?.customTargeting?["au_mediationExcl"])
    }

    /// Le Nouvelliste: an own campaign at 2.56 CHF won Xandr but fell below the 3.25 CHF GAM floor.
    func testPricedXandrWinOfAListedCreativeIsTagged() {
        let sent = gamRequest(prebid: Self.xandrTargeting(pb: "2.55"))
        XCTAssertEqual(sent?.customTargeting?["au_mediationExcl"] as? String, "1")
        XCTAssertEqual(sent?.customTargeting?["hb_pb"] as? String, "2.55", "Prebid's keys are untouched")
    }

    func testPublisherConfigCanTurnTheKeyOff() {
        Audienzz.shared.applyBackendMediationExclConfig(enabled: false)
        let off = gamRequest(prebid: Self.xandrTargeting(pb: "0.00"), publisher: ["au_mediationExcl": "1"])
        XCTAssertNotNil(off, "the request must still reach GAM")
        XCTAssertNil(off?.customTargeting?["au_mediationExcl"], "off: never sent, a publisher value included")
        XCTAssertTrue(cacheRequests.isEmpty, "off: no creative id lookup")

        Audienzz.shared.applyBackendMediationExclConfig(enabled: true)
        XCTAssertEqual(gamRequest(prebid: Self.xandrTargeting(pb: "0.00"))?.customTargeting?["au_mediationExcl"] as? String, "1")
    }

    func testMediationExclEnabledDecodesAndDefaultsToOn() throws {
        func decode(_ extra: String) throws -> RemotePublisherConfiguration {
            let json = #"{"id":1,"prebidServer":{"url":"https://p","accountId":"a","statusUrl":"https://s"}\#(extra)}"#
            return try JSONDecoder().decode(RemotePublisherConfiguration.self, from: Data(json.utf8))
        }
        XCTAssertNil(try decode("").mediationExclEnabled, "absent → nil, which the SDK treats as on")
        XCTAssertEqual(try decode(#","mediationExclEnabled":false"#).mediationExclEnabled, false)
        XCTAssertEqual(try decode(#","mediationExclEnabled":true"#).mediationExclEnabled, true)
        XCTAssertNil(try decode(#","mediationExclEnabled":"nope""#).mediationExclEnabled, "a wrong type never breaks decoding")
    }

    func testNonXandrWinsSkipTheLookup() {
        XCTAssertNil(gamRequest(prebid: Self.xandrTargeting(pb: "0.00", bidder: "rubicon"))?.customTargeting?["au_mediationExcl"])
        XCTAssertTrue(cacheRequests.isEmpty, "only a Xandr win can be an own campaign")
    }

    func testCreativeIdFromThePrebidServerResponseSkipsTheCacheRequest() {
        AUBidResponseCreatives.shared.record(["8024-5590": own])
        let sent = gamRequest(prebid: Self.xandrTargeting(pb: "4.00"))
        XCTAssertEqual(sent?.customTargeting?["au_mediationExcl"] as? String, "1")
        XCTAssertTrue(cacheRequests.isEmpty, "the response already named the creative")
    }

    func testAResponseArrivingJustAfterTheAuctionIsUsed() {
        AUOwnCampaigns.shared.responseWait = 0.3
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) {
            AUBidResponseCreatives.shared.prebidBidRequestDidFinish(
                requestData: nil, responseData: Self.serverResponse(cacheId: "8024-5590", crid: self.own))
        }
        let sent = gamRequest(prebid: Self.xandrTargeting(pb: "3.10"))
        XCTAssertEqual(sent?.customTargeting?["au_mediationExcl"] as? String, "1")
        XCTAssertTrue(cacheRequests.isEmpty, "the response arrived in time, so no cache request")
    }

    private static func serverResponse(cacheId: String, crid: String) -> Data {
        Data(#"{"id":"r","seatbid":[{"seat":"appnexus","bid":[{"id":"b","impid":"i","price":2.56,"crid":"\#(crid)","ext":{"prebid":{"targeting":{"hb_bidder":"appnexus","hb_cache_id":"\#(cacheId)","hb_cache_id_appnexus":"\#(cacheId)"}}}}]}]}"#.utf8)
    }

    func testParsesCreativeIdsFromAPrebidServerResponse() {
        XCTAssertEqual(AUBidResponseCreatives.creativeIds(inResponse: Self.serverResponse(cacheId: "c-1", crid: "42")),
                       ["c-1": "42"])
        let cacheExt = Data(#"{"seatbid":[{"bid":[{"crid":794543854,"ext":{"prebid":{"cache":{"bids":{"cacheId":"c-2"}}}}}]}]}"#.utf8)
        XCTAssertEqual(AUBidResponseCreatives.creativeIds(inResponse: cacheExt), ["c-2": own])
        XCTAssertEqual(AUBidResponseCreatives.creativeIds(inResponse: Data(#"{"seatbid":[]}"#.utf8)), [:])
    }

    func testSlowCacheTimesOutWithoutTheKey() {
        AUOwnCampaigns.shared.lookupTimeout = 0.05
        AUOwnCampaigns.shared.fetchCacheEntry = { _, completion in
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) { completion(nil) }
        }
        let sent = gamRequest(prebid: Self.xandrTargeting(pb: "0.00"))
        XCTAssertNotNil(sent, "a slow cache must not hold the GAM request")
        XCTAssertNil(sent?.customTargeting?["au_mediationExcl"])
    }

    func testPublisherValueIsStripped() {
        let sent = gamRequest(prebid: Self.xandrTargeting(pb: "2.00", bidder: "rubicon"),
                              publisher: ["au_mediationExcl": "1"])
        XCTAssertNil(sent?.customTargeting?["au_mediationExcl"])
    }

    // MARK: - Interstitials

    /// Loads one `AUInterstitialView` whose fake Prebid sets `targeting`; returns the request handed
    /// to GAM.
    private func interstitialRequest(prebid targeting: [String: Any],
                                     publisher: [String: String] = [:]) -> AdManagerRequest? {
        Audienzz.shared.pageImpression("interstitial")
        let view = AUInterstitialView(configId: "placement", isLazyLoad: false)
        defer { view.destroy() }
        view.demand = { _, request, reply in
            var t = request.customTargeting ?? [:]
            targeting.forEach { t[$0.key] = $0.value }
            request.customTargeting = t
            reply(.prebidDemandFetchSuccess)
        }
        var sent: AdManagerRequest?
        view.onLoadRequest = { sent = $0 as? AdManagerRequest }
        let request = AdManagerRequest()
        request.customTargeting = publisher
        view.fetchRequest(request)
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        return sent
    }

    /// Loads one `AURemoteConfigInterstitial` whose fake Prebid sets `targeting`; returns the request
    /// as it was when the GAM load started, or nil when no GAM load started.
    private func remoteInterstitialRequest(prebid targeting: [String: Any]) -> AdManagerRequest? {
        let owner = AURemoteConfigInterstitial(adConfigId: "probe")
        defer { owner.destroy() }
        owner.configuration = { _ in ("probe", "/gam/remote-interstitial", [CGSize(width: 320, height: 480)]) }
        owner.isForeground = { true }
        var request: AdManagerRequest?
        owner.demand = { _, r, reply in
            request = r
            var t = r.customTargeting ?? [:]
            targeting.forEach { t[$0.key] = $0.value }
            r.customTargeting = t
            reply(.prebidDemandFetchSuccess)
        }
        var atGam: [AnyHashable: Any]?
        owner.loadOverride = { _ in atGam = request?.customTargeting }
        owner.prefetch { _ in }
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        guard let atGam else { return nil }
        let copy = AdManagerRequest()
        copy.customTargeting = atGam as? [String: Any]
        return copy
    }

    func testInterstitialXandrWinOfAListedCreativeIsTagged() {
        let sent = interstitialRequest(prebid: Self.xandrTargeting(pb: "0.00"))
        XCTAssertEqual(sent?.customTargeting?["au_mediationExcl"] as? String, "1")
        XCTAssertEqual(sent?.customTargeting?["hb_pb"] as? String, "0.00", "Prebid's keys are untouched")
        XCTAssertEqual(cacheRequests.count, 1)
    }

    func testInterstitialUnlistedCreativeOrPublisherValueIsNotTagged() {
        cacheBody = #"{"adm":"x","crid":"123"}"#.data(using: .utf8)
        let unlisted = interstitialRequest(prebid: Self.xandrTargeting(pb: "0.00"))
        XCTAssertNotNil(unlisted, "the request must still reach GAM")
        XCTAssertNil(unlisted?.customTargeting?["au_mediationExcl"])
        let priced = interstitialRequest(prebid: Self.xandrTargeting(pb: "2.00"),
                                         publisher: ["au_mediationExcl": "1"])
        XCTAssertNotNil(priced)
        XCTAssertNil(priced?.customTargeting?["au_mediationExcl"], "a publisher value never travels")
    }

    func testInterstitialDestroyedDuringTheLookupNeverReachesGam() {
        AUOwnCampaigns.shared.fetchCacheEntry = { [unowned self] _, completion in
            let body = self.cacheBody
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { completion(body) }
        }
        Audienzz.shared.pageImpression("interstitial")
        let view = AUInterstitialView(configId: "placement", isLazyLoad: false)
        view.demand = { _, request, reply in
            var t = request.customTargeting ?? [:]
            Self.xandrTargeting(pb: "0.00").forEach { t[$0.key] = $0.value }
            request.customTargeting = t
            reply(.prebidDemandFetchSuccess)
        }
        var sent = false
        view.onLoadRequest = { _ in sent = true }
        view.fetchRequest(AdManagerRequest())
        view.destroy()
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        XCTAssertFalse(sent)
    }

    func testRemoteInterstitialPricedXandrWinOfAListedCreativeIsTagged() {
        let sent = remoteInterstitialRequest(prebid: Self.xandrTargeting(pb: "2.55"))
        XCTAssertNotNil(sent, "the GAM load must start")
        XCTAssertEqual(sent?.customTargeting?["au_mediationExcl"] as? String, "1")
        XCTAssertEqual(cacheRequests.map(\.absoluteString),
                       ["https://zne2-ib.adnxs.com/prebid/cache?uuid=8024-5590"])
    }

    func testPublisherConfigTurnsTheKeyOffOnInterstitials() {
        Audienzz.shared.applyBackendMediationExclConfig(enabled: false)
        let view = interstitialRequest(prebid: Self.xandrTargeting(pb: "2.55"), publisher: ["au_mediationExcl": "1"])
        XCTAssertNotNil(view, "the request must still reach GAM")
        XCTAssertNil(view?.customTargeting?["au_mediationExcl"])
        let remote = remoteInterstitialRequest(prebid: Self.xandrTargeting(pb: "2.55"))
        XCTAssertNotNil(remote, "the request must still reach GAM")
        XCTAssertNil(remote?.customTargeting?["au_mediationExcl"])
        XCTAssertTrue(cacheRequests.isEmpty, "off: no creative id lookup")
    }

    func testRemoteInterstitialNonXandrWinIsNotTaggedAndSkipsTheLookup() {
        let sent = remoteInterstitialRequest(prebid: Self.xandrTargeting(pb: "1.20", bidder: "rubicon"))
        XCTAssertNotNil(sent, "the GAM load must start")
        XCTAssertNil(sent?.customTargeting?["au_mediationExcl"])
        XCTAssertTrue(cacheRequests.isEmpty)
    }

    func testParsesListAndCacheEntry() {
        XCTAssertEqual(AUOwnCampaigns.parse(Data("[114275614, \"246705347\"]".utf8)), ["114275614", "246705347"])
        XCTAssertNil(AUOwnCampaigns.parse(Data(#"{"creativeIds":[]}"#.utf8)))
        XCTAssertEqual(AUOwnCampaigns.creativeId(fromCacheEntry: Data(#"{"crid":794543854}"#.utf8)), own)
        XCTAssertNil(AUOwnCampaigns.creativeId(fromCacheEntry: Data(#"{"adm":"x"}"#.utf8)))
    }
}

import XCTest
import UIKit
import GoogleMobileAds
import PrebidMobile
@testable import AudienzziOSSDK

/// `au_mediationExcl=1` is a contract with ad-ops: a GAM sponsorship line item targets it to serve zero-price
/// own campaigns (publisher self-bookings) above AdX. Getting it wrong either hides those campaigns
/// (the original bug) or lets any zero bid beat AdX.
final class OwnCampaignTargetingTests: AudienzzLifecycleTestCase {

    private let own = "794543854"
    private var cacheRequests: [URL] = []
    private var cacheBody: Data?
    private var savedFetchList: ((@escaping (Data?) -> Void) -> Void)!
    private var savedFetchCache: ((URL, @escaping (Data?) -> Void) -> Void)!
    private var savedTimeout: TimeInterval = 0

    override func setUp() {
        super.setUp()
        let store = AUOwnCampaigns.shared
        savedFetchList = store.fetchList
        savedFetchCache = store.fetchCacheEntry
        savedTimeout = store.lookupTimeout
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

    func testZeroPriceXandrWinOfAListedCreativeIsTagged() {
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

    func testPricedOrNonXandrWinsSkipTheLookup() {
        XCTAssertNil(gamRequest(prebid: Self.xandrTargeting(pb: "1.20"))?.customTargeting?["au_mediationExcl"])
        XCTAssertNil(gamRequest(prebid: Self.xandrTargeting(pb: "0.00", bidder: "rubicon"))?.customTargeting?["au_mediationExcl"])
        XCTAssertTrue(cacheRequests.isEmpty, "only a zero-price Xandr win costs a cache request")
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
        let sent = gamRequest(prebid: Self.xandrTargeting(pb: "2.00"), publisher: ["au_mediationExcl": "1"])
        XCTAssertNil(sent?.customTargeting?["au_mediationExcl"])
    }

    func testParsesListAndCacheEntry() {
        XCTAssertEqual(AUOwnCampaigns.parse(Data("[114275614, \"246705347\"]".utf8)), ["114275614", "246705347"])
        XCTAssertNil(AUOwnCampaigns.parse(Data(#"{"creativeIds":[]}"#.utf8)))
        XCTAssertEqual(AUOwnCampaigns.creativeId(fromCacheEntry: Data(#"{"crid":794543854}"#.utf8)), own)
        XCTAssertNil(AUOwnCampaigns.creativeId(fromCacheEntry: Data(#"{"adm":"x"}"#.utf8)))
    }
}

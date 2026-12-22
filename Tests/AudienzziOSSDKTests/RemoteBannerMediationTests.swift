import XCTest
import UIKit
import GoogleMobileAds
@testable import AudienzziOSSDK

/// Optional mediation partners (AudienzzTeads) on the remote banner: the slot key-value, the ad
/// config switch, request decoration, sizing to the partner's creative, and release.
@MainActor
final class RemoteBannerMediationTests: AudienzzLifecycleTestCase {

    private final class FakeBinding: AUMediationSlotBinding {
        var decorations = 0
        var released = false
        func decorate(_ request: Request) {
            decorations += 1
            request.register(TestExtras())
        }
        func unbind() { released = true }
    }

    private final class TestExtras: NSObject, AdNetworkExtras {}

    private final class FakePartner: AUBannerMediationPartner {
        let name = "teads"
        let adapterClassNames: Set<String> = ["GADMAdapterTeadsBanner"]
        var slots: [AUMediationSlot] = []
        var bindings: [FakeBinding] = []
        func attach(to slot: AUMediationSlot) -> AUMediationSlotBinding {
            slots.append(slot)
            let binding = FakeBinding()
            bindings.append(binding)
            return binding
        }
    }

    private var partner: FakePartner!
    private var window: UIWindow!
    private var container: UIView!
    private var owner: AURemoteConfigBannerView!
    private var banner: AUBannerView!
    private var google: AdManagerBannerView!
    private var requests: [Request] = []
    private var reportedSizes: [CGSize] = []

    override func tearDown() {
        MainActor.assumeIsolated {
            owner?.destroy()
            window?.isHidden = true
            owner = nil; window = nil; container = nil; banner = nil; google = nil
            requests = []; reportedSizes = []
            AUMediationPartners.removeAllForTesting()
            AudienzzRemoteConfig.shared.setAdUnitConfigsForTesting(nil)
        }
        super.tearDown()
    }

    private func loadSlot(mediation: String = "", registerPartner: Bool = true) throws {
        partner = FakePartner()
        if registerPartner { AUMediationPartners.register(partner) }
        let config = try JSONDecoder().decode(RemoteAdConfiguration.self, from: Data("""
        {"id":"teads-slot","config":{"adType":"banner","lazyLoad":false},
         "gamConfig":{"adUnitPath":"/test/teads","adSizes":["300x250"]},
         "prebidConfig":{"placementId":"","adSizes":[]}\(mediation)}
        """.utf8))
        AudienzzRemoteConfig.shared.setAdUnitConfigsForTesting([config])
        let host = UIViewController()
        window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = host
        window.isHidden = false
        container = UIView(frame: CGRect(x: 0, y: 100, width: 360, height: 400))
        host.view.addSubview(container)
        Audienzz.shared.pageImpression(host)
        owner = AURemoteConfigBannerView(adConfigId: "teads-slot")
        owner.onAdSizeChanged = { [unowned self] in reportedSizes.append($0) }
        let requested = expectation(description: "banner reaches Google")
        requested.assertForOverFulfill = false
        owner.loadGoogle = { [unowned self] view, request in
            google = view
            requests.append(request)
            requested.fulfill()
        }
        owner.load(in: container, rootViewController: host)
        banner = try XCTUnwrap(container.subviews.compactMap { $0 as? AUBannerView }.first)
        wait(for: [requested], timeout: 2)
    }

    func testALinkedPartnerIsOnByDefault() throws {
        try loadSlot()
        XCTAssertEqual(banner.slotTargeting.gamTargeting["au_teads"], "1")
        XCTAssertEqual(partner.slots.count, 1)
        XCTAssertEqual(partner.slots.first?.adUnitPath, "/test/teads")
        XCTAssertTrue(partner.slots.first?.gamBannerView === google)
        XCTAssertEqual(partner.bindings.first?.decorations, 1, "the request that went out was decorated")
        XCTAssertNotNil(requests.first?.adNetworkExtras(for: TestExtras.self))
    }

    func testTheAdConfigSwitchesAPartnerOff() throws {
        try loadSlot(mediation: #","mediation":{"teads":{"enabled":false}}"#)
        XCTAssertNil(banner.slotTargeting.gamTargeting["au_teads"])
        XCTAssertTrue(partner.slots.isEmpty)
        XCTAssertNil(banner.mediationOwnsFillSize)
    }

    func testNoPartnerRegisteredNoKey() throws {
        try loadSlot(registerPartner: false)
        XCTAssertNil(banner.slotTargeting.gamTargeting["au_teads"])
        XCTAssertNil(banner.mediationOwnsFillSize)
    }

    func testTheSlotFollowsThePartnerCreativeAndKeepsItOnThePartnersFill() throws {
        try loadSlot()
        let handler = try XCTUnwrap(banner.eventHandler)
        handler.beginGoogleLoad(prebidSize: nil)
        partner.slots.first?.resize { $0 * 9 / 16 }
        window.layoutIfNeeded()
        let teads = CGSize(width: 360, height: 203)
        XCTAssertEqual(google.adSize.size, teads)
        XCTAssertEqual(reportedSizes.last, teads)
        XCTAssertEqual(banner.bounds.size, teads)

        // Google completes the partner's load: its size stays (not GAM's 300x250 request size).
        handler.bannerViewDidReceiveAd(google)
        window.layoutIfNeeded()
        XCTAssertEqual(google.adSize.size, teads)
        XCTAssertEqual(banner.bounds.size, teads)
    }

    func testAnotherSourceOnTheNextRequestGetsItsOwnSize() throws {
        try loadSlot()
        let handler = try XCTUnwrap(banner.eventHandler)
        partner.slots.first?.resize { $0 * 9 / 16 }
        handler.bannerViewDidReceiveAd(google)

        // The next request is filled by a 300x250 creative from another source.
        banner.onLoadRequest?(AdManagerRequest())
        handler.beginGoogleLoad(prebidSize: nil)
        handler.adView(google, willChangeAdSizeTo: adSizeFor(cgSize: CGSize(width: 300, height: 250)))
        handler.bannerViewDidReceiveAd(google)
        window.layoutIfNeeded()
        XCTAssertEqual(google.adSize.size, CGSize(width: 300, height: 250))
        XCTAssertEqual(banner.bounds.size, CGSize(width: 300, height: 250))
        XCTAssertEqual(partner.bindings.first?.decorations, 2, "every request carries the partner settings")
    }

    func testDestroyReleasesTheBinding() throws {
        try loadSlot()
        owner.destroy()
        XCTAssertEqual(partner.bindings.first?.released, true)
    }

    func testMediationBlockIsReadLeniently() throws {
        func decode(_ mediation: String) throws -> RemoteAdConfiguration {
            try JSONDecoder().decode(RemoteAdConfiguration.self, from: Data("""
            {"id":"x","config":{"adType":"banner"},
             "gamConfig":{"adUnitPath":"/x","adSizes":["300x250"]},
             "prebidConfig":{"placementId":"","adSizes":[]}\(mediation)}
            """.utf8))
        }
        XCTAssertNil(try decode("").mediationEnabled("teads"))
        XCTAssertNil(try decode(#","mediation":"on""#).mediationEnabled("teads"))
        XCTAssertNil(try decode(#","mediation":{"teads":"off"}"#).mediationEnabled("teads"))
        XCTAssertNil(try decode(#","mediation":{"teads":{"enabled":"false"}}"#).mediationEnabled("teads"))
        XCTAssertEqual(try decode(#","mediation":{"teads":{"enabled":false}}"#).mediationEnabled("teads"), false)
        XCTAssertEqual(try decode(#","mediation":{"teads":{"enabled":true}}"#).mediationEnabled("teads"), true)
        XCTAssertNil(try decode(#","mediation":{"teads":{"enabled":false}}"#).mediationEnabled("meta"))
    }
}

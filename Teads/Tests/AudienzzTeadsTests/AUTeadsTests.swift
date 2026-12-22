import XCTest
import UIKit
import GoogleMobileAds
import TeadsSDK
@testable import AudienzzTeads
@testable import AudienzziOSSDK

final class AUTeadsTests: XCTestCase {

    private final class Slot: AUMediationSlot {
        let gamBannerView: AdManagerBannerView?
        var heights: [CGFloat] = []
        init(_ banner: AdManagerBannerView) { gamBannerView = banner }
        var adUnitPath: String? { gamBannerView?.adUnitID }
        func resize(heightForWidth: @escaping (CGFloat) -> CGFloat) { heights.append(heightForWidth(320)) }
    }

    override func tearDown() {
        AUTeads.articleUrl = nil
        AUTeads.debugLogging = false
        AUMediationPartners.removeAllForTesting()
        super.tearDown()
    }

    func testRegisterKeepsTheCustomEventClassAndRegistersThePartner() {
        AUTeads.register()
        XCTAssertNotNil(NSClassFromString("GADMAdapterTeadsBanner"),
                        "the class name Ad Manager's custom event names must exist at runtime")
        XCTAssertEqual(AUMediationPartners.all.map(\.name), ["teads"])
        XCTAssertEqual(AUMediationPartners.all.first?.adapterClassNames, ["GADMAdapterTeadsBanner"])
        XCTAssertFalse(AUTeads.teadsSdkVersion.isEmpty)
    }

    func testEveryRequestCarriesTeadsSettings() {
        let banner = AdManagerBannerView(adSize: AdSizeMediumRectangle)
        banner.adUnitID = "/1234/unit"
        let binding = AUTeadsPartner.shared.attach(to: Slot(banner))
        AUTeads.articleUrl = "https://example.com/article"
        let request = AdManagerRequest()
        binding.decorate(request)
        XCTAssertNotNil(request.adNetworkExtras(for: TeadsAdapterSettings.self))
    }

    func testOnlyAbsoluteHttpArticleUrlsAreSent() {
        AUTeads.articleUrl = "  https://example.com/a  "
        XCTAssertEqual(AUTeads.validArticleUrl, "https://example.com/a")
        AUTeads.articleUrl = "example.com/a"
        XCTAssertNil(AUTeads.validArticleUrl)
        AUTeads.articleUrl = "javascript:alert(1)"
        XCTAssertNil(AUTeads.validArticleUrl)
    }

    func testTheRatioSizesTheSlotUntilUnbound() throws {
        let banner = AdManagerBannerView(adSize: AdSizeMediumRectangle)
        let slot = Slot(banner)
        let binding = try XCTUnwrap(AUTeadsPartner.shared.attach(to: slot) as? AUTeadsSlotBinding)
        let ratio = TeadsAdRatio.default
        binding.didUpdateRatio(banner, adRatio: ratio)
        XCTAssertEqual(slot.heights.count, 1)
        XCTAssertEqual(slot.heights[0], ratio.calculateHeight(for: 320))
        binding.unbind()
        binding.didUpdateRatio(banner, adRatio: ratio)
        XCTAssertEqual(slot.heights.count, 1, "no resize after the slot is gone")
    }
}

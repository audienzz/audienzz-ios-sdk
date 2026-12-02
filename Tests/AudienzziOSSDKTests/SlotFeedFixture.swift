import XCTest
import UIKit
import GoogleMobileAds
import PrebidMobile
@testable import AudienzziOSSDK

/// A remote-config banner in a scrolling feed, with Prebid and Google stubbed: every banner the
/// owner builds (including a rebuilt one) answers demand at once, and a Google load is only
/// recorded, to be completed by the test.
@MainActor
final class SlotFeedFixture {
    struct Auction {
        weak var banner: AUBannerView?
        let isRefresh: Bool
        let slotReload: Int
    }

    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
    let host = UIViewController()
    let scrollView = UIScrollView()
    let container = UIView()
    let owner: AURemoteConfigBannerView
    /// The slot's top on the page.
    let slotY: CGFloat

    private(set) var auctions: [Auction] = []
    private(set) var googleRequests: [AdManagerRequest] = []
    /// Held weakly, so a test can see a cleared GAM view go.
    private let googleViewTable = NSHashTable<AdManagerBannerView>.weakObjects()
    private(set) weak var lastGoogleView: AdManagerBannerView?
    /// When set, demand is held instead of answered (an auction in flight).
    var holdDemand = false
    private(set) var heldDemand: [(ResultCode) -> Void] = []

    init(config: String, slotY: CGFloat = 300, hostSizesContainer: Bool = false) throws {
        let json = """
        [{"id": "slot", "config": \(config),
          "gamConfig": {"adUnitPath": "/1234/unit", "adSizes": ["320x50", "300x250"]},
          "prebidConfig": {"placementId": "placement", "adSizes": ["320x50"]}}]
        """
        AudienzzRemoteConfig.shared.setAdUnitConfigsForTesting(
            try JSONDecoder().decode([RemoteAdConfiguration].self, from: Data(json.utf8))
        )
        self.slotY = slotY
        window.rootViewController = host
        window.isHidden = false
        host.view.frame = window.bounds
        scrollView.frame = window.bounds
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.contentSize = CGSize(width: 390, height: 20_000)
        host.view.addSubview(scrollView)
        let content = UIView(frame: CGRect(x: 0, y: 0, width: 390, height: 20_000))
        scrollView.addSubview(content)
        container.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(container)
        NSLayoutConstraint.activate([
            container.topAnchor.constraint(equalTo: content.topAnchor, constant: slotY),
            container.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            container.widthAnchor.constraint(equalToConstant: 390).withPriority(.defaultHigh),
            container.heightAnchor.constraint(equalToConstant: 50).withPriority(.defaultLow),
        ])
        // The container sits where it belongs before the ad is loaded into it, as in an app.
        host.view.layoutIfNeeded()
        Audienzz.shared.pageImpression(host)
        owner = AURemoteConfigBannerView(adConfigId: "slot")
        owner.hostSizesContainer = hostSizesContainer
        owner.clearConfirmDelay = 0
        owner.onBannerBuilt = { [unowned self] banner in
            banner.returnDwellSeconds = 0.3
            banner.demand = { [unowned self, weak banner] _, _, reply in
                guard let banner else { return }
                auctions.append(Auction(banner: banner, isRefresh: !banner.isInitialAutorefresh,
                                        slotReload: banner.emittedSlotReload))
                if holdDemand { heldDemand.append(reply) } else { reply(.prebidDemandFetchSuccess) }
            }
        }
        owner.loadGoogle = { [unowned self] view, request in
            googleViewTable.add(view)
            lastGoogleView = view
            googleRequests.append(request as! AdManagerRequest)
        }
        owner.load(in: container, rootViewController: host)
        settle()
    }

    var banner: AUBannerView? {
        container.subviews.compactMap { $0 as? AUBannerView }.first
    }

    func settle(_ seconds: TimeInterval = 0.1) {
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
        host.view.layoutIfNeeded()
    }

    /// Scrolls so the slot's top sits `y` points below the top of the screen (negative: above it).
    func scroll(slotTopAt y: CGFloat) {
        scrollView.contentOffset = CGPoint(x: 0, y: slotY - y)
        settle()
    }

    /// Google delivered (or failed to deliver) the creative of the banner's current load.
    func completeGoogle(filled: Bool = true) {
        banner?.notifyAdLoadCompleted(rendered: filled)
        settle()
    }

    func releaseHeldDemand() {
        let pending = heldDemand
        heldDemand = []
        pending.forEach { $0(.prebidDemandFetchSuccess) }
        settle()
    }

    func targeting(_ request: AdManagerRequest, _ key: String) -> String? {
        request.customTargeting?[key] as? String
    }

    func tearDown() {
        owner.destroy()
        window.isHidden = true
        AudienzzRemoteConfig.shared.setAdUnitConfigsForTesting(nil)
    }
}

private extension NSLayoutConstraint {
    func withPriority(_ priority: UILayoutPriority) -> NSLayoutConstraint {
        self.priority = priority
        return self
    }
}

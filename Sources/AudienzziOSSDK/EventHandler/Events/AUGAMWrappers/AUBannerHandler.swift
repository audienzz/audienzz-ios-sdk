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

import Foundation
import GoogleMobileAds

@objcMembers
public class AUBannerEventHandler: NSObject {
    let adUnitId: String
    let gamView: AdManagerBannerView

    public init(adUnitId: String, gamView: AdManagerBannerView) {
        self.adUnitId = adUnitId
        self.gamView = gamView
    }
}

class AUBannerHandler: NSObject,
    BannerViewDelegate,
    AppEventDelegate,
    AdSizeDelegate,
    AULogEventType
{

    // weak: AUBannerView strongly holds this handler via `eventHandler`. A strong
    // back-reference here formed a retain cycle that leaked the view, its GAM view
    // and WKWebView, and the Prebid ad unit — and the leaked dispatcher kept
    // auctioning an invisible, detached ad indefinitely.
    weak var auBannerView: AUBannerView?
    let gamView: AdManagerBannerView!
    weak var bannerDelegate: BannerViewDelegate?
    weak var eventDelegate: AppEventDelegate?
    weak var sizeDelegate: AdSizeDelegate?

    /// A creative size received before load completion. Size changes can also arrive after
    /// completion (inline adaptive banners and resizing creatives), so they update layout at
    /// their own callback rather than waiting for another load.
    private var pendingGAMSize: CGSize?

    /// Sizes the banner to the Prebid creative when GAM served it in a creative of another size,
    /// and owns reporting the size through `onAdSizeChanged`. See `AUBannerView.resizeToPrebidCreative`.
    let creativeSizer: AUPrebidCreativeSizer

    init(auBannerView: AUBannerView, gamView: AdManagerBannerView) {
        self.auBannerView = auBannerView
        self.gamView = gamView
        self.bannerDelegate = (gamView.delegate as? AUBannerHandler).map { $0.bannerDelegate } ?? gamView.delegate
        self.eventDelegate = gamView.appEventDelegate
        self.sizeDelegate = gamView.adSizeDelegate
        self.creativeSizer = AUPrebidCreativeSizer(gamView: gamView)
        super.init()
        creativeSizer.report = { [weak auBannerView] size in
            auBannerView?.onAdSizeChanged?(size)
            // The GAM banner resized itself in place; re-center it so a creative narrower than the
            // host doesn't drift to the leading edge (AUAdView.layoutSubviews).
            auBannerView?.setNeedsLayout()
        }
        creativeSizer.isCurrent = { [weak auBannerView] in auBannerView?.acceptsGoogleEvents == true }
        addListener()
    }

    /// A new Google request is starting. `prebidSize` is the winning bid's `hb_size`, or nil.
    func beginGoogleLoad(prebidSize: CGSize?) {
        creativeSizer.beginLoad(prebidSize: prebidSize)
    }

    var adUnitID: String? {
        self.gamView.adUnitID
    }

    func ensureListeners() {
        if gamView.delegate !== self {
            bannerDelegate = (gamView.delegate as? AUBannerHandler).map { $0.bannerDelegate } ?? gamView.delegate
            gamView.delegate = self
        }
        if gamView.appEventDelegate !== self { eventDelegate = gamView.appEventDelegate; gamView.appEventDelegate = self }
        if gamView.adSizeDelegate !== self { sizeDelegate = gamView.adSizeDelegate; gamView.adSizeDelegate = self }
    }

    private func addListener() {
        self.gamView.delegate = self
        self.gamView.appEventDelegate = self
        self.gamView.adSizeDelegate = self
        // GMA reports revenue for one impression and its currency. Convert the amount to CPM;
        // the pair may arrive after the impression callback, so never delay or re-emit that event.
        self.gamView.paidEventHandler = { [weak auBannerView] adValue in
            // Also for a kept creative whose page is away: its impression is recorded too.
            guard let view = auBannerView, view.acceptsGoogleEvents || view.keptOnInactivePage else { return }
            auBannerView?.lastPaidCurrency = adValue.currencyCode
            auBannerView?.lastPaidCpm = adValue.value.doubleValue * 1_000
        }
    }

    deinit {
        AULogEvent.logDebug("AUBannerHandler")
    }

    /// Reveals the GAM banner again after a `blankOnScreenReload` blanking, once the fresh ad
    /// arrives (or fails). No-op unless this slot blanked itself.
    private func restoreFromBlankIfNeeded() {
        auBannerView?.restoreFromBlankIfNeeded()
    }

    // MARK: - GADBannerViewDelegate
    func bannerViewDidReceiveAd(_ bannerView: BannerView) {
        auBannerView.map {
            AUAdTrace.log(placement: $0.tracePlacement ?? $0.configId, delivery: $0.pendingDeliveryId,
                          event: .googleLoaded, visible: $0.isViewRefreshEligible)
        }
        guard auBannerView?.completeGoogleLoad(received: true, retryableFailure: false) == true else { return }
        LogEvent("bannerViewDidReceiveAd")
        // This is the moment the replacement becomes what the reader sees, so it is the moment its
        // economics become the ones render events describe.
        auBannerView?.commitDisplayedCreative(responseId: bannerView.responseInfo?.responseIdentifier)
        restoreFromBlankIfNeeded()
        auBannerView?.startPlacementVisibility()

        if auBannerView?.mediationOwnsFillSize?(bannerView) == true {
            // A mediation partner (Teads) sizes the slot to its creative itself.
            creativeSizer.mediationPartnerDidLoad()
        } else if let gamBannerView = bannerView as? AdManagerBannerView {
            // Determine the actual rendered size using two sources:
            // 1. pendingGAMSize — when willChangeAdSizeTo preceded this callback.
            // 2. gamBannerView.adSize.size — for fixed-size creatives without a size callback.
            // An inline adaptive descriptor can still be 320x0 here. Keep its placeholder until
            // Google reports the creative dimensions; a width alone is not a rendered size.
            // Note: lastPrebidCreativeSize (hb_size from Prebid targeting) is intentionally
            // excluded. When Prebid wins at a non-primary size willChangeAdSizeTo fires and
            // pendingGAMSize covers it. When Prebid wins at the primary size adSize.size is
            // correct. Using lastPrebidCreativeSize as a fallback caused all banners to be
            // sized to the Prebid bid size even when GAM served its own ad at the primary size.
            let actualSize = pendingGAMSize ?? gamBannerView.adSize.size

            if let host = auBannerView, host.fillsWidthWithAdSubview {
                // Fluid slot: Google's view stays full width (a fixed creative is centered inside it
                // by Google), so only the height comes from the creative. A fluid creative reports
                // that height through willChangeAdSizeTo; until then its adSize has none.
                if actualSize.height > 0 {
                    gamBannerView.frame.size.height = actualSize.height
                    host.onAdSizeChanged?(CGSize(width: host.bounds.width, height: actualSize.height))
                    host.setNeedsLayout()
                }
            } else if actualSize.width > 0 && actualSize.height > 0 {
                gamBannerView.resize(adSizeFor(cgSize: actualSize))
                // Reported by the sizer: as is, as the Prebid creative's size, or once it knows which.
                creativeSizer.googleDidLoad(size: actualSize)
            } else {
                creativeSizer.googleDidLoad(size: nil)
            }
        }
        pendingGAMSize = nil

        bannerDelegate?.bannerViewDidReceiveAd?(bannerView)
    }
    func bannerView(
        _ bannerView: BannerView,
        didFailToReceiveAdWithError error: any Error
    ) {
        let failure = error as NSError
        let retryable = failure.domain == GADErrorDomain &&
            [RequestError.networkError.rawValue, RequestError.serverError.rawValue,
             RequestError.timeout.rawValue, RequestError.internalError.rawValue].contains(failure.code)
        auBannerView.map {
            AUAdTrace.log(placement: $0.tracePlacement ?? $0.configId, delivery: $0.pendingDeliveryId,
                          event: .googleFailed, detail: retryable ? "retryable" : "terminal")
        }
        guard auBannerView?.completeGoogleLoad(received: false, retryableFailure: retryable) == true else { return }
        pendingGAMSize = nil
        LogEvent("didFailToReceiveAdWithError")
        LogEvent(error.localizedDescription)
        restoreFromBlankIfNeeded()
        // Filled or not: fill rate counts a visible slot that got no ad too.
        auBannerView?.startPlacementVisibility()
        bannerDelegate?.bannerView?(
            bannerView,
            didFailToReceiveAdWithError: error
        )
    }

    /// Tells the delegate that an impression has been recorded for an ad.
    func bannerViewDidRecordImpression(_ bannerView: BannerView) {
        auBannerView.map {
            AUAdTrace.log(placement: $0.tracePlacement ?? $0.configId, delivery: $0.renderedDeliveryId,
                          event: .googleImpression, visible: $0.isViewRefreshEligible)
        }
        // A kept creative whose page is away still had its impression recorded by Google; recording
        // it too keeps the two in step (dropping it lost it for good). Its viewability waits.
        guard let view = auBannerView, view.acceptsGoogleEvents || view.keptOnInactivePage else { return }
        guard auBannerView?.claimDisplayedImpression(
            responseId: bannerView.responseInfo?.responseIdentifier) == true else { return }
        LogEvent("bannerViewDidRecordImpression")
        AUEventsManager.shared.adImpression(
            adUnitId: adUnitID ?? "",
            adType: AUAdType.banner,
            adSubtype: auBannerView?.makeAdSubType() ?? "",
            apiType: AUEventApiType.original,
            adViewId: auBannerView?.configId ?? "",
            economics: renderEconomics()
        )
        auBannerView?.startViewabilityTracking()
        bannerDelegate?.bannerViewDidRecordImpression?(bannerView)
    }

    /// Tells the delegate that a click has been recorded for the ad.
    func bannerViewDidRecordClick(_ bannerView: BannerView) {
        guard auBannerView?.acceptsGoogleEvents == true else { return }
        LogEvent("bannerViewDidRecordClick")
        AUEventsManager.shared.adClick(
            adUnitId: adUnitID ?? "",
            adType: AUAdType.banner,
            adSubtype: auBannerView?.makeAdSubType() ?? "",
            apiType: AUEventApiType.original,
            adViewId: auBannerView?.configId ?? "",
            economics: renderEconomics()
        )
        bannerDelegate?.bannerViewDidRecordClick?(bannerView)
    }

    /// Economics reported on render events. Delegates to the view's shared resolver so impression,
    /// click and viewability all attribute the same render winner (Prebid line item only when its
    /// GAM app event fired, else the ad server) and carry the SDK-minted auction id.
    private func renderEconomics() -> AURenderEconomics {
        auBannerView?.resolvedRenderEconomics() ?? AURenderEconomics()
    }

    // MARK: - Click-Time

    func bannerViewWillPresentScreen(_ bannerView: BannerView) {
        guard auBannerView?.acceptsGoogleEvents == true else { return }
        LogEvent("bannerViewWillPresentScreen")
        bannerDelegate?.bannerViewWillPresentScreen?(bannerView)
    }

    func bannerViewWillDismissScreen(_ bannerView: BannerView) {
        guard auBannerView?.acceptsGoogleEvents == true else { return }
        LogEvent("bannerViewWillDismissScreen")
        bannerDelegate?.bannerViewWillDismissScreen?(bannerView)
    }

    func bannerViewDidDismissScreen(_ bannerView: BannerView) {
        guard auBannerView?.acceptsGoogleEvents == true else { return }
        LogEvent("bannerViewDidDismissScreen")
        bannerDelegate?.bannerViewDidDismissScreen?(bannerView)
    }

    // MARK: - GADAppEventDelegate
    func adView(
        _ banner: BannerView,
        didReceiveAppEvent name: String,
        with info: String?
    ) {
        // A kept creative whose page is away still gets its attribution: its impression is recorded
        // too (`keptOnInactivePage`), and must not be reported as an ad-server fill.
        guard let view = auBannerView, view.acceptsGoogleEvents || view.keptOnInactivePage else { return }
        LogEvent("didReceiveAppEvent")
        // A Prebid line item's creative fires this app event when it wins the GAM auction;
        // its absence by impression time means the ad server (Google) rendered.
        if name.caseInsensitiveCompare(PREBID_APP_EVENT) == .orderedSame {
            auBannerView?.notePrebidLineItemRendered()
            creativeSizer.prebidDidRender()
        }
        eventDelegate?.adView?(banner, didReceiveAppEvent: name, with: info)
    }

    // MARK: - GADAdSizeDelegate
    func adView(_ bannerView: BannerView, willChangeAdSizeTo size: AdSize) {
        guard auBannerView?.acceptsGoogleEvents == true else { return }
        LogEvent("willChangeAdSizeTo")
        // A fluid slot spans its host, so only the height is taken from Google (a fluid size
        // need not carry a width).
        let fills = auBannerView?.fillsWidthWithAdSubview == true
        let reported = fills
            ? CGSize(width: auBannerView?.bounds.width ?? 0, height: size.size.height)
            : size.size
        guard reported.height > 0, fills || reported.width > 0 else { return }
        // Google will resize its own view after this callback. Resize our container now, using
        // the callback value, not the still-old adSize. This must also work after didReceiveAd.
        pendingGAMSize = reported
        creativeSizer.gamSizeChanged(reported)
        sizeDelegate?.adView(bannerView, willChangeAdSizeTo: size)
    }
}

/*   Copyright 2018-2026 Audienzz.org, Inc.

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

import UIKit
import GoogleMobileAds
import TeadsSDK
import TeadsAdMobAdapter
#if SWIFT_PACKAGE
// With CocoaPods this file is part of the AudienzziOSSDK module itself (subspec `Teads`).
import AudienzziOSSDK
#endif

/// Optional Teads mediation.
///
/// Teads Media (formerly inRead: outstream video) serves into remote banner slots through Ad
/// Manager, as a custom event with Teads' GMA adapter (`GADMAdapterTeadsBanner`). Call
/// ``register()`` once at startup; remote banners then send `au_teads=1` for the Ad Manager setup
/// to target, pass Teads its settings with every request, and size the slot to the Teads creative.
/// An ad config switches Teads off for its slot with `mediation.teads.enabled = false`.
@objc(AUTeads)
public final class AUTeads: NSObject {

    /// The `https://` URL of the article (or screen) the app is showing, passed to Teads with every
    /// request. Teads uses it for brand safety and contextual targeting; requests without it get
    /// less Teads demand. Set it when the content changes, before that screen's ads load. A value
    /// without an `http(s)://` scheme is not sent.
    @objc public static var articleUrl: String?

    /// Teads' verbose logging. Debug builds only: Teads asks that it is off in production.
    @objc public static var debugLogging = false

    /// Turns Teads on. Call once at startup, before `MobileAds.shared.start` and before the first ad
    /// loads. Registers Teads' custom-event classes with the Google Mobile Ads SDK (an optimised
    /// build otherwise strips them, and Teads never serves) and Teads with the Audienzz SDK.
    @objc public static func register() {
        TeadsAdMobMediation.register()
        AUMediationPartners.register(AUTeadsPartner.shared)
    }

    /// The Teads SDK version in the app, for logs and support.
    @objc public static var teadsSdkVersion: String {
        Teads.sdkVersion
    }

    static var validArticleUrl: String? {
        guard let url = articleUrl?.trimmingCharacters(in: .whitespacesAndNewlines),
              url.hasPrefix("https://") || url.hasPrefix("http://") else { return nil }
        return url
    }
}

/// Teads as a banner mediation partner of the Audienzz SDK.
final class AUTeadsPartner: AUBannerMediationPartner {
    static let shared = AUTeadsPartner()

    let name = "teads"
    let adapterClassNames: Set<String> = ["GADMAdapterTeadsBanner"]

    func attach(to slot: AUMediationSlot) -> AUMediationSlotBinding {
        AUTeadsSlotBinding(slot: slot)
    }
}

/// One GAM banner's link to Teads: Teads' settings on every request, with this binding registered
/// as the delegate that follows the creative's aspect ratio.
final class AUTeadsSlotBinding: NSObject, AUMediationSlotBinding, TeadsMediatedAdViewDelegate {
    // Held strongly: the slot exists for this binding. It refers back to its banner weakly.
    private let slot: AUMediationSlot
    private var released = false

    init(slot: AUMediationSlot) {
        self.slot = slot
    }

    func decorate(_ request: Request) {
        request.register(settings())
    }

    func settings() -> TeadsAdapterSettings {
        TeadsAdapterSettings { [weak self] settings in
            if let url = AUTeads.validArticleUrl { settings.pageUrl(url) }
            if AUTeads.debugLogging { settings.enableDebug() }
            // Teads keeps the delegate weakly; the banner that owns this binding keeps it alive.
            if let self, let gamBanner = self.slot.gamBannerView {
                settings.registerAdView(gamBanner, delegate: self)
            }
        }
    }

    func didUpdateRatio(_ adView: UIView, adRatio: TeadsAdRatio) {
        guard !released else { return }
        slot.resize { width in adRatio.calculateHeight(for: width) }
    }

    func unbind() {
        released = true
    }
}

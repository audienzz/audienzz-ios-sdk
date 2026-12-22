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

/// A Google Mobile Ads mediation partner that needs code on every banner slot: its own settings on
/// each request, and a slot that follows the creative's aspect ratio.
///
/// Implemented by the optional Audienzz mediation modules (`AudienzzTeads`), which register it with
/// ``AUMediationPartners``. Apps do not implement it.
public protocol AUBannerMediationPartner: AnyObject {
    /// Short lower-case name, e.g. `teads`. Names the ad config switch (`mediation.<name>.enabled`)
    /// and the request key-value (`au_<name>=1`).
    var name: String { get }

    /// Class names of the partner's GMA adapters, as Ad Manager reports them in `ResponseInfo`.
    var adapterClassNames: Set<String> { get }

    /// Called once for each GAM banner view of a slot the partner is on for. Main thread.
    func attach(to slot: AUMediationSlot) -> AUMediationSlotBinding
}

/// The slot a partner is attached to, as the partner sees it. Main thread only.
public protocol AUMediationSlot: AnyObject {
    /// The slot's GAM banner view (Teads registers it to follow its creative).
    var gamBannerView: AdManagerBannerView? { get }

    /// The ad unit path of the GAM banner view.
    var adUnitPath: String? { get }

    /// Sizes the slot to the partner's creative: the slot's full width, `heightForWidth` of that
    /// width (points). Stays until another source fills the slot or the partner calls it again.
    func resize(heightForWidth: @escaping (CGFloat) -> CGFloat)
}

/// One slot's attachment, held by the slot until it is rebuilt or destroyed.
public protocol AUMediationSlotBinding: AnyObject {
    /// Adds the partner's settings to the request. Called before every auction's Google request.
    func decorate(_ request: Request)

    /// The slot is gone: drop delegates and references.
    func unbind()
}

/// The optional banner mediation partners registered by the app's mediation modules.
///
/// Registration is explicit (`AUTeads.register()`), not a lookup by class name: Swift classes that
/// nothing references are stripped from statically linked release builds, which would switch a
/// partner off silently.
public enum AUMediationPartners {
    private static var registered: [AUBannerMediationPartner] = []
    private static let lock = NSLock()

    /// Registers a partner; a second partner with the same name replaces the first.
    public static func register(_ partner: AUBannerMediationPartner) {
        lock.lock()
        registered.removeAll { $0.name == partner.name }
        registered.append(partner)
        lock.unlock()
        AUDiagnostics.log("mediation", partner.name, [("registered", true)])
    }

    /// The registered partners.
    public static var all: [AUBannerMediationPartner] {
        lock.lock()
        defer { lock.unlock() }
        return registered
    }

    /// The partners on for one ad config: registered, and not switched off by its `mediation`
    /// block (`isEnabled` returns `nil` when the ad config does not say).
    static func active(isEnabled: (String) -> Bool?) -> [AUBannerMediationPartner] {
        all.filter { isEnabled($0.name) != false }
    }

    /// The request key-value that lets the partner's Ad Manager setup match a slot.
    static func targetingKey(for partner: AUBannerMediationPartner) -> String {
        "au_\(partner.name)"
    }

    /// The partner whose adapter filled the response, or `nil` for any other source.
    static func winner(of responseInfo: ResponseInfo?) -> AUBannerMediationPartner? {
        guard let adapter = responseInfo?.loadedAdNetworkResponseInfo?.adNetworkClassName else { return nil }
        return all.first { $0.adapterClassNames.contains(adapter) }
    }

    /// Test hook.
    static func removeAllForTesting() {
        lock.lock()
        registered.removeAll()
        lock.unlock()
    }
}

/// The slot handed to a partner by `AURemoteConfigBannerView`.
final class AURemoteMediationSlot: AUMediationSlot {
    weak var gamBannerView: AdManagerBannerView?
    private let onResize: (@escaping (CGFloat) -> CGFloat) -> Void

    init(gamBannerView: AdManagerBannerView, onResize: @escaping (@escaping (CGFloat) -> CGFloat) -> Void) {
        self.gamBannerView = gamBannerView
        self.onResize = onResize
    }

    var adUnitPath: String? { gamBannerView?.adUnitID }

    func resize(heightForWidth: @escaping (CGFloat) -> CGFloat) {
        if Thread.isMainThread {
            onResize(heightForWidth)
        } else {
            DispatchQueue.main.async { [onResize] in onResize(heightForWidth) }
        }
    }
}

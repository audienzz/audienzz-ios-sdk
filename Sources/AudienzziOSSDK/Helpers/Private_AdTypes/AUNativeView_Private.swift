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

import PrebidMobile
import UIKit
import GoogleMobileAds

@objc
extension AUNativeView {
    override func detectVisible() {
        guard isLazyLoad, !isLazyLoaded, let request = gamRequest else {
            return
        }

        #if DEBUG
            AULogEvent.logDebug("[AUNativeView] became visible")
        #endif
        fetchRequest(request)
        isLazyLoaded = true
    }

    override func fetchRequest(_ gamRequest: AdManagerRequest) {
        guard let generation = configuredDemandRefresh?.begin({ [weak self] in self?.fetchRequest(gamRequest) }) else { return }
        // A fresh copy per auction: a refresh re-running Prebid on the same object would otherwise
        // carry the previous auction's bid keys.
        let publisherRequest = gamRequest
        let gamRequest = AUAuctionTargeting.request(from: publisherRequest, slot: slotTargeting)
        AUAuctionTargeting.prepareDemand(nativeUnit, slot: slotTargeting)
        switch adType {
        case .origin:
            let prebidGuard = AUAuctionTargeting.PrebidGuard(gamRequest)
            nativeUnit.fetchDemand(adObject: gamRequest) {
                [weak self] resultCode in
                AULogEvent.logDebug(
                    "Audienz demand fetch for GAM \(resultCode.name())"
                )
                guard let self = self, self.configuredDemandRefresh?.finish(generation) == true else { return }
                // Prebid removed every `hb_` key before it bid, the publisher's too.
                prebidGuard.restore(into: gamRequest)
                self.onLoadRequest?(gamRequest)
            }
        case .rendering:
            nativeUnit.fetchDemand { [weak self] bidInfo in
                AULogEvent.logDebug(
                    "Audienz demand fetch for GAM \(bidInfo.resultCode.name())"
                )
                guard let self = self, self.configuredDemandRefresh?.finish(generation) == true else { return }
                self.onNativeLoadRequest?(
                    gamRequest,
                    bidInfo.targetingKeywords ?? [:]
                )
            }
        case .none:
            break
        }
    }

    func findingNative(_ adObject: AnyObject) {
        if isLazyLoad, isLazyLoaded {
            Utils.shared.delegate = subdelegate
            Utils.shared.findNative(adObject: adObject)
        } else {
            Utils.shared.delegate = subdelegate
            Utils.shared.findNative(adObject: adObject)
        }
    }
}

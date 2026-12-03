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
import PrebidMobile
import CoreLocation

@objcMembers
public class AUTargeting: NSObject {
    public static var shared = AUTargeting()

    internal var customTargetingManager = CustomTargetingManager(
        sdkPlatform: "ios",
        sdkVersion: AUSDKVersion
    )

    // MARK: - OMID Partner

    public var omidPartnerName: String? {
        get { Targeting.shared.omidPartnerName }
        set { Targeting.shared.omidPartnerName = newValue }
    }

    public var omidPartnerVersion: String? {
        get { Targeting.shared.omidPartnerVersion }
        set { Targeting.shared.omidPartnerVersion = newValue }
    }

    // MARK: - User Information

    /**
     Placeholder for User Identity Links.
     The data from this property will be added to usr.ext.eids
     */
    public var eids: [[String: Any]]? {
        get { Targeting.shared.getExternalUserIds() }
        set {
            guard let externalIdsArray = newValue else {
                return
            }

            let externalUserIds = externalIdsArray.compactMap {
                ExternalUserId.from(json: $0)
            }
            Targeting.shared.setExternalUserIds(externalUserIds)
        }
    }

    /**
     Placeholder for exchange-specific extensions to OpenRTB.
     */
    public var userExt: [String: AnyHashable]? {
        get { Targeting.shared.userExt }
        set { Targeting.shared.userExt = newValue }
    }

    // MARK: - COPPA

    /**
     Objective C analog of subjectToCOPPA
     */
    public var coppa: NSNumber? {
        set { Targeting.shared.coppa = newValue }
        get { Targeting.shared.coppa }
    }

    /**
     Integer flag indicating if this request is subject to the COPPA regulations
     established by the USA FTC, where 0 = no, 1 = yes
     */
    public var subjectToCOPPA: Bool? {
        set { Targeting.shared.subjectToCOPPA = newValue }
        get { Targeting.shared.subjectToCOPPA }
    }

    // MARK: - GDPR

    /**
     * The boolean value set by the user to collect user data
     */
    public var subjectToGDPR: Bool? {
        set { Targeting.shared.subjectToGDPR = newValue }

        get { Targeting.shared.subjectToGDPR }
    }

    public func setSubjectToGDPR(_ newValue: NSNumber?) {
        Targeting.shared.setSubjectToGDPR(newValue)
    }

    public func getSubjectToGDPR() -> NSNumber? {
        Targeting.shared.getSubjectToGDPR()
    }

    // MARK: - GDPR Consent

    /**
     * The consent string for sending the GDPR consent
     */
    public var gdprConsentString: String? {
        set { Targeting.shared.gdprConsentString = newValue }
        get { Targeting.shared.gdprConsentString }
    }

    // MARK: - TCFv2

    public var purposeConsents: String? {
        set { Targeting.shared.purposeConsents = newValue }
        get { Targeting.shared.purposeConsents }
    }

    /*
     Purpose 1 - Store and/or access information on a device
     */
    public func getDeviceAccessConsent() -> Bool? {
        Targeting.shared.getDeviceAccessConsent()
    }

    public func getDeviceAccessConsentObjc() -> NSNumber? {
        Targeting.shared.getDeviceAccessConsent() as NSNumber?
    }

    public func getPurposeConsent(index: Int) -> Bool? {
        Targeting.shared.getPurposeConsent(index: index)
    }

    public func isAllowedAccessDeviceData() -> Bool {
        Targeting.shared.isAllowedAccessDeviceData()
    }

    // MARK: - External User Ids
    public func getExternalUserIds() -> [[AnyHashable: Any]]? {
        Targeting.shared.getExternalUserIds()
    }

    // MARK: - Application Information

    /**
     This is the deep-link URL for the app screen that is displaying the ad. This can be an iOS universal link.
     */
    public var contentUrl: String? {
        get { Targeting.shared.contentUrl }
        set { Targeting.shared.contentUrl = newValue }
    }

    /**
     App's publisher name.
     */
    public var publisherName: String? {
        get { Targeting.shared.publisherName }
        set { Targeting.shared.publisherName = newValue }
    }

    /**
     ID of publisher app in Apple’s App Store.
     */
    public var sourceapp: String? {
        get { Targeting.shared.sourceapp }
        set { Targeting.shared.sourceapp = newValue }
    }

    public var storeURL: String? {
        get { Targeting.shared.storeURL }
        set { Targeting.shared.storeURL = newValue }
    }

    public var domain: String? {
        get { Targeting.shared.domain }
        set { Targeting.shared.domain = newValue }
    }

    /**
     * The itunes app id for targeting
     */
    public var itunesID: String? {
        get { Targeting.shared.itunesID }
        set { Targeting.shared.itunesID = newValue }
    }

    /**
     * The application location for targeting
     */
    public var location: CLLocation? {
        get { Targeting.shared.location }
        set { Targeting.shared.location = newValue }
    }

    // MARK: - Location and connection information

    /**
     CLLocationCoordinate2D.
     See CoreLocation framework documentation.
     */
    public var coordinate: NSValue? {
        get { Targeting.shared.coordinate }
        set { Targeting.shared.coordinate = newValue }
    }

    // MARK: - Public Methods

    public func addParam(_ value: String, withName: String?) {
        Targeting.shared.addParam(value, withName: withName)
    }

    // Store location in the user's section
    public func setLatitude(_ latitude: Double, longitude: Double) {
        Targeting.shared.setLatitude(latitude, longitude: longitude)
    }

    // MARK: - Access Control List (ext.prebid.data)

    public func addBidderToAccessControlList(_ bidderName: String) {
        Targeting.shared.addBidderToAccessControlList(bidderName)
    }

    public func removeBidderFromAccessControlList(_ bidderName: String) {
        Targeting.shared.removeBidderFromAccessControlList(bidderName)
    }

    public func clearAccessControlList() {
        Targeting.shared.clearAccessControlList()
    }

    public func getAccessControlList() -> [String] {
        Targeting.shared.getAccessControlList()
    }

    public var accessControlList: [String] {
        Targeting.shared.accessControlList
    }

    // MARK: - Global User Data (user.ext.data)

    public func addUserData(key: String, value: String) {
        // userExt is nil until first set; optional-chaining alone silently
        // dropped the write. Initialize it so the value actually lands.
        if Targeting.shared.userExt == nil {
            Targeting.shared.userExt = [:]
        }
        Targeting.shared.userExt?["\(key)"] = value
    }

    public func updateUserData(key: String, value: Set<String>) {
        if Targeting.shared.userExt == nil {
            Targeting.shared.userExt = [:]
        }
        Targeting.shared.userExt?["\(key)"] = value
    }

    // MARK: - Global User Keywords (user.keywords)

    public func addUserKeyword(_ newElement: String) {
        Targeting.shared.addUserKeyword(newElement)
    }

    public func addUserKeywords(_ newElements: Set<String>) {
        Targeting.shared.addUserKeywords(newElements)
    }

    public func removeUserKeyword(_ element: String) {
        Targeting.shared.removeUserKeyword(element)
    }

    public func clearUserKeywords() {
        Targeting.shared.clearUserKeywords()
    }

    public func getUserKeywords() -> [String] {
        Targeting.shared.getUserKeywords()
    }

    // MARK: - Global Data (app.ext.data)

    public func addAppExtData(key: String, value: String) {
        Targeting.shared.addAppExtData(key: key, value: value)
    }

    public func updateAppExtData(key: String, value: Set<String>) {
        Targeting.shared.updateAppExtData(key: key, value: value)
    }

    public func removeAppExtData(for key: String) {
        Targeting.shared.removeAppExtData(for: key)
    }

    public func clearAppExtData() {
        Targeting.shared.clearAppExtData()
    }

    public func getAppExtData() -> [String: [String]] {
        Targeting.shared.getAppExtData()
    }

    // MARK: - Global Keywords (app.keywords)

    public func addAppKeyword(_ newElement: String) {
        Targeting.shared.addAppKeyword(newElement)
    }

    public func addAppKeywords(_ newElements: Set<String>) {
        Targeting.shared.addAppKeywords(newElements)
    }

    public func removeAppKeyword(_ element: String) {
        Targeting.shared.removeAppKeyword(element)
    }

    public func clearAppKeywords() {
        Targeting.shared.clearAppKeywords()
    }

    public func getAppKeywords() -> [String] {
        Targeting.shared.getAppKeywords()
    }

    // MARK: - Global ORTB config

    public func getGlobalOrtbConfig() -> String? {
        Targeting.shared.getGlobalORTBConfig()
    }

    public func setGlobalOrtbConfig(ortbConfig: String) {
        guard let customOrtb = ArbitraryGlobalORTBHelper.init(ortb: ortbConfig)
            .getValidatedORTBDict() else {
            AULogEvent.logDebug(
                "Provided ortb config couldn't be parsed successfully"
            )
            return
        }

        // Start from the current global ORTB config so previously-set publisher
        // data (contextual app.content.data, user.ext.data, etc.) is preserved
        // and merged into — not replaced — by this fragment.
        var combinedOrtb: [String: Any] = [:]
        if let existing = Targeting.shared.getGlobalORTBConfig(),
           let existingOrtb = ArbitraryGlobalORTBHelper.init(ortb: existing)
            .getValidatedORTBDict() {
            combinedOrtb = existingOrtb
        }

        if let schainConfig = Audienzz.shared.audienzzSchainObjectConfig,
           let schainOrtb = ArbitraryGlobalORTBHelper.init(ortb: schainConfig)
            .getValidatedORTBDict() {
            combinedOrtb = combinedOrtb.deepMerging(with: schainOrtb)
        }

        combinedOrtb = combinedOrtb.deepMerging(with: customOrtb)

        // Always embed Audienzz SDK metadata in app.ext.audienzz so every
        // Prebid request carries the SDK identifier and version.
        combinedOrtb = combinedOrtb.deepMerging(with: sdkMetaOrtb)

        guard
            let combinedOrtbString = try? AUTargetingUtils.toString(
                jsonDictionary: combinedOrtb
            )
        else {
            AULogEvent.logDebug(
                "Combined ortbConfig object is not valid JSON and will be ignored."
            )
            return
        }

        Targeting.shared.setGlobalORTBConfig(combinedOrtbString)
    }

    /// Extra fields contributed by a bridge SDK (e.g. "rn_v": "0.4.1").
    private var bridgeOrtbFields: [String: String] = [:]

    /// Always-present ORTB metadata — includes native SDK identity and any
    /// bridge version set via setBridgeTargeting. Never overridable by publishers.
    private var sdkMetaOrtb: [String: Any] {
        var audienzz: [String: Any] = [
            "sdk": "ios",
            "v": AUSDKVersion
        ]
        bridgeOrtbFields.forEach { audienzz[$0.key] = $0.value }
        return ["app": ["ext": ["audienzz": audienzz]]]
    }

    /** Add single key-value targeting */
    public func addGlobalTargeting(key: String, value: String) {
        customTargetingManager.addCustomTargeting(key: key, value: value)

        applyTargeting()

    }

    /** Add single key - multiple values targeting */
    public func addGlobalTargeting(key: String, values: Set<String>) {
        customTargetingManager.addCustomTargeting(key: key, values: values)

        applyTargeting()

    }

    /** Replace the value set for an existing key */
    public func updateGlobalTargeting(key: String, values: Set<String>) {
        customTargetingManager.removeCustomTargeting(key: key)
        customTargetingManager.addCustomTargeting(key: key, values: values)

        applyTargeting()
    }

    /// The `app.content.keywords` string the global targeting last wrote. `setGlobalOrtbConfig`
    /// merges into the existing config and cannot remove a field, so removing the last key (or
    /// `clearGlobalTargeting`) left the old string in every later bid request.
    private var appliedKeywords: String?

    private func applyTargeting() {
        let customTargetingDictionary =
            customTargetingManager.buildOrtbCustomTargeting()
        removeAppliedKeywords()
        appliedKeywords = AUSlotTargeting.globalKeywords(
            in: try? AUTargetingUtils.toString(jsonDictionary: customTargetingDictionary))

        guard
            let customTargetingJsonString = try? AUTargetingUtils.toString(
                jsonDictionary: customTargetingDictionary
            )
        else {
            AULogEvent.logDebug(
                "Received ortbConfig object is not valid JSON and will be ignored."
            )
            return

        }

        setGlobalOrtbConfig(ortbConfig: customTargetingJsonString)
    }

    /// Takes the keywords this class wrote out of Prebid's global config, leaving a string someone
    /// else put there since alone.
    private func removeAppliedKeywords() {
        guard let applied = appliedKeywords,
              let existing = Targeting.shared.getGlobalORTBConfig(),
              var ortb = try? AUTargetingUtils.dictionary(from: existing),
              var app = ortb["app"] as? [String: Any],
              var content = app["content"] as? [String: Any],
              content["keywords"] as? String == applied else { return }
        content.removeValue(forKey: "keywords")
        if content.isEmpty { app.removeValue(forKey: "content") } else { app["content"] = content }
        if app.isEmpty { ortb.removeValue(forKey: "app") } else { ortb["app"] = app }
        guard let string = try? AUTargetingUtils.toString(jsonDictionary: ortb) else { return }
        Targeting.shared.setGlobalORTBConfig(string)
    }

    /**
     * Set a bridge-layer SDK identity key (e.g. "au_rn_v", "au_flutter_v").
     *
     * The key is stored as a reserved GAM targeting entry (wins over any
     * publisher-set value with the same name and cannot be removed via
     * removeGlobalTargeting / clearGlobalTargeting) and is also embedded in
     * app.ext.audienzz in every Prebid bid request.
     *
     * The ORTB sub-key is derived by stripping the "au_" prefix:
     *   "au_rn_v" → ext.audienzz.rn_v
     */
    @objc(setBridgeTargetingWithKey:value:)
    public func setBridgeTargeting(key: String, value: String) {
        customTargetingManager.setReservedTargeting(key: key, value: value)
        let ortbKey = key.hasPrefix("au_") ? String(key.dropFirst(3)) : key
        bridgeOrtbFields[ortbKey] = value
        applyTargeting()
    }

    /** Remove targeting for specific key — silently skips SDK-reserved keys. */
    public func removeGlobalTargeting(key: String) {
        // customTargetingManager.removeCustomTargeting already skips reserved keys
        customTargetingManager.removeCustomTargeting(key: key)

        applyTargeting()
    }

    /** Clear all publisher targeting — SDK-reserved keys are preserved. */
    public func clearGlobalTargeting() {
        customTargetingManager.clearCustomTargeting()

        applyTargeting()
    }
}

extension UserUniqueID {
    public static func from(json: [String: Any]) -> UserUniqueID? {
        guard let id = json["id"] as? String,
            let aType = json["atype"] as? NSNumber
        else {
            return nil
        }

        let ext = json["ext"] as? [String: Any]

        return UserUniqueID(uniqueId: id, aType: aType, ext: ext)
    }
}

extension ExternalUserId {
    public static func from(json: [String: Any]) -> ExternalUserId? {
        guard let source = json["source"] as? String else {
            return nil
        }

        var uids: [UserUniqueID] = []
        if let uidDicts = json["uids"] as? [[String: Any]] {
            for uidDict in uidDicts {
                if let uid = UserUniqueID.from(json: uidDict) {
                    uids.append(uid)
                }
            }
        }

        let ext = json["ext"] as? [String: Any]

        return ExternalUserId(source: source, uids: uids, ext: ext)
    }
}

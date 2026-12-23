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
import PrebidMobile
import UIKit

private let customPrebidServerURL = "https://ib.adnxs.com/openrtb2/prebid"
private let prebidServerAccountId = "3927"
private let customStatusEndpoint = "https://ib.adnxs.com/status"

internal let AUSDKVersion = "0.4.13"

@objcMembers
public class Audienzz: NSObject {
    var audienzzSchainObjectConfig: String?

    // MARK: - Properties (SDK)

    public var timeoutUpdated: Bool {
        get { Prebid.shared.timeoutUpdated }
        set { Prebid.shared.timeoutUpdated = newValue }
    }

    public var audienzServerAccountId: String {
        get { Prebid.shared.prebidServerAccountId }
        set { Prebid.shared.prebidServerAccountId = newValue }
    }

    public var pbsDebug: Bool {
        get { Prebid.shared.pbsDebug }
        set { Prebid.shared.pbsDebug = newValue }
    }

    public var customHeaders: [String: String] {
        get { Prebid.shared.customHeaders }
        set { Prebid.shared.customHeaders = newValue }
    }

    public var storedBidResponses: [String: String] {
        get { Prebid.shared.storedBidResponses }
        set { Prebid.shared.storedBidResponses = newValue }
    }

    public static let shared = Audienzz()

    /// Call before initialization for test/staging apps, or when using a direct integration.
    /// Remote initialization supplies publisherId automatically. Invalid environments leave state unchanged.
    @discardableResult public func configureAnalytics(publisherId: String?, environment: String) -> Bool {
        AUAnalyticsContext.shared.configure(publisherId: publisherId, environment: environment)
    }

    public func configureSDK(companyId: String, appVolume: Float = 0) {
        setupPrebid(companyId, appVolume: appVolume)

        do {
            try Prebid.initializeSDK(serverURL: customPrebidServerURL) {
                status,
                    error in
                self.handleInitializationResultStatus(status: status)


                if let error = error {
                    AULogEvent.logDebug("Initialization Error: \(error)")
                }
            }
        } catch {
            AULogEvent.logDebug(
                "Audienzz SDK initialization failed with error: \(error.localizedDescription)"
            )
        }
    }

    public func configureSDK(
        companyId: String,
        gadMobileAdsVersion: String? = nil,
        appVolume: Float = 0
    ) {
        setupPrebid(companyId, appVolume: appVolume)

        do {
            try Prebid.initializeSDK(
                serverURL: customPrebidServerURL,
                gadMobileAdsVersion: gadMobileAdsVersion
            ) { status, error in
                if let error = error {
                    AULogEvent.logDebug(
                        "Initialization Error: \(error.localizedDescription)"
                    )
                    return
                }

                self.handleInitializationResultStatus(status: status)
            }
        } catch {
            AULogEvent.logDebug(
                "Audienzz SDK initialization failed with error: \(error.localizedDescription)"
            )
        }
    }

    /// Analytics reports the config's own `sdkId` (fetched or cached); without one it keeps the id
    /// the app initialized with.
    internal func applyConfiguredSdkId(_ config: RemotePublisherConfiguration?) {
        if let sdkId = config?.sdkId { AUAnalyticsContext.shared.setPublisherId(sdkId) }
    }

    public func configureWithRemoteSDK(
        gadMobileAdsVersion: String? = nil
    ) async throws {
        AUAnalyticsContext.shared.setPublisherId(AudienzzRemoteConfig.shared.publisherId)
        // Apply muted default immediately so ads are always muted even if remote
        // config is unavailable (network error, backend not ready, nil response).
        // The value will be overridden below once the remote config is fetched.
        applyGamAppVolume(0)

        do {
            try await AudienzzRemoteConfig.shared.fetchPublisherConfig()
        } catch {
            // Don't abort init on fetch failure — fall through to the fallback
            // below so a first-launch user on a flaky network can still monetize.
            AULogEvent.logDebug(
                "Audienzz Remote Config fetch failed: \(error). Falling back to default Prebid host/account."
            )
        }

        applyConfiguredSdkId(AudienzzRemoteConfig.shared.publisherConfig)

        guard let publisherConfig = AudienzzRemoteConfig.shared.publisherConfig else {
            // Cold start with no cache and no network: initialize Prebid with the
            // hardcoded default host/account instead of leaving the SDK dead.
            AULogEvent.logDebug(
                "Audienzz Remote Config unavailable — initializing with default Prebid host/account"
            )
            setupRemotePrebid(
                AudienzzRemoteConfig.shared.publisherId ?? "1",
                prebidServerAccountId: prebidServerAccountId,
                prebidStatusUrl: customStatusEndpoint,
                appVolume: 0
            )
            initializePrebid(
                serverURL: customPrebidServerURL,
                gadMobileAdsVersion: gadMobileAdsVersion,
            )
            // Keep fetching; once the config arrives, apply it as if it had been there at init.
            // Remote banners waiting for their ad config load on the same fetch.
            await AudienzzRemoteConfig.shared.startRecovery { [weak self] config in
                AULogEvent.logDebug("Audienzz Remote Config arrived after init — applying it")
                self?.applyConfiguredSdkId(config)
                self?.applyRemotePublisherConfig(config, gadMobileAdsVersion: gadMobileAdsVersion)
            }
            return
        }

        applyRemotePublisherConfig(publisherConfig, gadMobileAdsVersion: gadMobileAdsVersion)
    }

    /// Sets up Prebid from the publisher config (account, status URL, GAM volume, schain, ortb) and
    /// initializes it with the config's server. At init, and again when the config only arrives
    /// after a first launch without network (`initializeSDK` then switches Prebid to that server).
    private func applyRemotePublisherConfig(
        _ publisherConfig: RemotePublisherConfiguration,
        gadMobileAdsVersion: String?
    ) {
        setupRemotePrebid(
            AudienzzRemoteConfig.shared.publisherId ?? "1",
            prebidServerAccountId: publisherConfig.prebidServer.accountId,
            prebidStatusUrl: publisherConfig.prebidServer.statusUrl,
            appVolume: publisherConfig.gamConfig?.appVolume ?? 0
        )

        if let schain = publisherConfig.ortb?.schain {
            // Build via JSONSerialization instead of string interpolation so a
            // quote/backslash in the backend-provided asi/sid can't produce
            // malformed JSON (which silently drops the schain).
            let schainDict: [String: Any] = [
                "source": [
                    "ext": [
                        "schain": [
                            "complete": 1,
                            "nodes": [[
                                "asi": schain.advertisingSystemDomain,
                                "sid": schain.sellerId,
                                "hp": 1
                            ]],
                            "ver": "1.0"
                        ]
                    ]
                ]
            ]
            if let data = try? JSONSerialization.data(withJSONObject: schainDict),
               let schainJson = String(data: data, encoding: .utf8) {
                setSchainObject(schain: schainJson)
            }
        }

        if let ortb = publisherConfig.ortb {
            AUTargeting.shared.publisherName = ortb.publisherName
            AUTargeting.shared.domain = ortb.domain
        }

        if let iosOrtb = publisherConfig.ios?.ortb {
            AUTargeting.shared.storeURL = iosOrtb.storeUrl
            AUTargeting.shared.sourceapp = iosOrtb.sourceApp
            AUTargeting.shared.itunesID = iosOrtb.bundleId
        }

        initializePrebid(
            serverURL: publisherConfig.prebidServer.url,
            gadMobileAdsVersion: gadMobileAdsVersion,
        )
    }

    /// Shared Prebid initialization used by the remote-config flow (both the
    /// happy path and the default-host fallback).
    private func initializePrebid(
        serverURL: String,
        gadMobileAdsVersion: String?
    ) {
        do {
            try Prebid.initializeSDK(
                serverURL: serverURL,
                gadMobileAdsVersion: gadMobileAdsVersion
            ) { status, error in
                if let error = error {
                    AULogEvent.logDebug(
                        "Initialization Error: \(error.localizedDescription)"
                    )
                    return
                }

                self.handleInitializationResultStatus(status: status)
            }
        } catch {
            AULogEvent.logDebug(
                "Audienzz SDK initialization failed with error: \(error.localizedDescription)"
            )
        }
    }

    // MARK: - Public Init For RN Bridg (Audienzz)

    /// Stable Obj-C selector for RN bridge: `configureSDK_RNWithCompanyId:completion:`
    @objc(configureSDK_RNWithCompanyId:completion:)
    public func configureSDK_RN(
        companyId: String,
        completion: (() -> Void)?
    ) {
        configureSDK_RN(companyId: companyId, appVolume: 0, completion)
    }

    /// Special method used for RN bridging initialization
    public func configureSDK_RN(
        companyId: String,
        appVolume: Float = 0,
        _ completion: (() -> Void)? = nil
    ) {
        Task {
            setupPrebid(companyId, appVolume: appVolume)

            do {
                try Prebid.initializeSDK(serverURL: customPrebidServerURL) {
                    status,
                        error in
                    self.handleInitializationResultStatus(status: status)

                    if let error = error {
                        AULogEvent.logDebug("Initialization Error: \(error)")
                    }

                    completion?()
                }
            } catch {
                AULogEvent.logDebug(
                    "Audienzz SDK initialization failed with error: \(error.localizedDescription)"
                )
                // You may want to call completion here as well depending on your error handling strategy
                completion?()
            }
        }
    }

    /// Special method used for RN bridging initialization
    public func configureSDK_RN(
        companyId: String,
        gadMobileAdsVersion: String?,
        appVolume: Float = 0,
        _ completion: (() -> Void)? = nil
    ) {
        Task {
            setupPrebid(companyId, appVolume: appVolume)

            do {
                try Prebid.initializeSDK(
                    serverURL: customPrebidServerURL,
                    gadMobileAdsVersion: gadMobileAdsVersion
                ) { status, error in
                    if let error = error {
                        AULogEvent.logDebug(
                            "Initialization Error: \(error.localizedDescription)"
                        )
                        // Must still resolve the bridge promise, otherwise the
                        // RN/JS caller hangs forever on init failure.
                        completion?()
                        return
                    }

                    self.handleInitializationResultStatus(status: status)
                    completion?()
                }
            } catch {
                AULogEvent.logDebug(
                    "Audienzz SDK initialization failed with error: \(error.localizedDescription)"
                )
                // You may want to call completion here as well depending on your error handling strategy
                completion?()
            }
        }
    }

    // MARK: - Public Properties (Audienzz)

    /// Sets the global GMA ad audio volume.
    ///
    /// Can be called at any time after initialization to update the volume mid-session.
    /// The value set here takes precedence over the backend `gamConfig.setAppVolume` for the
    /// remainder of the session.
    ///
    /// - Parameter volume: Audio level in range [0.0, 1.0]. 0.0 = muted, 1.0 = full device volume.
    ///                     Values outside the range are clamped automatically.
    public func setAppVolume(_ volume: Float) {
        let clamped = min(max(volume, 0), 1)
        if clamped != volume {
            AULogEvent.logDebug("setAppVolume: \(volume) is out of [0.0, 1.0], clamped to \(clamped)")
        }
        MobileAds.shared.applicationVolume = clamped
        MobileAds.shared.isApplicationMuted = (clamped == 0)
        AULogEvent.logDebug("GMA app volume updated to \(clamped), muted=\(clamped == 0)")
    }

    // MARK: - Smart refresh v2 (screen-aware) feature flag

    /// Local override for the screen-aware smart-refresh model (directional viewport gate +
    /// screen-navigation pause/reload). Takes precedence over the backend
    /// `publisherConfig.smartRefreshV2` for the remainder of the session. `nil` (default) = defer
    /// to the backend value; `false`/`true` = force off/on regardless of the backend.
    public var smartRefreshV2Override: Bool?

    /// Objective-C entry point for the override above.
    ///
    /// A Swift `Bool?` is not representable in Objective-C, so `smartRefreshV2Override` is absent
    /// from the generated header and the React Native bridge — which is Objective-C — could not
    /// build against it at all. Setting the tri-state from ObjC needs an explicit method.
    @objc public func setSmartRefreshV2Override(_ enabled: Bool) {
        smartRefreshV2Override = enabled
    }

    /// Clears the local override, deferring to the backend `smartRefreshV2` value again.
    @objc public func clearSmartRefreshV2Override() {
        smartRefreshV2Override = nil
    }

    /// Resolved smart-refresh-v2 flag: local override wins, else the backend publisher config, else
    /// `false` (legacy smart refresh). Read at use-time so it picks up the async remote config once
    /// it loads.
    /// Whether any PPID may be sent. Backend-controlled; absent → enabled.
    ///
    /// There is deliberately no public setter. A PPID is always sent unless the backend turns it
    /// off for that publisher, and the only thing an app decides is *which* identifier to use, via
    /// `PPIDManager.setPublisherPPID`.
    internal var isPpidEnabled: Bool {
        backendPpidEnabled ?? AudienzzRemoteConfig.shared.publisherConfig?.ppidEnabled ?? true
    }

    private var backendPpidEnabled: Bool?

    /// Applies the publisher config's PPID switch.
    ///
    /// The SDK reads it from its own remote config when it fetched that itself. The Flutter
    /// bridge fetches the publisher config in Dart, so `publisherConfig` is nil there and the
    /// resolved value has to be handed down instead. Not part of the documented app-facing API.
    public func applyBackendPpidConfig(ppidEnabled: Bool?) {
        backendPpidEnabled = ppidEnabled
    }

    /// Whether `au_mediationExcl=1` may be sent for own campaigns. Backend-controlled
    /// (`mediationExclEnabled` in the publisher config); absent → enabled. No app-facing setter.
    internal var isMediationExclEnabled: Bool {
        backendMediationExclEnabled ?? AudienzzRemoteConfig.shared.publisherConfig?.mediationExclEnabled ?? true
    }

    private var backendMediationExclEnabled: Bool?

    /// Applies the publisher config's `mediationExclEnabled` switch, for bridges that fetch the
    /// publisher config themselves (Flutter). Not part of the documented app-facing API.
    public func applyBackendMediationExclConfig(enabled: Bool?) {
        backendMediationExclEnabled = enabled
    }

    /// For bridges that fetch publisher configuration themselves; not an app-facing override.
    public func applyBackendAnalyticsConfig(batchSize: Int?) {
        AUAnalyticsBatchSettings.shared.applyBackendConfig(batchSize)
    }

    internal var isSmartRefreshV2Enabled: Bool {
        smartRefreshV2Override
            ?? AudienzzRemoteConfig.shared.publisherConfig?.smartRefreshV2
            ?? false
    }

    /// When `true`, a screen-change reload (smart refresh v2, on returning to a screen) briefly
    /// blanks the current banner — keeping the slot's size — until the fresh ad renders, making the
    /// refresh visually obvious. Default `false`. Only affects screen-change reloads, not periodic
    /// refresh.
    public var blankOnScreenReload: Bool = false

    /// Emit one greppable `AUDZ …` line per decision the SDK makes about a slot: which page became
    /// current, which page a slot belongs to, when an auction started, and why one did not.
    ///
    /// Off by default. Turn it on **before** configuring the SDK when you need a log you can
    /// capture on a device and hand to someone else — it is not `#if DEBUG`-gated, so it survives a
    /// release or TestFlight build, which is exactly the build a tester is usually running.
    /// Route it somewhere other than the console with ``AUDiagnostics/sink``.
    ///
    /// The Android, Flutter and React Native SDKs emit the same line format, so one flow can be
    /// compared across platforms.
    public var diagnosticsEnabled: Bool {
        get { AUDiagnostics.isEnabled }
        set { AUDiagnostics.isEnabled = newValue }
    }

    public var timeoutMillis: Int {
        // Assigning Prebid's `timeoutMillis` also updates `timeoutMillisDynamic`
        // (via its didSet), so the auction picks up the value AND the getter
        // reflects what was set. Writing only Dynamic left the getter stale.
        get { Prebid.shared.timeoutMillis }
        set { Prebid.shared.timeoutMillis = newValue }
    }

    public var timeoutMillisDynamic: NSNumber? {
        get { Prebid.shared.timeoutMillisDynamic }
        set { Prebid.shared.timeoutMillisDynamic = newValue }
    }

    public var storedAuctionResponse: String? {
        // Previously a dead stored property — setting it never reached Prebid,
        // so the stored-auction-response feature silently did nothing.
        get { Prebid.shared.storedAuctionResponse }
        set { Prebid.shared.storedAuctionResponse = newValue }
    }

    // MARK: - Stored Bid Response

    public func addStoredBidResponse(bidder: String, responseId: String) {
        Prebid.shared.storedBidResponses[bidder] = responseId
    }

    public func clearStoredBidResponses() {
        storedBidResponses.removeAll()
    }

    public func getStoredBidResponses() -> [[String: String]]? {
        var storedBidResponses: [[String: String]] = []

        for (bidder, responseId) in Prebid.shared.storedBidResponses {
            var storedBidResponse: [String: String] = [:]
            storedBidResponse["bidder"] = bidder
            storedBidResponse["id"] = responseId
            storedBidResponses.append(storedBidResponse)
        }
        return storedBidResponses.isEmpty ? nil : storedBidResponses
    }

    // MARK: - Custom Headers

    public func addCustomHeader(name: String, value: String) {
        customHeaders[name] = value
    }

    public func clearCustomHeaders() {
        customHeaders.removeAll()
    }

    /// Set publisher schain object to use with ad requests
    public func setSchainObject(schain: String) {
        audienzzSchainObjectConfig = schain
        AUTargeting.shared.setGlobalOrtbConfig(ortbConfig: schain)
    }

    /// Report every navigation destination, including ad-free screens, before creating its ads.
    /// The screen name is derived from the controller's type unless `name` is provided. Each call
    /// starts a new analytics page visit. Do not call solely for app resume or SDK interstitial
    /// dismissal; native recovers those ads while preserving the current page identity.
    public func pageImpression(_ viewController: UIViewController, name: String? = nil) {
        let screenName = name ?? String(describing: type(of: viewController))
        AULogEvent.logDebug(
            "[Audienzz][pageImpression] viewController=\(type(of: viewController)) → \"\(screenName)\" (\(name == nil ? "derived" : "override"))")
        notifyScreenResumed(viewController, name: screenName)
    }

    /// Report a navigation destination by an explicit name (e.g. a SwiftUI or route
    /// name). Fires the page impression and drives screen-aware smart refresh (v2) for banners tagged
    /// with the same name via `AUBannerView.setScreen(_:)` — matched by value.
    @objc(pageImpressionWithName:)
    public func pageImpression(_ name: String) {
        AULogEvent.logDebug("[Audienzz][pageImpression] name=\"\(name)\"")
        notifyScreenResumed(name as AnyObject, name: name)
    }

    /// Report a screen whose identity and analytics name are different things.
    ///
    /// `pageId` identifies the *page instance* and is matched by value against a banner's
    /// `setScreen(_:)`; `name` is what analytics records. They are separated because a name legit-
    /// imately repeats — two article screens are both "article" — while ownership must not. Passing
    /// the name as both, which ``pageImpression(_:)-(String)`` does, makes the second article's page
    /// impression recreate the first article's banners instead of releasing them.
    ///
    /// Host bridges mint the id per route instance. A native app with distinct view controllers
    /// should keep using ``pageImpression(_:name:)`` and let identity be the controller.
    @objc(pageImpressionWithPageId:name:)
    public func pageImpression(pageId: String, name: String) {
        AULogEvent.logDebug("[Audienzz][pageImpression] pageId=\"\(pageId)\" name=\"\(name)\"")
        notifyScreenResumed(pageId as NSString, name: name)
    }

    /// Single sink for the manual page-impression API: page impression + the page-scoped ad
    /// coordinator. Takes any screen token (a `UIViewController` or a name).
    ///
    /// Ads are page-scoped unconditionally — this is NOT gated on `isSmartRefreshV2Enabled`, which
    /// now only selects the viewport gate used for scroll pause/resume. Every page impression
    /// releases the previous page's banners and reloads the incoming page's, so a banner can never
    /// keep auctioning for a screen the user has left.
    internal func notifyScreenResumed(_ screen: AnyObject, name: String) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { self.notifyScreenResumed(screen, name: name) }
            return
        }
        AULogEvent.logDebug("[Audienzz][pageImpression] firing → \"\(name)\"")
        AUDiagnostics.log("page", "impression", [
            ("id", AUScreenAdCoordinator.diagnosticToken(for: screen)),
            ("name", name),
        ])
        // An explicit report always wins over a pending automatic foreground one, and claims this
        // foreground visit so an activation arriving afterwards doesn't schedule a duplicate.
        reportedInThisForegroundVisit = true
        cancelPendingForegroundRecovery()
        // Armed on the first page impression, so there is always an active screen to re-fire for.
        observeForegroundRecovery()
        AUEventsManager.shared.onScreenResumed(screenName: name)
        AUScreenAdCoordinator.shared.onScreenResumed(screen, name: name)
        // Emitted only once the transition is complete. An observer is free to report another page
        // — the bridges hand this to app code — and running it mid-transition let that nested
        // report finish first, after which this call's sweep overwrote it with the older page.
        // The ROUTING key, not the display name. A bridge matches its banners against the token the
        // coordinator is now holding, so emitting the name would leave every bridge banner unable to
        // recognise its own page impression whenever the two differ. They are identical for a
        // name-only report, so nothing changes for an app that never supplies an id.
        pageImpressionObserver?((screen as? NSString) as String? ?? name)
    }

    // MARK: - Foreground ad recovery

    /// Refresh the current page after a real background return, preserving its analytics identity.
    /// An explicit navigation report supersedes the delayed recovery, so ads reload only once.
    internal func observeForegroundRecovery() {
        guard foregroundObserver == nil else { return }
        // Only a real background → foreground round trip counts. `didBecomeActive` alone also fires
        // after Control Centre, a system permission prompt or an incoming call — none of which are a
        // new page view, and all of which would otherwise burn an auction.
        backgroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.didEnterBackground = true
            self?.isAppBackgrounded = true
            // A new foreground visit starts when we come back, and nothing has been reported for it
            // yet. Whether the app reports one itself is a property of THAT visit, not of how long
            // ago the last report happened.
            self?.reportedInThisForegroundVisit = false
            // Drop any pending automatic recovery: backgrounding again inside the scheduling
            // window would otherwise recreate the whole active page while backgrounded.
            self?.cancelPendingForegroundRecovery()
            // Hold every banner's refresh for the duration of the background, and retire whatever
            // auction was in flight. A `DispatchWorkItem` scheduled on the main queue would fire on
            // return regardless, and a response landing meanwhile buys a creative nobody sees.
            AUScreenAdCoordinator.shared.blockForBackground()
        }
        // Clear the auction gate at willEnterForeground, not didBecomeActive. An app that reports
        // its page from `willEnterForeground` runs BEFORE activation: with the gate still closed its
        // recreation was rejected, and the activation that followed then suppressed the automatic
        // re-impression as a duplicate — so the visit got no fresh auction at all and a blanked slot
        // could stay blank.
        willForegroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            // Only the gate opens here. Deferred retries deliberately do NOT run yet: whether an
            // automatic sweep is going to own this recovery is not known until
            // didBecomeActive, and the gap between the two notifications is not bounded. Retrying
            // here meant a long gap let the retry auction first and the recovery auction again.
            self?.isAppBackgrounded = false
        }
        foregroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.isAppBackgrounded = false
            // A pending sweep owns recovery. Otherwise resume blocked work directly, including
            // loads from explicit navigation reported before the foreground gate opened.
            var sweepOwnsRecovery = false
            if self.didEnterBackground {
                self.didEnterBackground = false
                sweepOwnsRecovery = self.scheduleForegroundRecovery()
            }
            if !sweepOwnsRecovery {
                AUScreenAdCoordinator.shared.resumeAfterForeground()
            }
        }
    }

    /// Give explicit navigation a chance to supersede recovery in either callback order.
    /// Returns true only when the delayed sweep owns recovery; otherwise resume blocked work.
    @discardableResult
    private func scheduleForegroundRecovery() -> Bool {
        guard let (screen, name) = AUScreenAdCoordinator.shared.activeScreenAndName else {
            AULogEvent.logDebug("[Audienzz][foregroundRecovery] — no active screen yet, skipping")
            return false
        }
        // Cancelling on an explicit report only covers the order "activation first". An app that
        // reports from `willEnterForeground` reports BEFORE activation, so also check whether this
        // visit has already been reported.
        //
        // Deliberately not an elapsed-time test. Age and ownership are different questions, and
        // conflating them failed both ways: a slow willEnterForeground → didBecomeActive gap made a
        // report from this visit look old enough to ignore (two ad reloads), and a quick
        // background/return made a report from the PREVIOUS visit look recent enough to suppress
        // this one (no ad recovery).
        guard !reportedInThisForegroundVisit else {
            AULogEvent.logDebug(
                "[Audienzz][foregroundRecovery] — app already reported \"\(name)\" this visit, skipping")
            // The report may have run before our foreground observer opened the auction gate.
            // No impression is pending; unblock and recover any load that report could not start.
            return false
        }
        pendingForegroundRecovery?.cancel()
        let recoveryEpoch = AUScreenAdCoordinator.shared.epoch
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingForegroundRecovery = nil
            guard !self.isAppBackgrounded,
                  AUScreenAdCoordinator.shared.epoch == recoveryEpoch else { return }
            AUScreenAdCoordinator.shared.recoverActivePage()
            // Compatibility signal for Flutter/RN remounts, not an analytics page impression.
            self.pageImpressionObserver?((screen as? NSString) as String? ?? name)
        }
        pendingForegroundRecovery = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.foregroundRecoveryDelay, execute: work)
        return true
    }

    /// True while an automatic foreground recovery is scheduled. A banner whose auction the
    /// gate deferred consults this: the recovery recreates every banner on the active page, so it
    /// owns the recovery and a deferred retry must stand down rather than auction as well.
    internal var hasPendingForegroundRecovery: Bool { pendingForegroundRecovery != nil }

    internal func recoverAfterInterstitial() {
        guard !isAppBackgrounded,
              let (screen, name) = AUScreenAdCoordinator.shared.activeScreenAndName else { return }
        reportedInThisForegroundVisit = true
        cancelPendingForegroundRecovery()
        AUScreenAdCoordinator.shared.recoverActivePage()
        pageImpressionObserver?((screen as? NSString) as String? ?? name)
    }

    internal func cancelPendingForegroundRecovery() {
        pendingForegroundRecovery?.cancel()
        pendingForegroundRecovery = nil
    }

    #if DEBUG
    /// Test isolation only: no page report is synthesized, so pre-page behavior remains testable.
    @nonobjc internal func resetLifecycleForTesting() {
        cancelPendingForegroundRecovery()
        let center = NotificationCenter.default
        [foregroundObserver, backgroundObserver, willForegroundObserver].compactMap { $0 }
            .forEach { center.removeObserver($0) }
        foregroundObserver = nil
        backgroundObserver = nil
        willForegroundObserver = nil
        didEnterBackground = false
        isAppBackgrounded = false
        reportedInThisForegroundVisit = false
        pageImpressionObserver = nil
        AUScreenAdCoordinator.shared.resetForTesting()
        observeForegroundRecovery()
    }
    #endif

    /// Delay before an automatic foreground recovery fires, giving the app's own report a
    /// chance to cancel it.
    private static let foregroundRecoveryDelay: TimeInterval = 0.4

    /// True between `didEnterBackground` and the next activation. Read by the ad views' auction
    /// gate, so nothing auctions while the app is backgrounded.
    internal private(set) var isAppBackgrounded = false

    private var didEnterBackground = false
    /// Page lifecycle notification after explicit navigation OR foreground/interstitial ad recovery.
    /// The routing key stays the same during recovery. Despite the legacy name, this is not an
    /// analytics event: Flutter/RN use it to remount views and refresh rendering banners.
    /// Their local view revision may advance without changing page_impression_id or au_page_seq.
    public var pageImpressionObserver: ((String) -> Void)?

    /// Whether the app reported a page impression itself during the current foreground visit.
    /// Reset when the app backgrounds, so each visit is judged on its own.
    private var reportedInThisForegroundVisit = false
    private var pendingForegroundRecovery: DispatchWorkItem?
    private var foregroundObserver: NSObjectProtocol?
    private var backgroundObserver: NSObjectProtocol?
    private var willForegroundObserver: NSObjectProtocol?

    /// Whether Prebid has been given its account id — i.e. whether an auction can carry demand.
    ///
    /// The remote flow `await`s the publisher config before assigning it, so there is a real window
    /// on a cold start where an auction would go out with an empty account id. Prebid answers
    /// `.prebidInvalidAccountId` and the SDK still loads GAM, so the slot fills — but that first
    /// impression, usually the above-the-fold one, carries no header-bidding demand at all.
    internal var isPrebidConfigured: Bool {
        prebidConfiguredOverride ?? prebidConfigured
    }

    private var prebidConfigured = false

    /// Test seam. A unit test never runs the real initialization, so without this every banner test
    /// would sit behind the not-configured gate.
    internal var prebidConfiguredOverride: Bool?

    /// Prebid is configured: let every banner that deferred its first load take it now.
    ///
    /// Resuming through the coordinator's registry rather than a queue of closures means a banner
    /// deallocated while waiting is simply no longer there.
    private func markPrebidConfigured() {
        guard !prebidConfigured else { return }
        prebidConfigured = true
        AUScreenAdCoordinator.shared.resumeAllAfterPrebidConfigured()
    }

    private func setupPrebid(_ companyId: String, appVolume: Float = 0) {
        AUEventsManager.shared.configure(companyId: companyId)
        AUOwnCampaigns.shared.refreshIfStale()
        AUBidResponseCreatives.shared.install()
        Prebid.shared.prebidServerAccountId = prebidServerAccountId
        markPrebidConfigured()
        Prebid.shared.customStatusEndpoint = customStatusEndpoint
        Targeting.shared.omidPartnerName = "Google"
        let v = MobileAds.shared.versionNumber
        Targeting.shared.omidPartnerVersion = "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
        applyGamAppVolume(appVolume)
    }

    private func setupRemotePrebid(
        _ companyId: String,
        prebidServerAccountId: String,
        prebidStatusUrl: String,
        appVolume: Float = 0
    ) {
        AUEventsManager.shared.configure(companyId: companyId)
        AUOwnCampaigns.shared.refreshIfStale()
        AUBidResponseCreatives.shared.install()
        Prebid.shared.prebidServerAccountId = prebidServerAccountId
        markPrebidConfigured()
        Prebid.shared.customStatusEndpoint = prebidStatusUrl
        Targeting.shared.omidPartnerName = "Google"
        let v = MobileAds.shared.versionNumber
        Targeting.shared.omidPartnerVersion = "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
        applyGamAppVolume(appVolume)
    }

    private func applyGamAppVolume(_ volume: Float) {
        let clamped = min(max(volume, 0), 1)
        MobileAds.shared.applicationVolume = clamped
        MobileAds.shared.isApplicationMuted = (clamped == 0)
        AULogEvent.logDebug("GMA app volume set to \(clamped), muted=\(clamped == 0)")
    }

    private func handleInitializationResultStatus(
        status: PrebidInitializationStatus
    ) {
        switch status {
        case .succeeded:
            AULogEvent.logDebug("Audienzz SDK initialized")
        case .failed:
            AULogEvent.logDebug("Audienzz SDK initialization failed")
        case .serverStatusWarning:
            AULogEvent.logDebug("Audienzz SDK server status warning")
        default:
            AULogEvent.logDebug("Audienzz SDK encountered unexpected error")
        }
    }
}

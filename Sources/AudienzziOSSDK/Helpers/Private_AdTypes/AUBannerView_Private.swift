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

import ObjectiveC.runtime
@_spi(PBMInternal) import PrebidMobile
import UIKit
import GoogleMobileAds

private let adTypeString = "BANNER"
private let apiTypeString = "ORIGINAL"

@objc
extension AUBannerView {

    /// Primary lazy-load trigger: fires `prefetchMarginPoints` pt before the view enters the
    /// viewport so the Prebid demand fetch completes by the time the ad is visible.
    override func onEnteredPrefetchZone() {
        // A banner whose page has been released must not load, even if it scrolls into range —
        // its screen is no longer the one the user is on.
        guard screenActive else { return }
        guard isLazyLoad, !isLazyLoaded, let request = gamRequest as? AdManagerRequest else {
            return
        }
        if deferToHostZone() { return }
        #if DEBUG
        AULogEvent.logDebug("[AUBannerView] entered prefetch zone (\(Int(prefetchMarginPoints))pt margin), starting fetchDemand")
        #endif
        isLazyLoaded = fetchRequest(request, reason: .firstLoad)
    }

    /// Safety fallback: fires when the view is exactly on screen.
    /// In normal operation `isLazyLoaded` is already `true` at this point (set by
    /// `onEnteredPrefetchZone`), so this is a no-op. It only triggers a load if the prefetch
    /// zone somehow never fired (e.g. `prefetchMarginPoints = 0` with no scroll event).
    override func detectVisible() {
        guard screenActive else { return }
        guard isLazyLoad, !isLazyLoaded, let request = gamRequest as? AdManagerRequest else {
            return
        }
        if deferToHostZone() { return }
        #if DEBUG
        AULogEvent.logDebug("[AUBannerView] became visible (prefetch zone not reached), starting fetchDemand")
        #endif
        isLazyLoaded = fetchRequest(request, reason: .firstLoad)
    }

    override func onBecameVisible() {
        // ≥20% visible only drives the lazy-load fallback; smart refresh is gated by the
        // stricter eligibility rule via onRefreshBecameEligible()/onRefreshBecameIneligible().
        super.onBecameVisible() // triggers lazy load via detectVisible()
    }

    /// Smart-refresh RESUME. Fires when the ad enters the eligible zone (top edge fully on
    /// screen AND ≤50% off the bottom). Gates refreshes only — the first load happens earlier
    /// via the prefetch / ≥20% path, so this never triggers the initial fetch.
    override func onRefreshBecameEligible() {
        guard smartRefresh else { return }
        clearViewportBlock()
        if returnDwellPending { startReturnDwell() }
    }

    /// Smart-refresh PAUSE. Fires when the ad leaves the eligible zone (top edge clipped by
    /// ≥1pt, or >50% off the bottom).
    override func onRefreshBecameIneligible() {
        cancelReturnDwell()
        guard smartRefresh else { return }
        refreshController.block(.notVisible)
    }

    // MARK: - Refresh on return

    /// The owner saw the slot come back within its return distance. Above 0 the refresh is decided
    /// now; at 0 the slot has to stay refresh-eligible for ``returnDwellSeconds`` first, so a slot
    /// scrolled past is not refreshed.
    @nonobjc func slotReturned() {
        guard returnRefreshMinSeconds != nil else { return }
        // Nothing to refresh (e.g. a page transition moved a slot whose first creative is still
        // on its way): said now, not as `not-eligible` when the dwell is dropped.
        guard showsCreative else {
            logReturnSkip("no-creative")
            return
        }
        if returnRefreshOffscreen {
            refreshOnReturn()
            return
        }
        returnDwellPending = true
        if isViewRefreshEligible { startReturnDwell() }
    }

    private func startReturnDwell() {
        guard returnDwell == nil else { return }
        let dwell = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.returnDwell = nil
            self.refreshVisibilityNow()
            guard self.isViewRefreshEligible, self.returnDwellPending else { return }
            self.returnDwellPending = false
            self.refreshOnReturn()
        }
        returnDwell = dwell
        DispatchQueue.main.asyncAfter(deadline: .now() + returnDwellSeconds, execute: dwell)
    }

    /// The slot left its return distance again. A return still waiting for its dwell (the slot was
    /// never refresh-eligible long enough) is dropped, as on Android.
    @nonobjc func slotLeftReturnDistance() {
        guard returnDwellPending else { return }
        returnDwellPending = false
        cancelReturnDwell()
        logReturnSkip("not-eligible")
    }

    private func logReturnSkip(_ reason: String) {
        AUDiagnostics.log("slot", "returnSkip", [
            ("slot", tracePlacement ?? configId), ("reason", reason),
            ("ageMs", creativeLoadedAt.map { Int((uptime() - $0) * 1000) }),
        ])
    }

    /// Becoming ineligible before the dwell ends cancels it; the return stays pending while the slot
    /// is within the return distance, so the dwell starts over once it is eligible again.
    func cancelReturnDwell() {
        returnDwell?.cancel()
        returnDwell = nil
    }

    /// Starts a `.returnRefresh` auction if the slot shows a creative at least
    /// ``returnRefreshMinSeconds`` old and nothing else owns the slot right now. The creative stays
    /// on screen until its replacement arrives (no blanking); the new auction restarts the periodic
    /// interval. Returns whether an auction started.
    @nonobjc @discardableResult
    func refreshOnReturn() -> Bool {
        guard let minSeconds = returnRefreshMinSeconds else { return false }
        let ageMs = creativeLoadedAt.map { Int((uptime() - $0) * 1000) }
        let label = tracePlacement ?? configId
        func skip(_ reason: String) -> Bool {
            logReturnSkip(reason)
            return false
        }
        guard let request = gamRequest as? AdManagerRequest, !refreshController.isDestroyed else {
            return skip("not-loaded")
        }
        // Only a filled slot: a slot whose loads failed keeps its own retry and refresh behaviour.
        guard showsCreative, let ageMs else { return skip("no-creative") }
        guard screenActive else { return skip("page-inactive") }
        guard !holdPending else { return skip("hold") }
        guard googleLoad == nil, !refreshController.hasRequestInFlight else { return skip("inflight") }
        guard Double(ageMs) >= minSeconds * 1000 else { return skip("young") }
        // Checked before retiring anything: a refused auction must not cost the slot its periodic
        // refresh clock.
        guard canStartAuction(.returnRefresh) else { return skip("blocked") }
        AUDiagnostics.log("slot", "returnRefresh", [("slot", label), ("ageMs", ageMs)])
        // A pending periodic refresh or retry is retired: this auction replaces it.
        retireCurrentAuction()
        return fetchRequest(request, reason: .returnRefresh)
    }

    // MARK: - Public slot hooks (Flutter / external callers)

    /// This banner replaces one the host cleared in the same slot (`clearDistanceDp`): its first
    /// auction is reported as a reload (`is_refresh=true`, `slot_reload=1`). Give it the previous
    /// banner's ``requestContext`` too, so `au_slot` and `hb_refresh_count` continue. Call before
    /// `createAd`.
    ///
    /// For view layers that clear slots themselves (the Flutter plugin); `AURemoteConfigBannerView`
    /// does this on its own. Mirrors Android's `AudienzzAdViewHandler.markContinuesSlot()`.
    public func markContinuesSlot() {
        continuesSlot = true
    }

    /// The host saw the slot come back within its return distance: start a refresh now if the slot
    /// shows a creative at least `minSeconds` old. The host has decided the slot is back, so the
    /// refresh may start off screen, as with a return distance above 0; a host that wants the slot
    /// on screen first (return distance 0) waits for that itself. Nothing starts for a slot without
    /// a creative, on an inactive page, during a hold or while a request is in flight. Returns
    /// whether an auction started.
    ///
    /// For view layers that measure distance themselves (the Flutter plugin). Mirrors Android's
    /// `AudienzzAdViewHandler.refreshOnReturn(minAgeMillis)`.
    @discardableResult
    public func refreshOnReturn(minSeconds: TimeInterval) -> Bool {
        returnRefreshMinSeconds = minSeconds
        returnRefreshOffscreen = true
        return refreshOnReturn()
    }

    // MARK: - Public smart-refresh API (Flutter / external callers)

    /// Viewport resume, for view layers that do their own visibility detection (Flutter, React
    /// Native) and cannot rely on the `UIScrollView` KVO in ``VisibleView``.
    ///
    /// Clears **only** the visibility reason. A publisher pause or a released page is a separate,
    /// durable reason and stays in force, so scrolling a released banner back into view cannot
    /// revive it. ``AURefreshController`` resumes the remaining eligible interval, preserving time
    /// earned before the pause and excluding time spent hidden.
    ///
    /// Mirrors Android's `AudienzzAdViewHandler.resumeSmartRefresh()`.
    public func resumeSmartRefresh() {
        refreshController.unblock(.hostReportedHidden, schedule: false)
        viewabilityTracker?.refreshVisibility()
        resumeEligibleWork()
    }

    /// Viewport pause: this banner is off screen, so a refresh into it would be an impression-less
    /// request. Mirrors Android's `AudienzzAdViewHandler.pauseSmartRefresh()`.
    public func pauseSmartRefresh() {
        refreshController.block(.hostReportedHidden)
        viewabilityTracker?.refreshVisibility()
    }

    /// Shared by the viewport gate and its external equivalent.
    private func clearViewportBlock() {
        refreshController.unblock(.notVisible, schedule: false)
        resumeEligibleWork()
    }

    /// Give a never-loaded banner its first load back, honouring the lazy settings. A lazy banner
    /// only loads if it is actually on screen now; otherwise its trigger is simply re-armed.
    func rearmInitialLoad() {
        guard lastRefreshTime == nil, !refreshController.hasRequestInFlight,
              let request = gamRequest as? AdManagerRequest else { return }
        if isLazyLoad && scrollAwareActive {
            isLazyLoaded = false
            if hostMotionReported {
                // The host owns "is this slot near the viewport"; native geometry cannot see its
                // scroll.
                if hostInZone {
                    isLazyLoaded = fetchRequest(request, reason: .firstLoad)
                } else {
                    pendingLoadReason = .firstLoad
                }
            } else {
                // Re-arm the prefetch trigger itself, not just the ≥20%-visible fallback: a load held
                // during a fling or dropped before GAM has already spent the one-shot trigger.
                rearmPrefetchZone()
            }
        } else if isLazyLoad {
            isLazyLoaded = false
            loadIfAlreadyVisible()
        } else {
            fetchRequest(request, reason: .firstLoad)
        }
    }

    // MARK: - Scroll-aware loading

    /// Scroll-aware loading for hosts whose scroll native geometry cannot see — the Flutter and
    /// React Native bridges, where the platform view is moved by the framework.
    ///
    /// `hold`: the reader is scrolling past the slot too fast for it to become viewable.
    /// `inZone`: the slot is within its prefetch distance of the viewport.
    ///
    /// The first call hands both decisions to the host for good and stops the native tracker. No-op
    /// unless ``scrollAwareLoading`` is on and the banner is lazy. Mirrors Android's
    /// `AudienzzAdViewHandler.setHostMotionState`.
    @objc(setHostMotionStateWithHold:inZone:)
    public func setHostMotionState(hold: Bool, inZone: Bool) {
        guard scrollAwareActive, !refreshController.isDestroyed else { return }
        if !hostMotionReported {
            hostMotionReported = true
            scrollMotionTracker?.cancel()
            scrollMotionTracker = nil
        }
        let enteredZone = inZone && !hostInZone
        hostInZone = inZone
        if hold != isMotionHeld {
            onMotionHoldChanged(hold: hold, speed: nil, holdSpeed: nil)
        } else if enteredZone && !hold {
            // Coming into range is what a deferred first load or replacement is waiting for.
            resumeEligibleWork()
        }
    }

    @nonobjc private var isMotionHeld: Bool { refreshController.blockReasons.contains(.fastScroll) }

    @nonobjc func onMotionHoldChanged(hold: Bool, speed: CGFloat?, holdSpeed: CGFloat?) {
        guard !refreshController.isDestroyed else { return }
        if hold {
            AUDiagnostics.log("load", "hold", [
                ("config", configId),
                ("v", speed.map { Int($0) }),
                ("vHold", holdSpeed.map { Int($0) }),
            ])
            refreshController.block(.fastScroll)
        } else {
            let why: String
            if let speed { why = speed == 0 ? "idle" : "slow" } else { why = "host" }
            AUDiagnostics.log("load", "release", [("config", configId), ("reason", why)])
            refreshController.unblock(.fastScroll, schedule: false)
            // Re-evaluate: a deferred first load re-arms its trigger (which fires at once if the
            // slot is in range), a deferred replacement runs if it is now eligible.
            resumeEligibleWork()
        }
    }

    /// A host that can see the scroll says the slot is out of range: record the first load as owed
    /// instead of starting it from a native trigger. Returns true when the load was deferred.
    @nonobjc private func deferToHostZone() -> Bool {
        guard scrollAwareActive, hostMotionReported, !hostInZone else { return false }
        pendingLoadReason = .firstLoad
        return true
    }

    /// True when the slot is out of reach for a request: outside its prefetch zone and not about to
    /// come to rest on screen. Only meaningful while ``scrollAwareActive``.
    @nonobjc func isOutOfReach() -> Bool {
        if hostMotionReported { return !hostInZone }
        guard window != nil, superview != nil else { return true }
        if isWithinPrefetchZoneNow() { return false }
        return !(scrollMotionTracker?.isOnScreenAtRest ?? false)
    }

    /// Prebid answered, but the slot has left its prefetch zone. Skip GAM: a response served into a
    /// slot nobody will see is counted as served and never as rendered. The request is owed again,
    /// so the slot loads afresh when it comes back.
    @nonobjc private func dropBeforeGoogle(_ reason: AURefreshRequestReason) {
        AULogEvent.logDebug("[AUBannerView] \(configId) — slot left the prefetch zone, dropping \(reason.rawValue) before GAM")
        AUDiagnostics.log("load", "drop", [
            ("config", configId),
            ("stage", "preGam"),
            ("reason", reason.rawValue),
            ("auction", currentAuctionId),
        ])
        // Clears the in-flight request without counting it as a load; nothing was delivered.
        refreshController.invalidatePending()
        // A superseded first delivery stays a first delivery (see retireCurrentAuction).
        if lastRefreshTime == nil { isInitialAutorefresh = true }
        // Owed again. A blanked slot stays blank: its replacement is still coming.
        pendingLoadReason = reason
        if reason == .firstLoad { rearmInitialLoad() }
    }

    // MARK: - Page transitions

    /// Retire the outstanding auction and any scheduled work, WITHOUT recording a block reason.
    ///
    /// Whether refresh is allowed afterwards is the caller's decision: a page release blocks
    /// `.pageInactive`, backgrounding blocks `.appBackground`, and a page activation blocks nothing.
    /// Routing this through `pauseSmartRefresh()` — as an earlier revision did — left the banner
    /// blocked on a visibility reason that nothing would ever clear.
    private func retireCurrentAuction() {
        // Retiring an initial delivery before Google's accepted terminal callback must not
        // classify its replacement as a refresh. Completed loads retain their retry semantics.
        // A slot continued after a clear stays a reload: its slot has loaded before.
        if lastRefreshTime == nil, !continuesSlot { isInitialAutorefresh = true }
        // Bump first so an auction already in flight is recognised as stale by its completion.
        auctionGeneration += 1
        refreshController.invalidatePending()
        pendingLoadReason = nil
        // A cancelled replacement will never reach the Google callback that reveals its blank, so
        // without this the slot sits empty with nothing on the way to refill it. A caller that is
        // retiring in order to replace — a page release, a page activation — blanks again straight
        // after. Mirrors Android's retireCurrentAuction().
        restoreFromBlankIfNeeded()
    }

    /// Page release: the ad's screen is no longer the active page, so stop everything. The slot is
    /// left dormant — no auctions, no GAM loads — until its page comes back and `recreateForPage()`
    /// runs. `screenActive` (set by the coordinator) and the `.pageInactive` block are what keep the
    /// viewport gate from resuming it in the meantime.
    func releaseForPage() {
        // A return noticed before leaving does not carry over to the next visit.
        returnDwellPending = false
        cancelReturnDwell()
        if keepsAdAcrossPages && showsCreative {
            holdForPage()
            return
        }
        viewabilityTracker?.stop()
        viewabilityTracker = nil
        // Leaving the screen closes the auction: a later return must not report it as seen.
        stopPlacementVisibility()
        creativePageGeneration += 1
        refreshController.block(.pageInactive)
        retireCurrentAuction()
        // The creative is retired here, so blank it here too. Blanking only once the replacement
        // auction starts meant the outgoing creative was still on screen when the page came back —
        // the user saw the *previous* ad, then a blank, then the new one. Clearing it on the way out
        // means the slot is already empty on the way in.
        blankForReloadIfNeeded()
    }

    /// `keepsAdAcrossPages`: the page went away. Pause, keep the creative.
    ///
    /// The viewability and `placementVisible` watchers stay installed: `countsExposure` is false
    /// while `screenActive` is (the coordinator clears it before calling) and while the hold is
    /// pending, so nothing is counted while the page is away, and a creative not yet seen is still
    /// counted once its page returns and it is on screen. Restarting them would report the same
    /// creative twice. Its impression is recorded when Google records it (`keptOnInactivePage`).
    private func holdForPage() {
        AULogEvent.logDebug("[AUBannerView] \(configId) — page inactive, holding the ad")
        // Blocking alone pauses the refresh clock and keeps the eligible time already earned, so
        // the return resumes the remaining interval.
        refreshController.block(.pageInactive)
        if googleLoad != nil {
            // Google is already loading a creative into this view, and that cannot be cancelled:
            // retiring it would let its creative replace the displayed one while its completion,
            // impression and placementVisible were dropped. Let it complete as part of the visit that
            // started it (the coordinator cleared `screenActive`, which completion requires), then
            // hold — see `applyPendingHold()`.
            screenActive = true
            holdPending = true
            // Exposure stops now (`countsExposure`), not when the load completes.
            refreshKeptTrackers()
            return
        }
        retireAuctionKeepingClock()
        refreshKeptTrackers()
    }

    /// Applies a page hold deferred while a Google load was in flight (see `holdForPage()`).
    func applyPendingHold() {
        guard holdPending else { return }
        holdPending = false
        screenActive = false
        refreshKeptTrackers()
    }

    /// Retires an auction still at the Prebid stage, keeping the displayed creative (nothing is
    /// blanked). Retiring clears the refresh clock, which would leave a kept ad with nothing to
    /// measure its next refresh from, so the interval restarts from now. With nothing in flight
    /// there is nothing to retire, and the clock keeps the eligible time already earned.
    private func retireAuctionKeepingClock() {
        guard refreshController.hasRequestInFlight else { return }
        retireCurrentAuction()
        refreshController.noteLoadedNow()
    }

    /// Ends any exposure in progress now, rather than on the trackers' next layout or poll.
    private func refreshKeptTrackers() {
        viewabilityTracker?.refreshVisibility()
        placementTracker?.refreshVisibility()
    }

    /// `keepsAdAcrossPages`: the page is back. Resume the remaining refresh interval, no auction.
    private func resumeKeptAdForPage() {
        holdPending = false
        AULogEvent.logDebug("[AUBannerView] \(configId) — page active, keeping the ad")
        refreshController.unblock(.pageInactive, schedule: false)
        if !Audienzz.shared.isAppBackgrounded {
            refreshController.unblock(.appBackground, schedule: false)
        }
        refreshVisibilityNow()
        resumeEligibleWork()
    }

    /// Page (re)activation: this ad's screen is the incoming page, so serve a fresh creative.
    /// Unlike a viewport resume (remaining eligible time), this always forces a new auction when the ad has
    /// loaded before — that is the "new page impression → fresh ad" semantics, and it's what makes a
    /// back-navigation or a return from the background show a current creative rather than a stale
    /// one. A never-loaded banner is left for its normal lazy/prefetch first load.
    func recreateForPage() {
        if keepsAdAcrossPages && showsCreative {
            resumeKeptAdForPage()
            return
        }
        viewabilityTracker?.stop()
        viewabilityTracker = nil
        // A hard transition supersedes the outgoing auction even when the SAME page is re-reported,
        // so a response from the previous visit can't load a creative or overwrite this visit's
        // auction analytics.
        retireCurrentAuction()
        // A live page is not an inactive one, and returning to the foreground is what this
        // transition represents. The viewport and publisher reasons are deliberately untouched: a
        // page impression does not make an off-screen banner visible, nor undo a publisher pause.
        refreshController.unblock(.pageInactive, schedule: false)
        if !Audienzz.shared.isAppBackgrounded {
            refreshController.unblock(.appBackground, schedule: false)
        }
        // A hold recorded from a verdict that has since stopped being true must not outlive the
        // transition: the automatic foreground sweep owns recovery and returns early from
        // `resumeAfterForeground`, so this is the only path left that can release it. Recomputing
        // rather than unblocking directly is what keeps the cached verdict and the hold in step —
        // and it can only ever clear `.notVisible`, never a host-reported pause the SDK cannot
        // see behind.
        refreshVisibilityNow()
        guard let request = gamRequest as? AdManagerRequest else { return }
        guard lastRefreshTime != nil else {
            // Never loaded: this banner's first load was deferred because its page wasn't active
            // (or its lazy trigger was consumed while released). Activation is its only remaining
            // chance — without this the slot stays blank forever.
            AULogEvent.logDebug("[AUBannerView] \(configId) — activating a never-loaded banner, starting first load")
            rearmInitialLoad()
            return
        }
        // Usually already blank from `releaseForPage`; this covers a page re-reported without an
        // intervening release.
        blankForReloadIfNeeded()
        fetchRequest(request, reason: .pageImpression)
    }

    /// Force a fresh auction now, ignoring the remaining eligible interval of the viewport resume.
    ///
    /// Public entry point for a manual reload — e.g. the React Native / Flutter bridges reloading a
    /// banner when its screen (route/tab) becomes active again, or a publisher triggering a refresh
    /// on demand. Unlike `recreateForPage()` (driven by the page coordinator), this
    /// works for any banner that has completed its initial setup. No-op before the first `createAd`.
    public func reloadAd() {
        // Never re-auction a banner the page sweep has released — the bridges broadcast reloads,
        // and without this a released banner on a kept-mounted route would come back to life.
        guard screenActive else { return }
        // Nor one whose page is leaving: the Google load still in flight completes for the visit
        // that started it, then the hold applies. A reload now would retire that load while its
        // creative still replaced the displayed one.
        guard !holdPending else { return }
        guard let request = gamRequest as? AdManagerRequest else { return }
        // This reload owns the replacement, so a pending periodic refresh or retry is retired rather
        // than allowed to issue a second one for the same transition.
        retireCurrentAuction()
        blankForReloadIfNeeded()
        fetchRequest(request, reason: .pageImpression)
    }

    /// Hide the current creative while its replacement is on the way, keeping the slot's size (the
    /// container view keeps its frame).
    ///
    /// Hides the GAM view *inside* the container rather than the container itself: the visibility
    /// gate measures this view's own `isHidden`/`alpha` and geometry, so blanking the container
    /// would make the slot ineligible for the very auction that is meant to refill it.
    func blankForReloadIfNeeded() {
        guard Audienzz.shared.blankOnScreenReload, !blankedForReload else { return }
        guard let gamView = eventHandler?.gamView, !gamView.isHidden else { return }
        viewabilityTracker?.stop()
        viewabilityTracker = nil
        gamView.isHidden = true
        blankedForReload = true
        AUDiagnostics.log("slot", "blank", [("config", configId)])
    }

    /// Reveal a creative hidden by `blankForReloadIfNeeded`. No-op unless this slot blanked itself.
    func restoreFromBlankIfNeeded() {
        guard blankedForReload else { return }
        blankedForReload = false
        eventHandler?.gamView?.isHidden = false
        AUDiagnostics.log("slot", "reveal", [("config", configId)])
    }

    // MARK: - App lifecycle

    /// The app went to the background. A main-run-loop timer cannot fire while backgrounded, but an
    /// auction already in flight still delivers, and a request issued in the last moments before
    /// backgrounding produces a creative nobody can see.
    func blockForBackground() {
        refreshController.block(.appBackground)
        if keepsAdAcrossPages && showsCreative {
            // A kept ad comes back to the same creative, so its refresh clock must survive the
            // background: retiring unconditionally cleared it and refresh never resumed. Only an
            // auction still at the Prebid stage is retired; a Google load in flight completes.
            if googleLoad == nil { retireAuctionKeepingClock() }
            refreshKeptTrackers()
            return
        }
        retireCurrentAuction()
    }

    /// The app came back to the foreground with no page impression to own the recovery.
    ///
    /// A page-scoped app gets a foreground recovery sweep instead, and that sweep recreates
    /// every banner on the active page — doing both is how a single return used to produce two
    /// auctions. An app that never calls `pageImpression` has no such transition, so this restores
    /// its refresh directly; otherwise backgrounding once would silently kill refresh for the rest
    /// of the process.
    func resumeAfterForeground() {
        guard !Audienzz.shared.hasPendingForegroundRecovery else { return }
        // Re-sync the cached verdict here as well as at request time. If the request-time gate held
        // a refresh because of a signal nothing observed, the block is cleared by whichever
        // recovery event comes next rather than waiting for a visibility event that may not exist.
        refreshVisibilityNow()
        refreshController.unblock(.appBackground, schedule: false)
        resumeEligibleWork()
    }

    /// Attach state. A detached view cannot render, so a refresh into it would be an
    /// impression-less request; re-attaching clears only this reason.
    func onAttachedToWindow() {
        refreshVisibilityNow()
        refreshController.unblock(.detached, schedule: false)
        resumeEligibleWork()
    }

    func onDetachedFromWindow() {
        refreshController.block(.detached)
    }

    /// The one place an auction can start. Every entry point — first load, prefetch, viewport
    /// resume, page activation, manual reload, periodic refresh — funnels through `fetchRequest`, so
    /// this is the single gate deciding whether auctioning is legitimate right now. Guarding the
    /// call sites individually is what let earlier revisions leak an auction through whichever path
    /// was missed.
    @nonobjc func canStartAuction(_ reason: AURefreshRequestReason = .firstLoad) -> Bool {
        guard !refreshController.isDestroyed, screenActive, !Audienzz.shared.isAppBackgrounded,
              !Audienzz.shared.hasPendingForegroundRecovery else { return false }
        // Prebid gets its account id only once the publisher config has been fetched, and the
        // remote flow awaits that. An above-the-fold banner fires its first load immediately, so it
        // routinely wins that race — and Prebid then answers `.prebidInvalidAccountId` while the
        // SDK goes on to load GAM, filling the slot with no header-bidding demand behind it. The
        // ad is not lost (unlike Android, where Prebid never calls back at all), but the most
        // valuable impression of the session is. Deferring records the pending reason; configuring
        // Prebid resumes it.
        guard Audienzz.shared.isPrebidConfigured else {
            AULogEvent.logDebug(
                "[AUBannerView] \(configId) — Prebid not configured yet, deferring \(reason.rawValue)")
            return false
        }
        // Scroll-aware loading: never start an auction for a slot outside its prefetch zone. The
        // `.fastScroll` hold itself is a block reason below, deliberately not exempt for a first load.
        if scrollAwareActive, isOutOfReach() {
            AULogEvent.logDebug("[AUBannerView] \(configId) — out of the prefetch zone, deferring \(reason.rawValue)")
            return false
        }
        // Prefetch may precede attachment and periodic-refresh visibility. Other gates still apply.
        return !refreshController.blockReasons.contains {
            // A first load may prefetch before the ad is visible or attached. The host-reported
            // reason is exempt on the same terms as the native one: they are two ways of saying
            // the same thing, and splitting them must not quietly change when a Flutter or React
            // Native banner takes its first load.
            // A return refresh with a return distance above 0 starts where the slot came back,
            // which is off screen by design, on the same terms.
            let mayStartOffscreen = reason == .firstLoad || (reason == .returnRefresh && returnRefreshOffscreen)
            return !mayStartOffscreen
                || ($0 != .detached && $0 != .notVisible && $0 != .hostReportedHidden)
        }
    }

    func setInterstitialCovered(_ covered: Bool) {
        if covered {
            refreshController.block(.interstitial)
            viewabilityTracker?.refreshVisibility()
        } else {
            refreshController.unblock(.interstitial, schedule: false)
            viewabilityTracker?.refreshVisibility()
            resumeEligibleWork()
        }
    }

    func resumeEligibleWork() {
        guard !refreshController.isDestroyed, screenActive else { return }
        if pendingLoadReason == .firstLoad || lastRefreshTime == nil {
            rearmInitialLoad()
        } else if let reason = pendingLoadReason, let request = gamRequest as? AdManagerRequest {
            fetchRequest(request, reason: reason)
        } else {
            refreshController.scheduleNext()
        }
    }

    /// Serialize Google loads until a terminal callback or watchdog expiry. Google callbacks have
    /// no request ID: after an expiry, a very late result cannot be distinguished from a newer one.
    /// Unsolicited terminal events belong to the view and must still reach its publisher.
    @nonobjc @discardableResult
    func completeGoogleLoad(received: Bool, retryableFailure: Bool) -> Bool {
        guard let load = googleLoad else {
            // A late result after the watchdog released the wait. When it is accepted, the creative
            // is on screen: without this a kept slot was reloaded on return while the bridge, told
            // a creative arrived, skipped rebuilding its view.
            if received && acceptsGoogleEvents {
                showsCreative = true
                creativeLoadedAt = uptime()
            }
            return acceptsGoogleEvents
        }
        googleLoadTimeout?.cancel()
        googleLoadTimeout = nil
        googleLoad = nil
        let current = load.auction == auctionGeneration && screenActive && !refreshController.isDestroyed
        if current {
            // Only a creative Google actually returned becomes the one on screen. A failed
            // replacement leaves the previous creative displayed, so promoting on every terminal
            // callback attributed that creative's impression to a delivery that never loaded.
            if received {
                renderedDeliveryId = pendingDeliveryId
                showsCreative = true
                creativeLoadedAt = uptime()
            }
            lastRefreshTime = Date()
            refreshController.onRequestCompleted(generationAtRequest: load.refresh, success: !retryableFailure)
        } else {
            resumeEligibleWork()
        }
        schedulePendingHold()
        return current
    }

    /// A deferred page hold applies once the caller has finished handling the completed load (its
    /// commit, impression bookkeeping and `placementVisible` tracker run in the same callback).
    private func schedulePendingHold() {
        guard holdPending else { return }
        DispatchQueue.main.async { [weak self] in self?.applyPendingHold() }
    }

    @nonobjc func watchGoogleLoad(_ load: GoogleLoad) {
        googleLoadTimeout?.cancel()
        let timeout = DispatchWorkItem { [weak self] in
            guard let self, !self.refreshController.isDestroyed,
                  self.googleLoad?.auction == load.auction else { return }
            self.googleLoad = nil
            self.googleLoadTimeout = nil
            AULogEvent.logWarn("[AUBannerView] Google load timed out; releasing the wait for \(self.configId)")
            // Missing completion is not a classified network failure: use the configured cadence,
            // not fast retries. A page replacement already waiting for this load can proceed.
            if load.auction == self.auctionGeneration {
                self.lastRefreshTime = Date()
                self.refreshController.onRequestCompleted(generationAtRequest: load.refresh, success: true)
                self.restoreFromBlankIfNeeded()
            } else { self.resumeEligibleWork() }
            self.schedulePendingHold()
        }
        googleLoadTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + googleLoadTimeoutSeconds, execute: timeout)
    }

    /// The base-class entry point. Everything that knows why it is loading calls
    /// `fetchRequest(_:reason:)` instead; this exists for the `AUAdView` override contract and for
    /// the non-lazy first load in `createAd`.
    override func fetchRequest(_ gamRequest: AdManagerRequest) {
        fetchRequest(gamRequest, reason: initialLoadRequested ? .periodicRefresh : .firstLoad)
    }

    /// Starts one auction, if the gate admits it.
    ///
    /// The `reason` is what ties the request into ``AURefreshController``'s lifecycle: it records
    /// the request, hands back the generation to check on completion, and — depending on how the
    /// request ends — schedules the next interval or a bounded retry. Nothing else in the SDK
    /// schedules a request.
    @nonobjc @discardableResult
    func fetchRequest(_ gamRequest: AdManagerRequest, reason: AURefreshRequestReason) -> Bool {
        guard canStartAuction(reason), googleLoad == nil else {
            if reason == .firstLoad || reason == .pageImpression { pendingLoadReason = reason }
            // Reveal only when nothing is owed. A deferral is not a cancellation: a slot below the
            // fold returning to a page is refused here (.notVisible) but keeps a pending reason, and
            // its replacement runs the moment it is scrolled into view. Revealing because the
            // auction could not start *yet* is what put the previous visit's creative back on screen
            // in every off-screen slot.
            if pendingLoadReason == nil { restoreFromBlankIfNeeded() }
            return false
        }
        guard !refreshController.hasRequestInFlight else {
            // The in-flight request reveals on its own completion; revealing now would flash the
            // outgoing creative in the middle of its own replacement.
            return false
        }
        pendingLoadReason = nil
        // Every new auction supersedes the previous one.
        auctionGeneration += 1
        pendingDeliveryId = "\(traceSlotId)-\(auctionGeneration)"
        AUAdTrace.log(placement: tracePlacement ?? configId, delivery: pendingDeliveryId,
                      event: .loadAccepted, reason: reason.rawValue, visible: isViewRefreshEligible)
        let refreshGeneration = refreshController.onRequestStarted(reason)
        initialLoadRequested = true
        // A fresh copy per auction: the publisher's request, current global targeting, this ad's
        // own key-values, then ours.
        let gamRequest = requestContext.nextRequest(
            from: AUAuctionTargeting.request(from: gamRequest, slot: slotTargeting))
        // Re-read the PPID on every auction rather than trusting the one stamped at createAd.
        // A banner refreshes for the lifetime of its screen, so a publisher PPID set after the ad
        // was built, a 12-month rotation, or consent arriving late would otherwise never reach the
        // request. Mirrors Android's AudienzzAdViewHandler.buildRequest().
        gamRequest.publisherProvidedID = PPIDManager.shared.getPPID()

        // A new auction closes the previous one's placementVisible window.
        stopPlacementVisibility()
        // Mint the auction id up front so bidRequest and every later event of this auction share it.
        currentAuctionId = AUUniqHelper.makeUniqID()
        currentAnalyticsPage = AUEventsManager.shared.capturePageContext()
        requestSlotReload = emittedSlotReload
        let requestStartMs = Int64(Date().timeIntervalSince1970 * 1000)
        let generationAtRequest = auctionGeneration
        if !headerBiddingEnabled {
            // GAM-only: nothing to ask Prebid, so nothing to report about a bid. Clear the previous
            // auction's winner so render events cannot inherit a bidder this auction never had.
            lastPrebidCreativeSize = nil
            prebidLineItemWon = false
            prebidWinningBidder = nil
            lastRenderEconomics = nil
            AULogEvent.logDebug("[AUBannerView] \(configId) — header bidding off, GAM-only")
            if smartRefresh, !isViewRefreshEligible { refreshController.block(.notVisible) }
            isInitialAutorefresh = false
            // Counted here because makeResultEvents, which counts a header-bid load, never runs.
            slotReloadCount += 1
            // Handed over on the next turn of the main loop, as a Prebid completion is. Doing it
            // synchronously ran `onLoadRequest` inside `createAd`, before a caller that installs it
            // afterwards had done so (the remote-config owner, and bridges): Google was never
            // asked, and the SDK waited on a response that could not come. Guarded like a Prebid
            // completion against the page or auction having moved on meanwhile.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.adUnit != nil,
                      generationAtRequest == self.auctionGeneration, self.screenActive else { return }
                self.startGoogleLoad(gamRequest, auction: generationAtRequest, refresh: refreshGeneration,
                                     reason: reason)
            }
            return true
        }
        makeRequestEvent()
        AUAuctionTargeting.prepareDemand(adUnit, slot: slotTargeting)
        let prebidGuard = AUAuctionTargeting.PrebidGuard(gamRequest)
        var responseDelivered = false
        demand(adUnit, gamRequest) { [weak self] resultCode in
            guard !responseDelivered else { return }
            responseDelivered = true
            guard let self = self else { return }
            guard self.adUnit != nil else { return }
            // Stale-response guard: the page was released (or re-activated) while this auction was
            // in flight, so its creative belongs to a screen the user has left. Dropping it here is
            // what stops `onLoadRequest` from loading GAM into a released slot.
            guard generationAtRequest == self.auctionGeneration, self.screenActive else {
                // Drop only. There is ONE dispatcher per ad unit, so stopping it here would kill
                // the refresh belonging to the replacement auction that superseded this one.
                AULogEvent.logDebug(
                    "[AUBannerView] dropping superseded response (gen \(generationAtRequest) vs \(self.auctionGeneration), screenActive=\(self.screenActive))")
                return
            }
            let timeToRespond = Int64(Date().timeIntervalSince1970 * 1000) - requestStartMs
            // Prebid removed every `hb_` key before it bid — the publisher's and hb_refresh_count too.
            prebidGuard.restore(into: gamRequest)

            // A prefetch-zone first load completes before the ad is on screen, so the banner is
            // not refresh-eligible yet. Record that as a block reason rather than a stopped timer:
            // the controller then simply never schedules, and `onRefreshBecameEligible` clears it
            // once the ad's top is fully on screen with ≥50% visible.
            if self.smartRefresh, !self.isViewRefreshEligible {
                self.refreshController.block(.notVisible)
            }

            AULogEvent.logDebug(
                "Audienz demand fetch for GAM \(resultCode.name())"
            )

            // Prebid targeting keywords are synchronously available on the GAM request after
            // fetchDemand. They arrive as [AnyHashable: Any]; a value can be a plain String or a
            // single-element Array depending on GAM SDK version — both handled by `keyword(_:)`.
            let rawTargeting = gamRequest.customTargeting as? [AnyHashable: Any] ?? [:]
            let hbSize = AUBannerView.keyword("hb_size", in: rawTargeting)
            let hbBidder = AUBannerView.keyword("hb_bidder", in: rawTargeting)
            let hbPb = AUBannerView.keyword("hb_pb", in: rawTargeting)
            let hbFormat = AUBannerView.keyword("hb_format", in: rawTargeting)
            // Fork-free economics come from the targeting keywords: hb_adid (ad id) and any
            // bidder-specific `*creative_id` key (crid isn't a standard keyword).
            let hbAdid = AUBannerView.keyword("hb_adid", in: rawTargeting)
            let creativeId = AUBannerView.creativeIdKeyword(in: rawTargeting)

            if let str = hbSize {
                self.lastPrebidCreativeSize = AUAdViewUtils.stringToCGSize(str)
            } else {
                self.lastPrebidCreativeSize = nil
            }

            self.prebidLineItemWon = false
            self.prebidWinningBidder = nil
            self.makeResultEvents(
                resultCode: resultCode,
                timeToRespond: timeToRespond,
                hbBidder: hbBidder,
                priceBucket: hbPb,
                hbSize: hbSize,
                hbFormat: hbFormat,
                adId: hbAdid,
                creativeId: creativeId
            )
            self.isInitialAutorefresh = false
            // An own campaign (publisher self-booking, any price) gets au_mediationExcl=1 so GAM can serve it
            // above AdX and the GAM floors. A Xandr win waits for its creative id (normally
            // milliseconds, at most AUOwnCampaigns.lookupTimeout); every other auction continues
            // synchronously.
            AUOwnCampaigns.shared.resolve(targeting: rawTargeting) { [weak self] ownCampaign in
                guard let self, self.adUnit != nil,
                      generationAtRequest == self.auctionGeneration, self.screenActive else { return }
                self.startGoogleLoad(gamRequest, auction: generationAtRequest, refresh: refreshGeneration,
                                     reason: reason, ownCampaign: ownCampaign)
            }
        }
        return true
    }

    /// Hands the request to GAM. Shared by the Prebid completion and the GAM-only path, so both
    /// arm the same load watchdog and tie Google's callbacks to the same auction and page.
    @nonobjc private func startGoogleLoad(_ gamRequest: AdManagerRequest, auction: Int, refresh: Int,
                                          reason: AURefreshRequestReason, ownCampaign: Bool = false) {
        // The last moment a request can still be abandoned: once GAM is asked, its response is
        // counted whatever happens to the slot.
        if scrollAwareActive, isOutOfReach() {
            dropBeforeGoogle(reason)
            return
        }
        AUOwnCampaigns.apply(ownCampaign, to: gamRequest)
        let load = GoogleLoad(auction: auction, refresh: refresh)
        googleLoad = load
        googleEventPageGeneration = creativePageGeneration
        renderAuctionId = currentAuctionId
        eventHandler?.ensureListeners()
        eventHandler?.beginGoogleLoad(prebidSize: prebidSizeToResizeTo)
        watchGoogleLoad(load)
        onLoadRequest?(gamRequest)
    }



    /// The winning bid's `hb_size` the next Google load may be resized to, or nil. Only a real
    /// Prebid win can render a Prebid creative; `prebidWinningBidder` is set for one. Never for a
    /// fluid slot (`fillsWidthWithAdSubview`): its GAM view stays full width and takes only the
    /// height, reported outside the sizer, so a size held for the Prebid creative would never be
    /// released and a fluid creative's height would be lost.
    @nonobjc var prebidSizeToResizeTo: CGSize? {
        resizeToPrebidCreative && !fillsWidthWithAdSubview && prebidWinningBidder != nil
            ? lastPrebidCreativeSize : nil
    }

    /// Reads a Prebid targeting keyword that may be a String or a single-element [String].
    static func keyword(_ key: String, in targeting: [AnyHashable: Any]) -> String? {
        if let str = targeting[key] as? String { return str }
        if let arr = targeting[key] as? [String] { return arr.first }
        return nil
    }

    /// Best-effort creative id from targeting. Stock Prebid has no standard `crid` keyword, but some
    /// SSP adapters emit a bidder-specific one (e.g. `hb_xandr_creative_id`). Returns the first
    /// non-empty `*creative_id` value; callers fall back to `"0"`.
    static func creativeIdKeyword(in targeting: [AnyHashable: Any]) -> String? {
        for key in targeting.keys {
            guard let k = key as? String, k.lowercased().hasSuffix("creative_id") else { continue }
            if let v = keyword(k, in: targeting), !v.isEmpty { return v }
        }
        return nil
    }

    func getPrivateBidRequester(from object: AnyObject)
        -> BidRequesterProtocol?
    {
        let objectClass: AnyClass = object_getClass(object)!

        // Get the instance variable for "bidRequester"
        if let ivar = class_getInstanceVariable(objectClass, "bidRequester") {
            // Get the value of the instance variable
            return object_getIvar(object, ivar) as? BidRequesterProtocol
        }

        return nil
    }
    
    private func isVisible(view: UIView) -> Bool {
        func isVisible(view: UIView, inView: UIView?) -> Bool {
            guard let inView = inView else { return true }
            let viewFrame = inView.convert(view.bounds, from: view)
            if viewFrame.intersects(inView.bounds) {
                return isVisible(view: view, inView: inView.superview)
            }
            return false
        }
        return isVisible(view: view, inView: view.superview)
    }

    private func makeRequestEvent() {
        guard
            let autorefreshM = adUnitConfiguration
                as? AUAdUnitConfigurationEventProtocol,
            let adUnitID = eventHandler?.adUnitID
        else { return }

        AUEventsManager.shared.bidRequest(
            adUnitId: adUnitID,
            adViewId: configId,
            sizes: AUUniqHelper.sizesJSON(adSize),
            adType: adTypeString,
            adSubtype: makeAdSubType(),
            apiType: apiTypeString,
            isAutorefresh: autorefreshM.autorefreshEventModel.isAutorefresh,
            autorefreshTime: Int(autorefreshM.autorefreshEventModel.autorefreshTime),
            isRefresh: !isInitialAutorefresh,
            mediaTypes: Self.mediaTypesJSON(subtype: makeAdSubType()),
            auctionId: currentAuctionId,
            slotReload: emittedSlotReload,
            pageContext: currentAnalyticsPage
        )
    }

    /// `media_types` as a JSON array string (web-schema parity), derived from the ad subtype.
    static func mediaTypesJSON(subtype: String) -> String {
        switch subtype {
        case "NATIVE": return "[\"native\"]"
        case AUAdSubtype.video: return "[\"video\"]"
        case AUAdSubtype.multiformat: return "[\"banner\",\"video\"]"
        default: return "[\"banner\"]"
        }
    }

    /// Fires bidResponse, then bidWon (only when there's a real Prebid win — success AND hb_bidder)
    /// or noBid otherwise. Mirrors the Android win-gate that avoids spurious wins on empty SUCCESS.
    private func makeResultEvents(resultCode: ResultCode, timeToRespond: Int64,
                                  hbBidder: String?, priceBucket: String?,
                                  hbSize: String?, hbFormat: String?,
                                  adId: String?, creativeId: String?) {
        guard
            let autorefreshM = adUnitConfiguration
                as? AUAdUnitConfigurationEventProtocol,
            let adUnitID = eventHandler?.adUnitID
        else { return }

        let isAutorefresh = autorefreshM.autorefreshEventModel.isAutorefresh
        let autorefreshTime = Int(autorefreshM.autorefreshEventModel.autorefreshTime)
        let isRefresh = !isInitialAutorefresh
        let sizes = AUUniqHelper.sizesJSON(adSize)
        let subtype = makeAdSubType()
        let codeName = AUResulrCodeConverter.convertResultCodeName(resultCode)

        // Winning-bid economics, reused on bidResponse/bidWon and later render events.
        var economics: AURenderEconomics?
        if resultCode == .prebidDemandFetchSuccess, let bidder = hbBidder, !bidder.isEmpty {
            economics = AURenderEconomics(
                bidderCode: bidder, winnerBidderCode: bidder, winnerType: AUWinnerType.rtb,
                priceBucket: priceBucket, hbSize: hbSize, hbFormat: hbFormat,
                mediaType: hbFormat, size: hbSize,
                // Stock Prebid exposes targeting, not the exact bid price/currency on this API.
                // Keep hb_pb as price_bucket; do not pretend it is an exact, denominated CPM.
                cpm: nil, currency: nil, creativeId: creativeId,
                auctionId: currentAuctionId, adId: adId,
                timeToRespond: timeToRespond, slotReload: emittedSlotReload, pageContext: currentAnalyticsPage)
        }

        AUEventsManager.shared.bidResponse(
            adUnitId: adUnitID, adViewId: configId, sizes: sizes,
            adType: adTypeString, adSubtype: subtype, apiType: apiTypeString,
            isAutorefresh: isAutorefresh, autorefreshTime: autorefreshTime, isRefresh: isRefresh,
            resultCode: codeName, timeToRespond: timeToRespond, economics: economics, auctionId: currentAuctionId,
            pageContext: currentAnalyticsPage
        )

        if let economics {
            self.prebidWinningBidder = economics.bidderCode
            self.lastRenderEconomics = economics
            AUEventsManager.shared.bidWon(
                adUnitId: adUnitID, adViewId: configId, sizes: sizes,
                adType: adTypeString, adSubtype: subtype, apiType: apiTypeString,
                isAutorefresh: isAutorefresh, autorefreshTime: autorefreshTime, isRefresh: isRefresh,
                economics: economics,
                pageContext: currentAnalyticsPage
            )
        } else {
            self.prebidWinningBidder = nil
            self.lastRenderEconomics = nil
            AUEventsManager.shared.noBid(
                adUnitId: adUnitID, adViewId: configId, sizes: sizes,
                adType: adTypeString, adSubtype: subtype, apiType: apiTypeString,
                isAutorefresh: isAutorefresh, autorefreshTime: autorefreshTime, isRefresh: isRefresh,
                resultCode: resultCode == .prebidDemandFetchSuccess ? "NO_BIDS" : codeName, mediaTypes: Self.mediaTypesJSON(subtype: subtype),
                auctionId: currentAuctionId, slotReload: emittedSlotReload,
                pageContext: currentAnalyticsPage
            )
        }
        // Count this load; next auction/refresh reports the incremented value.
        slotReloadCount += 1
    }

    /// Promote the pending auction's economics to "what is on screen".
    ///
    /// Called when Google confirms the creative was received, which is the moment the replacement
    /// actually becomes the thing the reader sees. Until then the previous creative keeps its own
    /// identity, so a late impression or viewability callback for it is reported under its own
    /// auction — and a replacement that never arrives changes nothing at all.
    @nonobjc func commitDisplayedCreative(responseId: String? = nil) {
        // A repeated load callback for the same creative must not cancel its exposure timer.
        if let responseId, responseId == displayedResponseId { return }
        displayedResponseId = responseId
        viewabilityTracker?.stop()
        viewabilityTracker = nil
        displayedImpressionRecorded = false
        var ec = lastRenderEconomics ?? AURenderEconomics()
        ec.auctionId = ec.auctionId ?? currentAuctionId
        ec.pageContext = currentAnalyticsPage
        // The reported flag is binary and belongs to the creative, not to the slot's current count.
        ec.slotReload = ec.slotReload ?? requestSlotReload
        displayedEconomics = ec
        displayedPrebidBidder = prebidWinningBidder
        displayedPrebidLineItemWon = prebidLineItemWon
        // The GMA paid event fires around this creative's impression; whatever was captured for the
        // previous one must not be attributed to this one.
        lastPaidCurrency = nil
        lastPaidCpm = nil
    }

    /// The Prebid line item's GAM app event can arrive either side of `bannerViewDidReceiveAd`.
    /// When it lands after, the displayed snapshot is corrected in place — this is the creative on
    /// screen, so the attribution belongs to it and not to whatever auction is running by then.
    @nonobjc func notePrebidLineItemRendered() {
        prebidLineItemWon = true
        if displayedEconomics != nil {
            displayedPrebidLineItemWon = true
            displayedPrebidBidder = displayedPrebidBidder ?? prebidWinningBidder
        }
    }

    /// Economics reported on the banner's render events (adImpression / adClick / viewability.*).
    /// Resolved lazily (at event-fire time) so `bidder_code` reflects the actual render winner — the
    /// Prebid line item only when its GAM app event fired, else the ad server. Shared by the handler
    /// (impression/click) and the viewability closures so all render events agree.
    @nonobjc func resolvedRenderEconomics() -> AURenderEconomics {
        // The DISPLAYED creative's snapshot, not the newest auction's. See `displayedEconomics`.
        var ec = displayedEconomics ?? AURenderEconomics()
        let isPrebidRender = displayedPrebidLineItemWon
        ec.bidderCode = isPrebidRender ? (displayedPrebidBidder ?? AD_SERVER_BIDDER) : AD_SERVER_BIDDER
        if !isPrebidRender {
            ec.creativeId = nil
            ec.adId = nil
            ec.cpm = nil
            ec.currency = nil
        }
        ec.auctionId = ec.auctionId ?? renderAuctionId
        // This is impression revenue converted to CPM, never a currency label for a Prebid bucket.
        ec.applyGooglePaidValue(cpm: lastPaidCpm, currency: lastPaidCurrency)
        return ec
    }

    /// After an auction ended (filled or not): send `placementVisible` once, the first time at least
    /// one pixel of the slot is on screen with the app in the foreground. The next auction, a page
    /// release or `destroy()` closes the window; a slot that never shows sends nothing. Same
    /// eligibility as viewability (not blanked, not reported hidden, not under an interstitial).
    @nonobjc func startPlacementVisibility() {
        stopPlacementVisibility()
        guard let adUnitID = eventHandler?.adUnitID, let auctionId = renderAuctionId else { return }
        let viewId = configId
        let slotReload = requestSlotReload
        let page = currentAnalyticsPage
        let tracker = AUViewabilityTracker(
            view: self,
            // Any visible pixel: a 1pt sliver of the slot is above the smallest positive fraction.
            threshold: .leastNonzeroMagnitude,
            isEligible: { [weak self] in
                guard let self else { return false }
                return self.countsExposure && !self.blankedForReload
                    && !self.refreshController.blockReasons.contains(.hostReportedHidden)
                    && !self.refreshController.blockReasons.contains(.interstitial)
            },
            onStart: { [weak self] in
                // Only the current tracker can start: every replacement stops its predecessor first.
                self?.stopPlacementVisibility()
                AUEventsManager.shared.placementVisible(
                    adUnitId: adUnitID, adViewId: viewId, auctionId: auctionId,
                    slotReload: slotReload, pageContext: page
                )
            },
            onSuccess: {}
        )
        placementTracker = tracker
        tracker.start()
    }

    @nonobjc func stopPlacementVisibility() {
        placementTracker?.stop()
        placementTracker = nil
    }

    /// Starts (or restarts) viewability tracking for the rendered banner creative.
    func startViewabilityTracking() {
        guard let adUnitID = eventHandler?.adUnitID else { return }
        let subtype = makeAdSubType()
        let viewId = configId
        viewabilityTracker?.stop()
        let economics = resolvedRenderEconomics()
        let tracker = AUViewabilityTracker(
            view: self,
            isEligible: { [weak self] in
                guard let self else { return false }
                return self.countsExposure && !self.blankedForReload
                    && !self.refreshController.blockReasons.contains(.hostReportedHidden)
                    && !self.refreshController.blockReasons.contains(.interstitial)
            },
            onStart: {
                AUEventsManager.shared.viewabilityStart(
                    adUnitId: adUnitID, adType: adTypeString,
                    adSubtype: subtype, apiType: apiTypeString,
                    adViewId: viewId, economics: economics
                )
            },
            onSuccess: {
                AUEventsManager.shared.viewabilitySuccess(
                    adUnitId: adUnitID, adType: adTypeString,
                    adSubtype: subtype, apiType: apiTypeString,
                    adViewId: viewId, economics: economics
                )
            }
        )
        viewabilityTracker = tracker
        tracker.start()
    }

    func makeAdSubType() -> String {
        if demandFormats == [.native] { return "NATIVE" }
        if demandFormats.count >= 2 {
            return "MULTIFORMAT"
        } else if demandFormats.contains(where: { $0.rawValue == 1 })
            && demandFormats.count == 1
        {
            return "HTML"
        } else if demandFormats.contains(where: { $0.rawValue == 2 })
            && demandFormats.count == 1
        {
            return "VIDEO"
        }

        return ""
    }
}

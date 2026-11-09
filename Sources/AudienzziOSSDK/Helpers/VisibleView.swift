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

import UIKit
import PrebidMobile

extension UIView {
    func getAllSuperviews() -> [UIView]? {
        var superviews: [UIView] = []

        guard let superView = self.superview else {
            return nil
        }

        superviews.append(superView)

        guard let subViews = superView.getAllSuperviews() else {
            return superviews
        }

        superviews.append(contentsOf: subViews)
        return superviews
    }

    /// Returns the nearest `UITableView` or `UICollectionView` ancestor, or `nil` if none.
    func findTableOrCollectionViewAncestor() -> UIScrollView? {
        var view: UIView? = superview
        while let current = view {
            if current is UITableView || current is UICollectionView {
                return current as? UIScrollView
            }
            view = current.superview
        }
        return nil
    }
}

@objcMembers
public class VisibleView: UIView {

    private var contentOffsetObservations = [NSKeyValueObservation]()
    private var isCurrentlyVisible: Bool = false
    private var isRefreshEligible: Bool = false

    /// Whether the view currently meets the visibility threshold (≥20% on screen).
    /// Exposed so subclasses can tell a prefetch-zone (not-yet-visible) load apart
    /// from a genuinely visible one. Drives the lazy-load / prefetch path only.
    internal var isViewCurrentlyVisible: Bool { isCurrentlyVisible }

    /// Whether the view currently qualifies for smart **refresh** (a stricter, directional
    /// rule than ``isViewCurrentlyVisible``): the ad's top edge must be fully on screen and no
    /// more than 50% of its height may be off the bottom of the viewport. See
    /// ``computeRefreshEligible(frameInWindow:viewport:)``. Used to gate refreshes only —
    /// the initial load still uses the prefetch / ≥20% path.
    internal var isViewRefreshEligible: Bool { isRefreshEligible }

    /// Recomputes both verdicts from the current geometry, firing the usual transitions.
    ///
    /// The cached flags are only as current as the last signal that happened to be observed, and
    /// no observable signal covers every way a view can move — `layer.position`, for one, changes
    /// nothing KVO reports. Callers about to spend a request use this so the decision is made from
    /// geometry rather than from whatever the last event left behind.
    internal func refreshVisibilityNow() {
        checkIfFrameIsVisible()
    }

    // MARK: - Prefetch margin

    /// Distance in points before the view enters the viewport that triggers
    /// ``onEnteredPrefetchZone()``, which starts the Prebid demand fetch early so the ad is
    /// ready the moment the view scrolls into view.
    ///
    /// Defaults to **200 pt**. Set to `0` to load only when the view is exactly on screen.
    ///
    /// - Note: Has no practical effect inside `UITableView` or `UICollectionView`. Those
    ///   containers dequeue cells just before they appear, so the view is already within the
    ///   margin by the time it is added to the hierarchy. For table/collection views, set
    ///   `isLazyLoad = false` and rely on the table/collection prefetch mechanism instead
    ///   (`UITableView.prefetchDataSource` / `UICollectionView.isPrefetchingEnabled`).
    public var prefetchMarginPoints: CGFloat = 200

    /// Tracks whether `onEnteredPrefetchZone()` has already fired. One-shot per view lifetime,
    /// unless scroll-aware loading re-arms it (see ``rearmPrefetchZone()``).
    private var hasFiredPrefetchZone: Bool = false

    // MARK: - Distance to the visible area

    /// Opt-in: told the view's signed distance in points to the visible area on every visibility
    /// evaluation (see ``distanceToVisibleArea(frameInWindow:window:)``). `.infinity` when the view
    /// cannot be seen wherever it is (hidden, transparent, collapsed, a collapsed clipping ancestor,
    /// out of the window).
    ///
    /// Computed inside the existing evaluation, so it adds no observation and no evaluation of its
    /// own (one per scroll position still holds), and costs nothing while `nil`.
    internal var distanceObserver: ((CGFloat) -> Void)?
    // MARK: - Scroll-aware loading

    /// Fed with this view's window position on every geometry check, when scroll-aware loading is
    /// on. Sampled before the prefetch zone is evaluated, so a slot reaching the zone mid-fling is
    /// already held when its trigger fires.
    internal var scrollMotionTracker: AUScrollMotionTracker?

    /// The nearest scrolling ancestor, for its deceleration rate.
    private weak var nearestScrollView: UIScrollView?

    /// Whether the view is within ``prefetchMarginPoints`` of the viewport right now, from current
    /// geometry. `false` when it is not in a window.
    internal func isWithinPrefetchZoneNow() -> Bool {
        guard let window else { return false }
        let frameInWindow = window.convert(bounds, from: self)
        guard frameInWindow.width > 0, frameInWindow.height > 0 else { return false }
        return isWithinPrefetchZone(
            frameInWindow: frameInWindow,
            window: window,
            expandedBounds: window.bounds.insetBy(dx: -prefetchMarginPoints, dy: -prefetchMarginPoints)
        )
    }

    /// Lets ``onEnteredPrefetchZone()`` fire again and re-checks at once, so a first load that was
    /// held or dropped while the trigger was spent starts as soon as the slot is in range — rather
    /// than only once 20% of it is on screen.
    internal func rearmPrefetchZone() {
        hasFiredPrefetchZone = false
        if isEvaluatingVisibility {
            // Re-entered from a hook of the evaluation in progress, which would ignore a nested one.
            DispatchQueue.main.async { [weak self] in self?.checkIfFrameIsVisible() }
        } else {
            checkIfFrameIsVisible()
        }
    }

    // MARK: - Lifecycle

    public override func didMoveToWindow() {
        super.didMoveToWindow()

        if self.window != nil {
            #if DEBUG
            if prefetchMarginPoints > 0, findTableOrCollectionViewAncestor() != nil {
                AULogEvent.logDebug(
                    "[VisibleView] ⚠️ prefetchMarginPoints=\(Int(prefetchMarginPoints)) has no effect " +
                    "inside a UITableView/UICollectionView. Cells are dequeued just before they appear, " +
                    "so the view is already within the margin when added to the hierarchy. " +
                    "Use isLazyLoad = false and rely on the table/collection prefetch APIs instead."
                )
            }
            #endif
            observeSuperviewsOnOffsetChange()
            // Perform an immediate visibility check on the next run loop tick so that ads
            // already in the viewport when the screen opens are detected without requiring
            // a scroll event to trigger the KVO-based contentOffset observation.
            DispatchQueue.main.async { [weak self] in
                self?.checkIfFrameIsVisible()
            }
        } else {
            if isCurrentlyVisible {
                isCurrentlyVisible = false
                onBecameHidden()
            }
            if isRefreshEligible {
                isRefreshEligible = false
                onRefreshBecameIneligible()
            }
            removeAsSuperviewObserver()
            distanceObserver?(.infinity)
        }
    }

    // MARK: - Overridable hooks

    internal dynamic func detectVisible() {
        // Implement your visibility detection logic here
    }

    /// Called once when the view enters the prefetch zone — i.e. when it comes within
    /// `prefetchMarginPoints` pt of the visible viewport. Fires before `onBecameVisible()`.
    /// Override to start demand fetch early. One-shot per view lifetime.
    internal dynamic func onEnteredPrefetchZone() {}

    internal dynamic func onBecameVisible() {
        detectVisible()
    }

    internal dynamic func onBecameHidden() {}

    /// Called when the view crosses into the smart-refresh eligible zone (top edge fully on
    /// screen AND ≤50% of its height off the bottom). Override to resume auto-refresh.
    internal dynamic func onRefreshBecameEligible() {}

    /// Called when the view leaves the smart-refresh eligible zone (top edge clipped by ≥1pt,
    /// or >50% of its height off the bottom). Override to pause auto-refresh.
    internal dynamic func onRefreshBecameIneligible() {}

    /// Whether the smart-refresh eligibility uses the directional (v2) gate — top edge fully on
    /// screen AND ≤50% off the bottom. Overridden by `AUBannerView` to reflect the resolved feature
    /// flag; base returns `false` so the legacy ≥20%-visible gate drives the refresh hooks.
    internal dynamic var usesDirectionalRefreshGate: Bool { false }

    public override func removeFromSuperview() {
        if isCurrentlyVisible {
            isCurrentlyVisible = false
            onBecameHidden()
        }
        if isRefreshEligible {
            isRefreshEligible = false
            onRefreshBecameIneligible()
        }
        removeAsSuperviewObserver()
        super.removeFromSuperview()
    }

    deinit {
        removeAsSuperviewObserver()
    }

    // MARK: - Scroll observation

    private func observeSuperviewsOnOffsetChange() {
        observeConcealment(of: self)
        guard let superviews = self.getAllSuperviews() else { return }

        nearestScrollView = superviews.lazy.compactMap { $0 as? UIScrollView }.first
        for superview in superviews {
            if let scrollView = superview as? UIScrollView {
                observeScrolling(of: scrollView)
            }
            observeConcealment(of: superview)
        }
    }

    /// Re-evaluates once per scroll position.
    ///
    /// A scroll view's `contentOffset` is its bounds origin, so `setContentOffset:` reports both
    /// `contentOffset` and `bounds`, and every slot used to evaluate twice per scroll frame. Code
    /// that moves the bounds origin directly reports only `bounds`. Whichever of the two arrives
    /// first evaluates the new position; the other sees the same position and stands down. A
    /// size change always evaluates: it can clip the ad without moving anything.
    private func observeScrolling(of scrollView: UIScrollView) {
        let position = ScrollPosition()
        contentOffsetObservations.append(scrollView.observe(\.contentOffset, options: [.new]) { [weak self] scrollView, _ in
            guard position.moved(to: scrollView.contentOffset) else { return }
            self?.scrollGeometryChanged()
        })
        contentOffsetObservations.append(scrollView.observe(\.bounds, options: [.old, .new]) { [weak self] _, change in
            guard let new = change.newValue else { return }
            let resized = change.oldValue.map { $0.size != new.size } ?? true
            guard position.moved(to: new.origin) || resized else { return }
            self?.scrollGeometryChanged()
        })
    }

    /// A recheck is queued for a scroll that arrived during an evaluation.
    private var scrollRecheckPending = false

    /// Evaluates a new scroll position now, or once the running evaluation has finished.
    ///
    /// A transition hook can scroll synchronously (a publisher restoring a position, say). The
    /// nested notification records the new position as seen, so its pair stands down, but the
    /// running evaluation has already measured the old geometry and the re-entrancy guard turns
    /// the nested check away. Nothing would evaluate that position, and the slot kept the old
    /// verdict after it was back on screen. One recheck reads the latest geometry instead.
    private func scrollGeometryChanged() {
        guard isEvaluatingVisibility else {
            checkIfFrameIsVisible()
            return
        }
        guard !scrollRecheckPending else { return }
        scrollRecheckPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.scrollRecheckPending = false
            self.checkIfFrameIsVisible()
        }
    }

    /// The scroll position a slot last evaluated for one scroll view.
    private final class ScrollPosition {
        private var evaluated: CGPoint?

        /// Whether `origin` is a position not evaluated yet; records it.
        func moved(to origin: CGPoint) -> Bool {
            defer { evaluated = origin }
            return evaluated != origin
        }
    }

    /// Re-evaluates visibility when something is hidden or faded rather than scrolled.
    ///
    /// Scroll observation alone only ever saw movement, so an ad covered by collapsing its
    /// section, hiding its container or fading it out kept its last verdict — usually "visible" —
    /// and went on refreshing behind whatever concealed it.
    private func observeConcealment(of view: UIView) {
        let recheck: (UIView, Any) -> Void = { [weak self] _, _ in
            self?.checkIfFrameIsVisible()
        }
        contentOffsetObservations.append(view.observe(\.isHidden, options: [.new], changeHandler: recheck))
        contentOffsetObservations.append(view.observe(\.alpha, options: [.new], changeHandler: recheck))
        // A section that collapses, or a container that resizes to nothing, conceals the ad by
        // geometry rather than by a flag and emits no scroll event either.
        // A scroll view's bounds are observed with its scrolling (`observeScrolling`).
        if !(view is UIScrollView) {
            contentOffsetObservations.append(view.observe(\.bounds, options: [.new], changeHandler: recheck))
        }
        contentOffsetObservations.append(view.observe(\.frame, options: [.new], changeHandler: recheck))
        // A transform moves the ad without changing its frame, and toggling clipsToBounds changes
        // what an ancestor shows without changing any geometry at all. Neither emits any of the
        // signals above.
        contentOffsetObservations.append(view.observe(\.transform, options: [.new], changeHandler: recheck))
        contentOffsetObservations.append(view.observe(\.clipsToBounds, options: [.new], changeHandler: recheck))
    }

    /// Below this an ad is not meaningfully on screen, and neither is anything behind it.
    private static let minimumVisibleAlpha: CGFloat = 0.01

    /// The part of this view a user could actually see, in window coordinates.
    ///
    /// `nil` means nothing of it can be seen. Comparing the raw frame against the window — which is
    /// all this used to do — answers a different question: it says a banner is on screen while it
    /// sits inside a hidden container, under a faded-out parent, clipped away by an ancestor's
    /// bounds, or scrolled off sideways. Android has always clipped against every ancestor through
    /// `getGlobalVisibleRect` and rejected non-visible views outright; this brings iOS level.
    /// Whether the slot is close enough to the viewport to be worth buying an ad for.
    ///
    /// Clipping ancestors are honoured, but with the margin applied to them as well — a
    /// `UIScrollView` clips by default, so testing their raw bounds treated every slot below the
    /// fold as clipped away and defeated the lookahead entirely. A clipper that has collapsed to
    /// nothing is a different matter: expanding an empty rect would happily admit the ad, so it is
    /// rejected outright.
    private func isWithinPrefetchZone(
        frameInWindow: CGRect,
        window: UIWindow,
        expandedBounds: CGRect
    ) -> Bool {
        if isConcealed() { return false }
        let margin = max(0, prefetchMarginPoints)
        var region = frameInWindow
        var ancestor: UIView? = superview
        while let current = ancestor, current !== window {
            if current.clipsToBounds {
                let bounds = current.bounds
                // Collapsed, not merely scrolled: nothing inside it can come into view.
                if bounds.width <= 0 || bounds.height <= 0 { return false }
                let lookahead = window.convert(bounds, from: current)
                    .insetBy(dx: -margin, dy: -margin)
                region = region.intersection(lookahead)
                if region.isNull || region.isEmpty { return false }
            }
            ancestor = current.superview
        }
        return region.intersects(margin > 0 ? expandedBounds : window.bounds)
    }

    /// Whether the ad or anything above it is hidden or transparent. Geometry is not consulted:
    /// being outside the viewport is not concealment.
    private func isConcealed() -> Bool {
        if isHidden || alpha <= Self.minimumVisibleAlpha { return true }
        var ancestor: UIView? = superview
        while let current = ancestor {
            if current.isHidden || current.alpha <= Self.minimumVisibleAlpha { return true }
            ancestor = current.superview
        }
        return false
    }

    private func unconcealedRectInWindow(frameInWindow: CGRect, window: UIWindow) -> CGRect? {
        if isConcealed() { return nil }

        var clipped = frameInWindow
        var ancestor: UIView? = superview
        while let current = ancestor, current !== window {
            if current.clipsToBounds {
                clipped = clipped.intersection(window.convert(current.bounds, from: current))
                if clipped.isNull || clipped.isEmpty { return nil }
            }
            ancestor = current.superview
        }
        return clipped
    }

    /// The part of `unconcealed` that falls inside the screen, or `nil` if none does.
    ///
    /// Horizontal intersection counts too: a banner scrolled off the side of a horizontal pager
    /// still overlapped the window vertically, which is all the old check looked at.
    private func onScreenRect(unconcealed: CGRect?, window: UIWindow) -> CGRect? {
        guard let unconcealed else { return nil }
        let onScreen = unconcealed.intersection(window.bounds)
        guard !onScreen.isNull, onScreen.width > 0, onScreen.height > 0 else { return nil }
        return onScreen
    }

    private func removeAsSuperviewObserver() {
        contentOffsetObservations.forEach { $0.invalidate() }
        contentOffsetObservations.removeAll()
    }

    // MARK: - Visibility check

    /// Guards the transition hooks, which can call back in here. A recomputation that is already
    /// running has the current answer, so a nested one has nothing to add and could otherwise
    /// recurse through resume -> recompute -> resume.
    private var isEvaluatingVisibility = false

    /// How many visibility evaluations ran. Tests use it to pin the per-scroll-frame cost.
    internal private(set) var visibilityEvaluationCount = 0

    private func checkIfFrameIsVisible() {
        guard let window = self.window else { return }
        if isEvaluatingVisibility { return }
        isEvaluatingVisibility = true
        visibilityEvaluationCount += 1
        defer { isEvaluatingVisibility = false }

        let frameInWindow = window.convert(self.bounds, from: self)

        // A zero-size ad shows nothing. Returning early here left its last verdict standing, so a
        // banner collapsed to nothing stayed "eligible" and kept refreshing. Both flags start
        // false, so this is still a no-op before the first layout pass.
        if frameInWindow.size.width <= 0 || frameInWindow.size.height <= 0 {
            if isCurrentlyVisible {
                isCurrentlyVisible = false
                onBecameHidden()
            }
            if isRefreshEligible {
                isRefreshEligible = false
                onRefreshBecameIneligible()
            }
            distanceObserver?(.infinity)
            return
        }

        // Two different questions. `unconcealed` is nil when the ad cannot be seen wherever it sits
        // — hidden, transparent or clipped away by an ancestor. `onScreen` additionally requires it
        // to fall inside the screen, which a slot still scrolling towards the viewport does not.
        let unconcealed = unconcealedRectInWindow(frameInWindow: frameInWindow, window: window)
        let onScreen = onScreenRect(unconcealed: unconcealed, window: window)
        // Measured now, reported after the transitions below so an observer sees this evaluation's
        // verdicts. Only when someone listens.
        let distance = distanceObserver == nil
            ? nil : distanceToVisibleArea(frameInWindow: frameInWindow, window: window)
        defer { if let distance { distanceObserver?(distance) } }

        scrollMotionTracker?.sample(
            slotTop: frameInWindow.minY,
            slotHeight: frameInWindow.height,
            viewport: window.bounds.minY...window.bounds.maxY,
            decelerationRate: nearestScrollView?.decelerationRate.rawValue
                ?? UIScrollView.DecelerationRate.normal.rawValue
        )

        // Prefetch zone — fires once when the view is within prefetchMarginPoints of the viewport.
        if !hasFiredPrefetchZone {
            let expandedBounds = window.bounds.insetBy(
                dx: -prefetchMarginPoints,
                dy: -prefetchMarginPoints
            )
            let withinPrefetchZone = isWithinPrefetchZone(
                frameInWindow: frameInWindow,
                window: window,
                expandedBounds: expandedBounds
            )
            if withinPrefetchZone {
                hasFiredPrefetchZone = true
                #if DEBUG
                AULogEvent.logDebug("[VisibleView] entered prefetch zone (margin=\(Int(prefetchMarginPoints))pt)")
                #endif
                onEnteredPrefetchZone()
            }
        }

        // Actual visibility — drives smart refresh and the legacy detectVisible() path.
        // We consider the ad "visible" only when at least 20% of its height intersects
        // the viewport, matching the Android implementation (visibleHeightFraction >= 0.2).
        let visibleFraction: CGFloat = {
            guard let onScreen, frameInWindow.height > 0 else { return 0 }
            return onScreen.height / frameInWindow.height
        }()
        let visible = visibleFraction >= 0.2

        if visible && !isCurrentlyVisible {
            isCurrentlyVisible = true
            onBecameVisible()
        } else if !visible && isCurrentlyVisible {
            isCurrentlyVisible = false
            onBecameHidden()
        }

        // Smart-refresh eligibility drives pause/resume of the refresh cycle only; the initial load
        // uses the paths above. Under smart-refresh v2 this is the stricter directional rule; under
        // the legacy model it falls back to the same ≥20%-visible threshold as `visible` above, so
        // the refresh hooks reproduce the old become-visible/hidden behavior.
        let refreshEligible = usesDirectionalRefreshGate
            ? computeRefreshEligible(frameInWindow: frameInWindow, onScreen: onScreen)
            : visible
        if refreshEligible && !isRefreshEligible {
            isRefreshEligible = true
            onRefreshBecameEligible()
        } else if !refreshEligible && isRefreshEligible {
            isRefreshEligible = false
            onRefreshBecameIneligible()
        }
    }

    /// Signed distance in points from the view to the area a user could see it in, the larger of the
    /// two axes: `0` touching, negative overlapping, positive apart.
    ///
    /// The visible area is the window and every clipping ancestor, as for the prefetch zone with no
    /// margin: the gap is measured to each of them and the largest wins, so a slot in a horizontal
    /// pager is as far away as its page is to the side, and a pager below the fold is as far away
    /// as the pager is. Concealed (hidden, transparent) or inside a collapsed clipper: `.infinity`.
    internal func distanceToVisibleArea(frameInWindow: CGRect, window: UIWindow) -> CGFloat {
        if isConcealed() { return .infinity }
        var distance = Self.gap(from: frameInWindow, to: window.bounds)
        var ancestor: UIView? = superview
        while let current = ancestor, current !== window {
            if current.clipsToBounds {
                let bounds = current.bounds
                if bounds.width <= 0 || bounds.height <= 0 { return .infinity }
                distance = max(distance, Self.gap(from: frameInWindow, to: window.convert(bounds, from: current)))
            }
            ancestor = current.superview
        }
        return distance
    }

    /// ``distanceToVisibleArea(frameInWindow:window:)`` for the current geometry, without
    /// evaluating visibility or firing anything. `.infinity` out of a window or at zero size.
    internal func currentDistanceToVisibleArea() -> CGFloat {
        guard let window else { return .infinity }
        let frameInWindow = window.convert(bounds, from: self)
        guard frameInWindow.width > 0, frameInWindow.height > 0 else { return .infinity }
        return distanceToVisibleArea(frameInWindow: frameInWindow, window: window)
    }

    private static func gap(from frame: CGRect, to area: CGRect) -> CGFloat {
        let dy = max(area.minY - frame.maxY, frame.minY - area.maxY)
        let dx = max(area.minX - frame.maxX, frame.minX - area.maxX)
        return max(dx, dy)
    }

    /// Smart-refresh eligibility rule (asymmetric, directional):
    /// - **Top edge** must be fully on screen — if ≥1pt of the top is clipped above the
    ///   viewport, the ad is ineligible (pause).
    /// - **Bottom edge** may be clipped by up to 50% of the ad's height — if more than 50%
    ///   is off the bottom of the viewport, the ad is ineligible (pause on start).
    ///
    /// A fully-visible ad, or one entering from the bottom with ≥50% on screen, is eligible.
    /// Kept separate from `currentVisibleHeightFraction()` so the viewability tracker's math
    /// is untouched. Geometry is in window coordinates.
    /// The rule itself is unchanged; what it measures against is. `onScreen` is the ad's actually
    /// visible rect rather than the whole window, so an ancestor that clips, hides or fades the ad
    /// now makes it ineligible exactly as scrolling it away does.
    private func computeRefreshEligible(frameInWindow: CGRect, onScreen: CGRect?) -> Bool {
        guard let onScreen, frameInWindow.height > 0 else { return false }
        // >0 when the top edge is above the visible area's top; >0 when the bottom edge is below it.
        let topOffscreen = onScreen.minY - frameInWindow.minY
        let bottomOffscreen = frameInWindow.maxY - onScreen.maxY
        let topFullyOnScreen = topOffscreen < 1.0
        let bottomWithinHalf = bottomOffscreen <= frameInWindow.height * 0.5
        return topFullyOnScreen && bottomWithinHalf
    }

    /// Fraction (0...1) of the view's height currently intersecting the window — used by the
    /// viewability tracker for the MRC-style ≥50% check. Returns 0 when off-screen / not in a window.
    internal func currentVisibleHeightFraction() -> CGFloat {
        guard let window else { return 0 }
        let rect = window.convert(bounds, from: self)
        guard rect.width > 0, rect.height > 0,
              let visible = onScreenRect(unconcealed: unconcealedRectInWindow(frameInWindow: rect, window: window), window: window)
        else { return 0 }
        return min(1, max(0, visible.height / rect.height))
    }
}

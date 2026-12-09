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

import QuartzCore
import UIKit

/// Scroll-aware loading: decides whether a slot is being scrolled past too fast to be worth an ad
/// request.
///
/// A response GAM serves into a slot nobody looks at is counted as served and never as rendered, so
/// every request started for a slot the reader flings past lowers the render rate and buys nothing.
/// The rule is the Active View one turned around: a slot only becomes viewable after 50% of it has
/// been on screen for one second, so a slot crossing the viewport faster than
/// `(viewport + slot) / minDwell` cannot become viewable on this pass. Only the decision lives here;
/// the banner turns it into a block reason. Mirrors Android's `ScrollMotionPolicy`.
internal struct AUScrollMotionPolicy {

    static let defaultMinDwellMillis = 1_000
    /// Below this nobody is skimming past: ordinary reading speed never holds a slot.
    static let floorPointsPerSecond: CGFloat = 400
    /// A hold releases once the speed falls under this fraction of the hold speed.
    static let releaseFraction: CGFloat = 0.6
    /// No movement for this long means scrolling has stopped.
    static let idleSeconds: TimeInterval = 0.15

    private let minDwellSeconds: CGFloat
    private(set) var isHolding = false

    init(minDwellMillis: Int) {
        let millis = minDwellMillis > 0 ? minDwellMillis : Self.defaultMinDwellMillis
        minDwellSeconds = CGFloat(millis) / 1000
    }

    /// Speed (pt/s) at or above which a slot is held. Never below the reading-speed floor.
    func holdSpeed(viewport: CGFloat, slot: CGFloat) -> CGFloat {
        max(Self.floorPointsPerSecond, max(viewport + slot, 0) / minDwellSeconds)
    }

    /// Applies one sample. Returns true when the hold state changed. `onScreenAtRest` wins over
    /// speed: a fling that will stop with the slot on screen is exactly what prefetching is for.
    mutating func evaluate(speed: CGFloat, viewport: CGFloat, slot: CGFloat, onScreenAtRest: Bool) -> Bool {
        let threshold = holdSpeed(viewport: viewport, slot: slot)
        let next: Bool
        if onScreenAtRest {
            next = false
        } else if isHolding {
            // Hysteresis: a speed hovering around the threshold must not flap the hold, since every
            // release re-evaluates the slot and may start a request.
            next = speed >= threshold * Self.releaseFraction
        } else {
            next = speed >= threshold
        }
        guard next != isHolding else { return false }
        isHolding = next
        return true
    }

    /// Scrolling stopped. Returns true when this released a hold.
    mutating func settle() -> Bool {
        guard isHolding else { return false }
        isHolding = false
        return true
    }

    /// How far a `UIScrollView` deceleration starting at `velocity` (pt/s) travels before it stops,
    /// for the given `decelerationRate` (per millisecond, e.g. 0.998 for `.normal`).
    static func projectedDistance(velocity: CGFloat, decelerationRate: CGFloat) -> CGFloat {
        guard abs(velocity) >= 1, decelerationRate > 0, decelerationRate < 1 else { return 0 }
        return velocity / 1000 * decelerationRate / (1 - decelerationRate)
    }
}

/// Speed of a slot from its recent positions in window coordinates, so it is the same in any
/// scrolling container. Mirrors Android's `ScrollVelocityEstimator`.
internal struct AUScrollVelocityEstimator {
    private let window: TimeInterval
    private var samples: [(time: TimeInterval, position: CGFloat)] = []

    init(window: TimeInterval = 0.1) {
        self.window = window
    }

    mutating func add(time: TimeInterval, position: CGFloat) {
        samples.append((time, position))
        // Keep one sample older than the window so a slow frame still yields a speed.
        while samples.count > 2 && time - samples[1].time > window {
            samples.removeFirst()
        }
    }

    /// Signed speed in pt/s; 0 until two samples at least 8 ms apart exist.
    var velocity: CGFloat {
        guard let first = samples.first, let last = samples.last, samples.count >= 2 else { return 0 }
        let span = last.time - first.time
        guard span >= 0.008 else { return 0 }
        return (last.position - first.position) / CGFloat(span)
    }

    mutating func reset() {
        samples.removeAll()
    }
}

/// Turns slot positions into hold / release decisions, with an idle timer for "scrolling stopped".
/// Fed by ``VisibleView`` on every geometry check; driven directly by tests through `now`.
internal final class AUScrollMotionTracker {

    typealias HoldChanged = (_ hold: Bool, _ speed: CGFloat?, _ holdSpeed: CGFloat) -> Void

    private var policy: AUScrollMotionPolicy
    private var estimator = AUScrollVelocityEstimator()
    private let now: () -> TimeInterval
    private let scheduleIdle: (TimeInterval, @escaping () -> Void) -> DispatchWorkItem
    private let onHoldChanged: HoldChanged
    private var idleWork: DispatchWorkItem?
    private var lastTop: CGFloat?
    private var lastHeight: CGFloat = 0
    private var lastViewport: ClosedRange<CGFloat> = 0...0
    private var lastVelocity: CGFloat = 0
    private var lastDecelerationRate: CGFloat = UIScrollView.DecelerationRate.normal.rawValue

    var isHolding: Bool { policy.isHolding }

    init(
        minDwellMillis: Int,
        now: @escaping () -> TimeInterval = { CACurrentMediaTime() },
        scheduleIdle: @escaping (TimeInterval, @escaping () -> Void) -> DispatchWorkItem = { delay, block in
            let work = DispatchWorkItem(block: block)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
            return work
        },
        onHoldChanged: @escaping HoldChanged
    ) {
        self.policy = AUScrollMotionPolicy(minDwellMillis: minDwellMillis)
        self.now = now
        self.scheduleIdle = scheduleIdle
        self.onHoldChanged = onHoldChanged
    }

    deinit {
        idleWork?.cancel()
    }

    /// One geometry sample, in window coordinates. A sample with no movement says nothing about
    /// speed; scrolling has stopped only once the idle timer runs out.
    func sample(slotTop: CGFloat, slotHeight: CGFloat, viewport: ClosedRange<CGFloat>, decelerationRate: CGFloat) {
        lastHeight = slotHeight
        lastViewport = viewport
        lastDecelerationRate = decelerationRate
        guard lastTop != slotTop else { return }
        lastTop = slotTop
        estimator.add(time: now(), position: slotTop)
        lastVelocity = estimator.velocity
        let viewportHeight = viewport.upperBound - viewport.lowerBound
        if policy.evaluate(speed: abs(lastVelocity), viewport: viewportHeight, slot: slotHeight,
                           onScreenAtRest: isOnScreenAtRest) {
            onHoldChanged(policy.isHolding, abs(lastVelocity),
                          policy.holdSpeed(viewport: viewportHeight, slot: slotHeight))
        }
        idleWork?.cancel()
        idleWork = scheduleIdle(AUScrollMotionPolicy.idleSeconds) { [weak self] in self?.onIdle() }
    }

    /// Scrolling stopped: forget the speed and release any hold.
    func onIdle() {
        idleWork?.cancel()
        idleWork = nil
        estimator.reset()
        lastVelocity = 0
        if policy.settle() {
            let viewportHeight = lastViewport.upperBound - lastViewport.lowerBound
            onHoldChanged(false, 0, policy.holdSpeed(viewport: viewportHeight, slot: lastHeight))
        }
    }

    /// Stop without reporting anything (the banner is being torn down or a host took over).
    func cancel() {
        idleWork?.cancel()
        idleWork = nil
    }

    /// Whether the slot will be on screen once the current motion comes to rest. With no motion
    /// this is simply whether it is on screen now.
    var isOnScreenAtRest: Bool {
        guard let top = lastTop else { return false }
        let restTop = top + AUScrollMotionPolicy.projectedDistance(
            velocity: lastVelocity, decelerationRate: lastDecelerationRate)
        return restTop < lastViewport.upperBound && restTop + lastHeight > lastViewport.lowerBound
    }
}

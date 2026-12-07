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

import CoreGraphics

/// Turns a slot's successive distances to the visible area into the two edges the clear and
/// refresh-on-return features act on. Pure: no views, no clock, so it is tested on its own.
///
/// Distances are signed points (see `VisibleView.distanceObserver`): negative while the slot
/// overlaps the visible area, `.infinity` when it cannot be seen at all (hidden, detached). An
/// infinite distance is no information and changes nothing: a hidden slot was not scrolled away.
internal struct AUSlotDistanceZones: Equatable {

    enum Edge: Equatable {
        /// The slot is farther than the clear distance and has something to clear. Once per
        /// arming: the owner rebuilds the slot (and with it this machine) when it acts on it.
        case exceededClear
        /// The slot came back within the return distance after having been within it and then
        /// beyond it. Its first approach is not a return: an ad prefetched below the fold and then
        /// scrolled to has not been away.
        case returned
        /// The slot moved beyond the return distance again; a return still waiting no longer applies.
        case leftReturn
    }

    private enum Position: Equatable {
        /// No distance within the return distance seen yet.
        case approaching
        case within
        /// Beyond the return distance after having been within it.
        case away
    }

    let returnDistance: CGFloat
    /// `nil` disables `exceededClear`.
    let clearDistance: CGFloat?

    /// Whether the slot has something worth clearing (an auction started or a creative shown).
    /// The owner arms it; `exceededClear` disarms it.
    private(set) var clearArmed = false
    private var position = Position.approaching

    init(returnDistance: CGFloat, clearDistance: CGFloat?) {
        self.returnDistance = max(0, returnDistance)
        self.clearDistance = clearDistance
    }

    mutating func armClear() {
        clearArmed = true
    }

    /// A new creative is showing. Its own first approach is not a return either: a slot within the
    /// return distance stays within, one away waits for its next first entry.
    mutating func creativeLoaded() {
        if position == .away { position = .approaching }
    }

    /// Feeds one measurement; returns the edges it crosses, in order.
    mutating func update(distance: CGFloat) -> [Edge] {
        guard distance.isFinite else { return [] }
        var edges: [Edge] = []
        if distance <= returnDistance {
            if position == .away { edges.append(.returned) }
            position = .within
        } else if position == .within {
            position = .away
            edges.append(.leftReturn)
        }
        if clearArmed, let clearDistance, distance > clearDistance {
            clearArmed = false
            edges.append(.exceededClear)
        }
        return edges
    }
}

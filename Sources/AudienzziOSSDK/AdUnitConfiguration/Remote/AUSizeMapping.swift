//
//  AUSizeMapping.swift
//  AudienzziOSSDK
//

import UIKit

/// Picks the `config.sizeMapping` rule for the space a slot has (same measurement as
/// ``AUSizeFitFilter``: slot width and window height, in points = dp). Runs before the fit filter.
internal enum AUSizeMapping {
    /// By `minWidthDp`, descending (stable). The SDK does not trust the order it receives.
    static func sorted(_ rules: [RemoteAdConfiguration.SizeMappingRule]) -> [RemoteAdConfiguration.SizeMappingRule] {
        rules.enumerated()
            .sorted { $0.element.minWidthDp != $1.element.minWidthDp
                ? $0.element.minWidthDp > $1.element.minWidthDp : $0.offset < $1.offset }
            .map(\.element)
    }

    /// The first rule (widest first) with `width >= minWidthDp` and, if set,
    /// `viewportHeight >= minHeightDp`; `nil` when none matches.
    static func match(
        _ rules: [RemoteAdConfiguration.SizeMappingRule]?,
        space: AUSizeFitFilter.Space
    ) -> RemoteAdConfiguration.SizeMappingRule? {
        guard let rules else { return nil }
        return sorted(rules).first { rule in
            space.width >= CGFloat(rule.minWidthDp)
                && rule.minHeightDp.map { space.viewportHeight >= CGFloat($0) } ?? true
        }
    }
}

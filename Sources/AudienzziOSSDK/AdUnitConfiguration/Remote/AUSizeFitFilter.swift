//
//  AUSizeFitFilter.swift
//  AudienzziOSSDK
//

import UIKit

/// Keeps only the configured ad sizes that fit the space a slot actually has (ad config
/// `config.fitFilter`). All values are in points (= dp).
///
/// A size is kept when it is no wider than the slot and, with `maxHeightRatio`, no taller than that
/// share of the viewport height. `minWidthRatio` then drops sizes narrower than that share of the
/// slot width, but only when at least one wider size remains, so a small fallback stays when it is
/// the only thing that fits. The order of the configured list is kept.
///
/// GAM and Prebid lists are filtered separately. Nothing here enlarges a list: with the filter off
/// (or nothing to measure) the configured sizes are returned unchanged.
internal enum AUSizeFitFilter {
    /// The space the slot has: its own width and the height of the screen area it is shown in.
    struct Space: Equatable {
        let width: CGFloat
        let viewportHeight: CGFloat
    }

    static func filter(
        _ sizes: [String],
        settings: RemoteAdConfiguration.FitFilter?,
        space: Space
    ) -> [String] {
        guard let settings, space.width > 0 else { return sizes }
        let fitting = sizes.filter { string in
            guard let size = CGSize.from(string: string) else { return false }
            if size.width > space.width { return false }
            if let ratio = settings.maxHeightRatio, space.viewportHeight > 0,
               size.height > CGFloat(ratio) * space.viewportHeight {
                return false
            }
            return true
        }
        guard let minRatio = settings.minWidthRatio, minRatio > 0 else { return fitting }
        let wideEnough = fitting.filter { string in
            guard let size = CGSize.from(string: string) else { return false }
            return size.width >= CGFloat(minRatio) * space.width
        }
        return wideEnough.isEmpty ? fitting : wideEnough
    }

    /// The `au_bp` key-value: the slot width rounded down to 10 points, so reports can be split
    /// by the space ads had without one value per pixel.
    static func breakpointValue(for space: Space) -> String {
        String(Int(space.width / 10) * 10)
    }

    /// The space for a slot in `container`: the container's width once it is laid out, else the
    /// width of the screen the ad is shown on (its window, else the main screen); the height of
    /// that window (split view and Stage Manager included), else of the main screen.
    /// `ignoringWidth`: a container width equal to this (the shown creative's width, which a
    /// container without a host-set width takes) is not a slot width; the window's is used instead.
    @MainActor
    static func space(container: UIView, rootViewController: UIViewController,
                      ignoringWidth: CGFloat? = nil) -> Space {
        let window = container.window ?? rootViewController.view.window
        let screenBounds = window?.bounds ?? UIScreen.main.bounds
        let own = container.bounds.width
        let width = own > 0 && own != ignoringWidth ? own : screenBounds.width
        return Space(width: width, viewportHeight: screenBounds.height)
    }

    /// The size of the window the slot is shown in (else the main screen).
    @MainActor
    static func windowSize(container: UIView, rootViewController: UIViewController) -> CGSize {
        (container.window ?? rootViewController.view.window)?.bounds.size ?? UIScreen.main.bounds.size
    }
}

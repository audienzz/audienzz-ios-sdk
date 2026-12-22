//
//  RemoteAdConfiguration.swift
//  AudienzziOSSDK
//
//  Created by Maksym Ovcharuk on 28.10.2025.
//

import Foundation

public struct RemoteAdConfiguration: Codable {
    public struct Config: Codable {
        public let adType: String
        /// Seconds between auto-refresh cycles. `nil` when absent or null in the remote payload.
        public let refreshTimeSeconds: Int?
        /// Prefetch margin in points, from the backend's `prefetchDistanceDp` — the key every
        /// platform reads (a dp and a pt are the same density-independent unit). `nil` when absent
        /// or null in the remote payload.
        public let prefetchDistancePt: Int?
        /// Whether the banner defers its auction until it approaches the viewport.
        /// `nil` when absent or null in the remote payload; the SDK default applies
        /// (see `AURemoteConfigBannerView.defaultLazyLoad`).
        public let lazyLoad: Bool?
        /// Reserved height (points) for the sticky ad wrapper. `nil` falls back to the SDK default (600).
        public let stickyMaxHeight: Int?
        /// Y offset (points) from the scroll viewport top where the sticky ad should pin.
        /// `nil` falls back to the scroll view's safe-area inset.
        public let stickyTopOffset: Int?
        /// Gallery ads: how many pages before the reader reaches it a slot requests its ad. A
        /// non-negative whole number, else `nil` (absent, negative, fractional or not a number), and
        /// `AUGalleryAds` then uses its default. Read leniently, so a malformed value cannot drop the
        /// whole ad config.
        public let preloadDistancePages: Int?
        /// Gallery ads: reload the slot's ad when the reader comes back to the gallery (an article
        /// closed, the app back from the background), like every other banner. `true` only for a
        /// JSON boolean `true`; off (the default), a gallery ad is kept across leaving and returning.
        public let refreshOnBack: Bool
        /// Whether the banner is sized to the Prebid creative when the GAM creative that served it
        /// has another size. `nil` falls back to on. See `AUBannerView.resizeToPrebidCreative`.
        public let resizeToPrebidCreative: Bool?
        /// Clear distance in points, from the backend's `clearDistanceDp`. A slot that gets farther
        /// than this from the visible area loses its ad (the GAM view is destroyed, which ends OMID)
        /// but keeps its size, and auctions again in the same slot when it comes back within the
        /// prefetch distance. A non-negative number, else `nil` (off). Read leniently.
        public let clearDistancePt: Int?
        /// A slot that still shows its ad refreshes when it comes back, if the ad is at least this
        /// many seconds old. A non-negative number, else `nil` (off). Read leniently.
        public let refreshOnReturnMinSeconds: Double?
        /// The distance in points, from the backend's `refreshOnReturnDistanceDp`, that counts as
        /// "back" for ``refreshOnReturnMinSeconds``: `0` means on screen. A non-negative number, else
        /// `nil`, and then the effective prefetch distance applies. Read leniently.
        public let refreshOnReturnDistancePt: Int?
        /// Fit filter: keep only the sizes that fit the slot (see ``AUSizeFitFilter``). `nil` when
        /// absent or malformed: all configured sizes are requested, as before. Read leniently.
        public let fitFilter: FitFilter?
        /// Size mapping: per-breakpoint GAM and Prebid size lists (see ``AUSizeMapping``), sorted by
        /// `minWidthDp`, descending. `nil` when absent, empty or with no valid rule. Read leniently.
        public let sizeMapping: [SizeMappingRule]?

        /// Explicit so the one backend key is used for decoding AND for the local cache, which
        /// re-encodes this struct. iOS alone read `prefetchDistancePt`, so a margin the backend
        /// set for every platform would have reached Android, Flutter and React Native only.
        private enum CodingKeys: String, CodingKey {
            case adType, refreshTimeSeconds, lazyLoad, stickyMaxHeight, stickyTopOffset
            case preloadDistancePages, refreshOnBack
            case resizeToPrebidCreative
            case prefetchDistancePt = "prefetchDistanceDp"
            case clearDistancePt = "clearDistanceDp"
            case refreshOnReturnMinSeconds
            case refreshOnReturnDistancePt = "refreshOnReturnDistanceDp"
            case fitFilter
            case sizeMapping
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            adType = try container.decode(String.self, forKey: .adType)
            // decodeIfPresent returns nil for both absent keys and JSON null,
            // so callers apply a default via the nil-coalescing operator.
            refreshTimeSeconds = try container.decodeIfPresent(Int.self, forKey: .refreshTimeSeconds)
            prefetchDistancePt = try container.decodeIfPresent(Int.self, forKey: .prefetchDistancePt)
            lazyLoad = try container.decodeIfPresent(Bool.self, forKey: .lazyLoad)
            stickyMaxHeight = try container.decodeIfPresent(Int.self, forKey: .stickyMaxHeight)
            stickyTopOffset = try container.decodeIfPresent(Int.self, forKey: .stickyTopOffset)
            let distance = (try? container.decodeIfPresent(Double.self, forKey: .preloadDistancePages)) ?? nil
            if let distance, distance >= 0, distance == distance.rounded(), distance <= Double(Int32.max) {
                preloadDistancePages = Int(distance)
            } else {
                preloadDistancePages = nil
            }
            refreshOnBack = ((try? container.decodeIfPresent(Bool.self, forKey: .refreshOnBack)) ?? nil) ?? false
            resizeToPrebidCreative = try container.decodeIfPresent(Bool.self, forKey: .resizeToPrebidCreative)
            clearDistancePt = Self.lenientNonNegative(container, .clearDistancePt).map { Int($0) }
            refreshOnReturnMinSeconds = Self.lenientNonNegative(container, .refreshOnReturnMinSeconds)
            refreshOnReturnDistancePt = Self.lenientNonNegative(container, .refreshOnReturnDistancePt)
                .map { Int($0) }
            fitFilter = (try? container.decodeIfPresent(FitFilter.self, forKey: .fitFilter)) ?? nil
            let rules = ((try? container.decodeIfPresent([LenientRule].self, forKey: .sizeMapping)) ?? nil)?
                .compactMap(\.rule)
            sizeMapping = rules.flatMap { $0.isEmpty ? nil : AUSizeMapping.sorted($0) }
        }

        /// A finite, non-negative JSON number; anything else (absent, null, negative, a string, a
        /// boolean) is `nil`, so a malformed value cannot drop the whole ad config. Distances are
        /// truncated to whole points by the callers.
        private static func lenientNonNegative(
            _ container: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys
        ) -> Double? {
            guard let value = (try? container.decodeIfPresent(Double.self, forKey: key)) ?? nil,
                  value.isFinite, value >= 0, value <= Double(Int32.max) else { return nil }
            return value
        }
    }

    /// The backend sends this block only for a banner with the fit filter on; its presence is the
    /// switch. A ratio outside its range (or not a number) is dropped, which turns that one check
    /// off instead of failing the config.
    public struct FitFilter: Codable, Equatable {
        /// A size is kept only if its height is at most this share of the viewport height. (0, 1].
        public let maxHeightRatio: Double?
        /// Sizes narrower than this share of the slot width are dropped, as long as a wider one
        /// remains. [0, 1).
        public let minWidthRatio: Double?

        public init(maxHeightRatio: Double?, minWidthRatio: Double?) {
            self.maxHeightRatio = maxHeightRatio
            self.minWidthRatio = minWidthRatio
        }

        private enum CodingKeys: String, CodingKey {
            case maxHeightRatio, minWidthRatio
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let maxHeight = (try? container.decodeIfPresent(Double.self, forKey: .maxHeightRatio)) ?? nil
            let minWidth = (try? container.decodeIfPresent(Double.self, forKey: .minWidthRatio)) ?? nil
            maxHeightRatio = maxHeight.flatMap { $0 > 0 && $0 <= 1 ? $0 : nil }
            minWidthRatio = minWidth.flatMap { $0 >= 0 && $0 < 1 ? $0 : nil }
        }
    }

    /// One `config.sizeMapping` rule: from `minWidthDp` slot width (and, with `minHeightDp`, that
    /// window height) on, these lists replace the top-level GAM and Prebid sizes. An empty list
    /// means none of that kind for the request.
    public struct SizeMappingRule: Codable, Equatable {
        public let minWidthDp: Int
        public let minHeightDp: Int?
        public let googleAdSizes: [String]
        public let prebidAdSizes: [String]

        public init(minWidthDp: Int, minHeightDp: Int? = nil, googleAdSizes: [String], prebidAdSizes: [String]) {
            self.minWidthDp = minWidthDp
            self.minHeightDp = minHeightDp
            self.googleAdSizes = googleAdSizes
            self.prebidAdSizes = prebidAdSizes
        }

        private enum CodingKeys: String, CodingKey {
            case minWidthDp, minHeightDp, googleAdSizes, prebidAdSizes
        }

        /// Throws for a malformed rule (a non-integer or negative `minWidthDp`, a `minHeightDp`
        /// that is present but not a positive integer, or no valid size in either list); an
        /// unparsable size inside a list is dropped.
        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let minWidth = try container.decode(Int.self, forKey: .minWidthDp)
            guard minWidth >= 0 else {
                throw DecodingError.dataCorruptedError(forKey: .minWidthDp, in: container,
                                                       debugDescription: "negative minWidthDp")
            }
            var minHeight: Int?
            if container.contains(.minHeightDp), try !container.decodeNil(forKey: .minHeightDp) {
                let value = try container.decode(Int.self, forKey: .minHeightDp)
                guard value > 0 else {
                    throw DecodingError.dataCorruptedError(forKey: .minHeightDp, in: container,
                                                           debugDescription: "minHeightDp must be > 0")
                }
                minHeight = value
            }
            let google = Self.validSizes(container, .googleAdSizes)
            let prebid = Self.validSizes(container, .prebidAdSizes)
            guard !google.isEmpty || !prebid.isEmpty else {
                throw DecodingError.dataCorruptedError(forKey: .googleAdSizes, in: container,
                                                       debugDescription: "no valid size")
            }
            minWidthDp = minWidth
            minHeightDp = minHeight
            googleAdSizes = google
            prebidAdSizes = prebid
        }

        /// The `"WxH"` strings with both numbers positive integers; anything else is dropped.
        private static func validSizes(_ container: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> [String] {
            let raw = ((try? container.decodeIfPresent([LenientString].self, forKey: key)) ?? nil) ?? []
            return raw.compactMap(\.value).filter { string in
                let parts = string.split(separator: "x", omittingEmptySubsequences: false)
                guard parts.count == 2, let w = Int(parts[0]), let h = Int(parts[1]) else { return false }
                return w > 0 && h > 0
            }
        }
    }

    /// Decodes one array element without failing the array.
    private struct LenientRule: Decodable {
        let rule: SizeMappingRule?
        init(from decoder: Decoder) throws { rule = try? SizeMappingRule(from: decoder) }
    }

    private struct LenientString: Decodable {
        let value: String?
        init(from decoder: Decoder) throws { value = try? decoder.singleValueContainer().decode(String.self) }
    }

    public enum WidthStrategy: String, Codable {
        case fullWidth = "FULL_WIDTH"
        case custom = "CUSTOM"
    }

    public struct GamConfig: Codable {
        public let adUnitPath: String
        /// `internal(set)` so the banner can request a fit-filtered copy (``AUSizeFitFilter``).
        public internal(set) var adSizes: [String]
        public let adaptiveBannerConfig: AdaptiveBannerConfig?
        /// Also ask GAM for the fluid size, next to ``adSizes``: full slot width, height set by the
        /// creative (e.g. a fluid GAM native style). Prebid is unaffected and keeps bidding on
        /// `prebidConfig.adSizes`. `false` when absent or not a JSON boolean.
        public let includeFluid: Bool

        private enum CodingKeys: String, CodingKey {
            case adUnitPath, adSizes, adaptiveBannerConfig, includeFluid
        }

        /// `includeFluid` is read leniently, like `prebidConfig.format`: a strict decode that met a
        /// string there would throw and cost the publisher every ad config.
        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            adUnitPath = try container.decode(String.self, forKey: .adUnitPath)
            adSizes = try container.decode([String].self, forKey: .adSizes)
            adaptiveBannerConfig = try container.decodeIfPresent(
                AdaptiveBannerConfig.self, forKey: .adaptiveBannerConfig
            )
            includeFluid = ((try? container.decodeIfPresent(Bool.self, forKey: .includeFluid)) ?? nil) ?? false
        }

        public struct AdaptiveBannerConfig: Codable {
            public let enabled: Bool
            public let type: String?
            public let widthStrategy: WidthStrategy?
            public let customWidth: CGFloat?
            public let maxHeight: CGFloat?
            public let orientationHandling: String?
            public let includeReservationSizes: Bool?
        }
    }

    public struct PrebidConfig: Codable {
        public let placementId: String
        /// `internal(set)` so the banner can request a fit-filtered copy (``AUSizeFitFilter``).
        public internal(set) var adSizes: [String]
        /// Interstitials: the media formats the bid request asks for — `banner`, `video` or
        /// `bannerAndVideo`. The raw backend value; `AUInterstitialCapabilities` validates it.
        /// `nil` when absent or not a string.
        public let format: String?
        /// Interstitials: the OpenRTB API framework ids the impression advertises. Only integral
        /// numbers are kept; `nil` when absent or not an array. Validated like ``format``.
        public let apis: [Int]?

        private enum CodingKeys: String, CodingKey {
            case placementId, adSizes, format, apis
        }

        /// Both interstitial fields are read leniently. A strict decode that met, say, a string in
        /// `apis` threw, and one malformed field cost the publisher every ad config — banners too.
        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            placementId = try container.decode(String.self, forKey: .placementId)
            adSizes = try container.decode([String].self, forKey: .adSizes)
            format = (try? container.decodeIfPresent(String.self, forKey: .format)) ?? nil
            apis = (try? container.decodeIfPresent([LossyInteger].self, forKey: .apis))?
                .map { $0.value }
                .compactMap { $0 }
        }
    }

    /// One element of a number array that may hold anything: an integral JSON number (`3` or
    /// `3.0`) decodes to its value, everything else — strings, booleans, fractions — to `nil`.
    private struct LossyInteger: Decodable {
        let value: Int?

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let number = try? container.decode(Double.self),
               number.rounded() == number, abs(number) <= Double(Int32.max) {
                value = Int(number)
            } else {
                value = nil
            }
        }
    }
    
    /// Anchor ad settings (prototype; the backend field does not exist yet). Every value is
    /// optional; publisher-set values on `AUAnchoredBannerView` win.
    public struct AnchorConfig: Codable {
        public struct ColorPair: Codable {
            public let light: String?
            public let dark: String?
        }
        public struct Colors: Codable {
            public let background: ColorPair?
            public let hairline: ColorPair?
            public let tab: ColorPair?
            public let icon: ColorPair?
        }
        /// `BOTTOM` / `TOP`
        public let position: String?
        /// `NONE` / `COLLAPSE` / `CLOSE`
        public let control: String?
        public let collapsible: Bool?
        /// Expanded collapsible ads per ad config and app session; `nil`/`0` = no cap.
        public let collapsibleMaxPerSession: Int?
        /// Minimum seconds between two expanded collapsible ads; `nil`/`0` = no minimum.
        public let collapsibleMinIntervalSeconds: Int?
        public let colors: Colors?
        /// How long a closed anchor stays hidden: `SESSION` (default, until app restart),
        /// `PAGE` (until the anchor is attached again, e.g. next screen), or a duration
        /// `<n>m` / `<n>h` / `<n>d` that survives app restarts.
        public let closeDuration: String?
        /// Show the anchor only after the user scrolled this many points (the SDK finds the
        /// scroll view itself). Absent = no scroll condition.
        public let showAfterScrollPoints: Double?
        /// Show the anchor only after this many seconds on the screen. Absent = no delay.
        /// With both conditions set, whichever happens first shows the anchor.
        public let showAfterSeconds: Double?
    }

    public let id: String
    public let config: Config
    public internal(set) var gamConfig: GamConfig
    public internal(set) var prebidConfig: PrebidConfig
    /// Read leniently: a malformed block must not drop the whole ad config.
    public let anchorConfig: AnchorConfig?
    /// Key-values for this placement, e.g. `{"position": "wideboard_3"}` or
    /// `{"position": ["a", "b"]}`, sent with every auction of an ad built from this config (GAM
    /// and Prebid; see ``AUSlotTargeting``). Entries that are not a string or a list of strings are
    /// dropped; a malformed field never fails the config.
    public let targeting: [String: [String]]?
    /// Per-slot switches for the optional mediation partners (proposed backend contract), e.g.
    /// `{"teads": {"enabled": false}}`. Read leniently: a malformed block never fails the config.
    public let mediation: [String: MediationPartnerConfig]?

    /// One partner's entry in `mediation`.
    public struct MediationPartnerConfig: Codable {
        /// `false` switches the partner off for the slot; `nil` (absent, or not a boolean) is on.
        public let enabled: Bool?

        private enum CodingKeys: String, CodingKey { case enabled }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            enabled = try? container.decodeIfPresent(Bool.self, forKey: .enabled)
        }
    }

    /// `mediation.<partner>.enabled`, or `nil` when the ad config does not say. `nil` counts as on:
    /// the app linking the partner's module is the opt-in, the ad config only switches a slot off.
    public func mediationEnabled(_ partner: String) -> Bool? {
        mediation?[partner]?.enabled
    }

    private enum CodingKeys: String, CodingKey {
        case id, config, gamConfig, prebidConfig, targeting, anchorConfig, mediation
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        
        if let idString = try? container.decode(String.self, forKey: .id) {
            self.id = idString
        } else if let idInt = try? container.decode(Int.self, forKey: .id) {
            self.id = String(idInt)
        } else {
            throw DecodingError.typeMismatch(
                String.self,
                DecodingError.Context(codingPath: container.codingPath,
                                      debugDescription: "Expected String or Int for id")
            )
        }
        
        self.config = try container.decode(Config.self, forKey: .config)
        self.gamConfig = try container.decode(GamConfig.self, forKey: .gamConfig)
        self.prebidConfig = try container.decode(PrebidConfig.self, forKey: .prebidConfig)
        self.anchorConfig = (try? container.decodeIfPresent(AnchorConfig.self, forKey: .anchorConfig)) ?? nil
        let targeting = (try? container.decodeIfPresent([String: LossyStrings].self, forKey: .targeting))?
            .compactMapValues { $0.values.isEmpty ? nil : $0.values }
        self.targeting = targeting?.isEmpty == false ? targeting : nil
        let mediation = (try? container.decodeIfPresent([String: LossyMediationPartner].self, forKey: .mediation))?
            .compactMapValues(\.config)
        self.mediation = mediation?.isEmpty == false ? mediation : nil
    }

    /// A partner entry that is not an object becomes `nil` instead of failing the block.
    private struct LossyMediationPartner: Decodable {
        let config: MediationPartnerConfig?

        init(from decoder: Decoder) throws {
            config = try? MediationPartnerConfig(from: decoder)
        }
    }

    /// A string or a list of strings; anything else (and non-string list items) becomes empty.
    private struct LossyStrings: Decodable {
        let values: [String]

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let value = try? container.decode(String.self) {
                values = [value]
            } else if let list = try? container.decode([LossyString].self) {
                values = list.compactMap(\.value)
            } else {
                values = []
            }
        }
    }

    private struct LossyString: Decodable {
        let value: String?

        init(from decoder: Decoder) throws {
            value = try? decoder.singleValueContainer().decode(String.self)
        }
    }
}

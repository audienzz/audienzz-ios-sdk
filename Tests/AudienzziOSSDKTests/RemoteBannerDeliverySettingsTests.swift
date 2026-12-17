import XCTest
import UIKit
@testable import AudienzziOSSDK

/// Lazy loading and the prefetch margin of a remote-config banner are backend-driven only: the ad
/// config's `lazyLoad` and `prefetchDistanceDp`, else the SDK defaults. There is no publisher
/// override, so one placement behaves the same in every app and on every platform.
@MainActor
final class RemoteBannerDeliverySettingsTests: AudienzzLifecycleTestCase {

    private var container: UIView!
    private var host: UIViewController!

    /// `unconfigured` deliberately omits both keys, so it exercises the SDK defaults.
    private static let configJSON = """
    [{
      "id": "unconfigured",
      "config": { "adType": "banner", "refreshTimeSeconds": 30 },
      "gamConfig": { "adUnitPath": "/1234/unit", "adSizes": ["320x50"] },
      "prebidConfig": { "placementId": "placement", "adSizes": ["320x50"] }
    },
    {
      "id": "configured-eager",
      "config": { "adType": "banner", "refreshTimeSeconds": 30, "lazyLoad": false },
      "gamConfig": { "adUnitPath": "/1234/unit", "adSizes": ["320x50"] },
      "prebidConfig": { "placementId": "placement", "adSizes": ["320x50"] }
    },
    {
      "id": "configured-lazy",
      "config": { "adType": "banner", "refreshTimeSeconds": 30, "lazyLoad": true, "prefetchDistanceDp": 600 },
      "gamConfig": { "adUnitPath": "/1234/unit", "adSizes": ["320x50"] },
      "prebidConfig": { "placementId": "placement", "adSizes": ["320x50"] }
    }]
    """

    override func setUp() {
        super.setUp()
        MainActor.assumeIsolated {
            do {
                let configs = try JSONDecoder().decode([RemoteAdConfiguration].self,
                                                       from: Data(Self.configJSON.utf8))
                AudienzzRemoteConfig.shared.setAdUnitConfigsForTesting(configs)
            } catch {
                XCTFail("fixture does not decode: \(error)")
            }
            host = UIViewController()
            container = UIView()
            host.view.addSubview(container)
            let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
            window.rootViewController = host
            window.isHidden = false
        }
    }

    override func tearDown() {
        MainActor.assumeIsolated {
            AudienzzRemoteConfig.shared.setAdUnitConfigsForTesting(nil)
        }
        super.tearDown()
    }

    private func config(_ id: String) -> RemoteAdConfiguration {
        guard let config = AudienzzRemoteConfig.shared.remoteConfig(for: id) else {
            fatalError("fixture \(id) missing")
        }
        return config
    }

    private func banner() -> AUBannerView? {
        container.subviews.compactMap { $0 as? AUBannerView }.first
    }

    // MARK: - Resolution precedence

    func testAnAdConfigThatSaysNothingGetsTheSdkDefaults() {
        let view = AURemoteConfigBannerView(adConfigId: "unconfigured")
        XCTAssertTrue(view.resolvedLazyLoad(for: config("unconfigured")),
                      "remote-config banners wait for the viewport unless something asks otherwise")
        XCTAssertEqual(view.resolvedPrefetchMarginPoints(for: config("unconfigured")), 200,
                       "no prefetch distance means 200 pt, as in every released SDK")
    }

    func testTheAdConfigOverridesTheSdkDefaults() {
        let view = AURemoteConfigBannerView(adConfigId: "configured-lazy")
        XCTAssertTrue(view.resolvedLazyLoad(for: config("configured-lazy")))
        XCTAssertEqual(view.resolvedPrefetchMarginPoints(for: config("configured-lazy")), 600)
    }

    // MARK: - The resolved values reach the banner

    func testTheAdConfigSettingsAreAppliedToTheBannerThatIsBuilt() {
        let view = AURemoteConfigBannerView(adConfigId: "configured-lazy")
        view.load(in: container, size: CGSize(width: 320, height: 50), rootViewController: host)

        let built = banner()
        XCTAssertNotNil(built, "a banner should have been built")
        XCTAssertTrue(built?.isLazyLoad == true, "the ad config asked for lazy loading")
        XCTAssertEqual(built?.prefetchMarginPoints, 600)
    }

    func testAnUnconfiguredPlacementBuildsALazyBanner() {
        let view = AURemoteConfigBannerView(adConfigId: "unconfigured")
        view.load(in: container, size: CGSize(width: 320, height: 50), rootViewController: host)
        XCTAssertTrue(banner()?.isLazyLoad ?? false,
                      "with nothing configured the banner must wait for the viewport")
    }

    func testAnAdConfigCanStillChooseEagerLoading() {
        let view = AURemoteConfigBannerView(adConfigId: "configured-eager")
        view.load(in: container, size: CGSize(width: 320, height: 50), rootViewController: host)
        XCTAssertFalse(banner()?.isLazyLoad ?? true,
                       "a placement must be switchable to eager from the backend alone")
    }

    func testBackendRefreshSecondsReachTheBuiltBannerAndMissingMeansNoRefresh() throws {
        for (field, expected) in [("", 0.0), (", \"refreshTimeSeconds\": null", 0),
                                  (", \"refreshTimeSeconds\": 10", 10_000),
                                  (", \"refreshTimeSeconds\": 17", 17_000),
                                  (", \"refreshTimeSeconds\": 5", 5_000),
                                  (", \"refreshTimeSeconds\": 600", 600_000),
                                  (", \"refreshTimeSeconds\": 0", 0),
                                  (", \"refreshTimeSeconds\": -1", 0)] {
            let config = try Self.decodeConfig("{\"adType\": \"banner\"\(field)}")
            AudienzzRemoteConfig.shared.setAdUnitConfigsForTesting([config])
            let remote = AURemoteConfigBannerView(adConfigId: "x")
            remote.load(in: container, size: CGSize(width: 320, height: 50), rootViewController: host)
            let built = try XCTUnwrap(banner())
            XCTAssertEqual(built.refreshController.intervalMillis, expected, field)
            remote.destroy()
        }
    }

    // MARK: - A changed setting is not coalesced away

    func testARefreshedAdConfigThatChangesASettingReplacesTheBanner() throws {
        let view = AURemoteConfigBannerView(adConfigId: "unconfigured")
        let size = CGSize(width: 320, height: 50)
        view.load(in: container, size: size, rootViewController: host)
        let first = banner()
        XCTAssertEqual(first?.isLazyLoad, true)

        // Same container, same size — identical in every respect except the backend's setting.
        let refreshed = try JSONDecoder().decode([RemoteAdConfiguration].self, from: Data("""
        [{"id": "unconfigured",
          "config": { "adType": "banner", "refreshTimeSeconds": 30, "lazyLoad": false },
          "gamConfig": { "adUnitPath": "/1234/unit", "adSizes": ["320x50"] },
          "prebidConfig": { "placementId": "placement", "adSizes": ["320x50"] }}]
        """.utf8))
        AudienzzRemoteConfig.shared.setAdUnitConfigsForTesting(refreshed)
        view.load(in: container, size: size, rootViewController: host)

        let second = banner()
        XCTAssertNotNil(second)
        XCTAssertFalse(second === first, "the load must not be coalesced into the old banner")
        XCTAssertEqual(second?.isLazyLoad, false)
        XCTAssertEqual(container.subviews.compactMap { $0 as? AUBannerView }.count, 1,
                       "the predecessor must be retired, not left alongside")
    }

    func testAnIdenticalReloadIsStillCoalesced() {
        let view = AURemoteConfigBannerView(adConfigId: "unconfigured")
        let size = CGSize(width: 320, height: 50)
        view.load(in: container, size: size, rootViewController: host)
        let first = banner()
        view.load(in: container, size: size, rootViewController: host)
        XCTAssertTrue(banner() === first, "nothing changed, so the banner must be reused")
    }

    // MARK: - The backend payload

    private static func decodeConfig(_ config: String) throws -> RemoteAdConfiguration {
        let json = """
        {"id": "x", "config": \(config),
         "gamConfig": {"adUnitPath": "/1234/unit", "adSizes": ["320x50"]},
         "prebidConfig": {"placementId": "placement", "adSizes": ["320x50"]}}
        """
        return try JSONDecoder().decode(RemoteAdConfiguration.self, from: Data(json.utf8))
    }

    /// The backend sends one key for every platform. Android, Flutter and React Native read
    /// `prefetchDistanceDp`; iOS read `prefetchDistancePt`, so a margin set in the backend
    /// silently never reached iOS.
    func testDeliverySettingsDecodeFromTheKeysEveryPlatformReads() throws {
        let decoded = try Self.decodeConfig(
            #"{"adType": "banner", "lazyLoad": false, "prefetchDistanceDp": 50}"#)
        XCTAssertEqual(decoded.config.prefetchDistancePt, 50)
        XCTAssertEqual(decoded.config.lazyLoad, false)
    }

    func testTheOldIosOnlyKeyIsNotRead() throws {
        let decoded = try Self.decodeConfig(#"{"adType": "banner", "prefetchDistancePt": 50}"#)
        XCTAssertNil(decoded.config.prefetchDistancePt,
                     "one backend key for all platforms, not a second iOS-only one")
    }

    /// The 24h cache re-encodes the decoded struct; the margin must survive the round trip.
    func testTheMarginSurvivesTheLocalCache() throws {
        let decoded = try Self.decodeConfig(
            #"{"adType": "banner", "lazyLoad": true, "prefetchDistanceDp": 50}"#)
        let cached = try JSONDecoder().decode(RemoteAdConfiguration.self,
                                              from: JSONEncoder().encode(decoded))
        XCTAssertEqual(cached.config.prefetchDistancePt, 50)
        XCTAssertEqual(cached.config.lazyLoad, true)
    }

    // MARK: - Clear distance and refresh on return

    func testTheNewFieldsDecodeLeniently() throws {
        let decoded = try Self.decodeConfig(#"""
        {"adType": "banner", "clearDistanceDp": 2000, "refreshOnReturnMinSeconds": 10,
         "refreshOnReturnDistanceDp": 0}
        """#)
        XCTAssertEqual(decoded.config.clearDistancePt, 2000)
        XCTAssertEqual(decoded.config.refreshOnReturnMinSeconds, 10)
        XCTAssertEqual(decoded.config.refreshOnReturnDistancePt, 0)

        for raw in ["null", "-1", "\"2000\"", "true", "{}", "[]"] {
            let config = try Self.decodeConfig("""
            {"adType": "banner", "clearDistanceDp": \(raw), "refreshOnReturnMinSeconds": \(raw),
             "refreshOnReturnDistanceDp": \(raw)}
            """)
            XCTAssertNil(config.config.clearDistancePt, raw)
            XCTAssertNil(config.config.refreshOnReturnMinSeconds, raw)
            XCTAssertNil(config.config.refreshOnReturnDistancePt, raw)
            XCTAssertEqual(config.config.adType, "banner", "a malformed value costs nothing else: \(raw)")
        }
        let fractional = try Self.decodeConfig(
            #"{"adType": "banner", "clearDistanceDp": 1500.7, "refreshOnReturnMinSeconds": 2.5}"#)
        XCTAssertEqual(fractional.config.clearDistancePt, 1500)
        XCTAssertEqual(fractional.config.refreshOnReturnMinSeconds, 2.5)
        XCTAssertNil(try Self.decodeConfig(#"{"adType": "banner"}"#).config.clearDistancePt)
    }

    func testTheNewFieldsSurviveTheLocalCache() throws {
        let decoded = try Self.decodeConfig(#"""
        {"adType": "banner", "clearDistanceDp": 2000, "refreshOnReturnMinSeconds": 10,
         "refreshOnReturnDistanceDp": 0}
        """#)
        let cached = try JSONDecoder().decode(RemoteAdConfiguration.self, from: JSONEncoder().encode(decoded))
        XCTAssertEqual(cached.config.clearDistancePt, 2000)
        XCTAssertEqual(cached.config.refreshOnReturnMinSeconds, 10)
        XCTAssertEqual(cached.config.refreshOnReturnDistancePt, 0)
    }

    private func settings(_ config: String, gallery: Bool = false)
        throws -> AURemoteConfigBannerView.SlotDistanceSettings? {
        let view = AURemoteConfigBannerView(adConfigId: "x")
        view.galleryMode = gallery
        return view.resolvedSlotDistanceSettings(for: try Self.decodeConfig(config))
    }

    func testNothingConfiguredMeansNothingWatched() throws {
        XCTAssertNil(try settings(#"{"adType": "banner", "prefetchDistanceDp": 700}"#))
    }

    func testTheReturnDistanceDefaultsToTheEffectivePrefetchDistance() throws {
        let withPrefetch = try XCTUnwrap(try settings(
            #"{"adType": "banner", "prefetchDistanceDp": 700, "refreshOnReturnMinSeconds": 10}"#))
        XCTAssertEqual(withPrefetch.returnDistance, 700)
        XCTAssertNil(withPrefetch.clear)
        XCTAssertEqual(withPrefetch.refreshOnReturnMinSeconds, 10)

        let withoutPrefetch = try XCTUnwrap(try settings(
            #"{"adType": "banner", "refreshOnReturnMinSeconds": 10}"#))
        XCTAssertEqual(withoutPrefetch.prefetch, 200, "no prefetch distance means the 200 default")
        XCTAssertEqual(withoutPrefetch.returnDistance, 200)

        let noPrefetch = try XCTUnwrap(try settings(
            #"{"adType": "banner", "prefetchDistanceDp": 0, "refreshOnReturnMinSeconds": 10}"#))
        XCTAssertEqual(noPrefetch.prefetch, 0, "an explicit 0 turns prefetch off")
        XCTAssertEqual(noPrefetch.returnDistance, 0)

        let explicit = try XCTUnwrap(try settings(#"""
        {"adType": "banner", "prefetchDistanceDp": 700, "refreshOnReturnMinSeconds": 10,
         "refreshOnReturnDistanceDp": 0}
        """#))
        XCTAssertEqual(explicit.returnDistance, 0)
    }

    func testAClearDistanceMustLieBeyondPrefetchAndReturn() throws {
        var lines: [String] = []
        let oldEnabled = AUDiagnostics.isEnabled, oldSink = AUDiagnostics.sink
        AUDiagnostics.isEnabled = true
        AUDiagnostics.sink = { lines.append($0) }
        defer { AUDiagnostics.isEnabled = oldEnabled; AUDiagnostics.sink = oldSink }

        let valid = try settings(#"{"adType": "banner", "prefetchDistanceDp": 700, "clearDistanceDp": 2000}"#)
        XCTAssertEqual(valid?.clear, 2000)
        XCTAssertNil(valid?.refreshOnReturnMinSeconds)

        XCTAssertNil(try settings(#"{"adType": "banner", "prefetchDistanceDp": 700, "clearDistanceDp": 700}"#),
                     "not beyond the prefetch distance: the slot would load and clear at once")
        XCTAssertNil(try settings(#"""
        {"adType": "banner", "prefetchDistanceDp": 200, "clearDistanceDp": 1000,
         "refreshOnReturnDistanceDp": 1500}
        """#), "not beyond the return distance")
        let refreshOnly = try XCTUnwrap(try settings(#"""
        {"adType": "banner", "prefetchDistanceDp": 700, "clearDistanceDp": 500, "refreshOnReturnMinSeconds": 10}
        """#))
        XCTAssertNil(refreshOnly.clear, "an invalid clear distance leaves refresh on return working")
        XCTAssertEqual(refreshOnly.refreshOnReturnMinSeconds, 10)

        let view = AURemoteConfigBannerView(adConfigId: "x")
        _ = view.resolvedSlotDistanceSettings(
            for: try Self.decodeConfig(#"{"adType": "banner", "prefetchDistanceDp": 700, "clearDistanceDp": 700}"#),
            log: true)
        XCTAssertEqual(lines.filter { $0.hasPrefix("AUDZ slot config-invalid slot=x clearDistanceDp=700") }.count, 1,
                       "\(lines)")
    }

    func testOffForGalleriesAndNoClearForEagerPlacements() throws {
        let both = #"{"adType": "banner", "clearDistanceDp": 2000, "refreshOnReturnMinSeconds": 10}"#
        XCTAssertNotNil(try settings(both), "control")
        XCTAssertNil(try settings(both, gallery: true), "a gallery has its own page logic")

        let eager = try XCTUnwrap(try settings(
            #"{"adType": "banner", "lazyLoad": false, "clearDistanceDp": 2000, "refreshOnReturnMinSeconds": 10}"#))
        XCTAssertNil(eager.clear, "an eager placement would have nothing to bring a cleared ad back")
        XCTAssertEqual(eager.refreshOnReturnMinSeconds, 10, "refresh on return works without lazy loading")
        XCTAssertNil(try settings(#"{"adType": "banner", "lazyLoad": false, "clearDistanceDp": 2000}"#))
    }

    func testAChangedClearDistanceReplacesTheBanner() throws {
        let view = AURemoteConfigBannerView(adConfigId: "unconfigured")
        let size = CGSize(width: 320, height: 50)
        view.load(in: container, size: size, rootViewController: host)
        let first = banner()

        let refreshed = try JSONDecoder().decode([RemoteAdConfiguration].self, from: Data("""
        [{"id": "unconfigured",
          "config": { "adType": "banner", "refreshTimeSeconds": 30, "clearDistanceDp": 2000 },
          "gamConfig": { "adUnitPath": "/1234/unit", "adSizes": ["320x50"] },
          "prebidConfig": { "placementId": "placement", "adSizes": ["320x50"] }}]
        """.utf8))
        AudienzzRemoteConfig.shared.setAdUnitConfigsForTesting(refreshed)
        view.load(in: container, size: size, rootViewController: host)

        XCTAssertFalse(banner() === first)
        XCTAssertNotNil(banner()?.distanceObserver)
    }

    // MARK: - Scroll-aware loading (backend only, off by default)

    func testScrollAwareLoadingIsOffUnlessTheAdConfigTurnsItOn() throws {
        let view = AURemoteConfigBannerView(adConfigId: "x")
        let plain = try Self.decodeConfig(#"{"adType": "banner"}"#)
        XCTAssertFalse(view.resolvedScrollAwareLoading(for: plain))
        XCTAssertEqual(view.resolvedScrollMinDwellMillis(for: plain), 1_000)
        let on = try Self.decodeConfig(#"{"adType": "banner", "scrollAwareLoading": true, "scrollMinDwellMs": 1500}"#)
        XCTAssertTrue(view.resolvedScrollAwareLoading(for: on))
        XCTAssertEqual(view.resolvedScrollMinDwellMillis(for: on), 1_500)
        let zero = try Self.decodeConfig(#"{"adType": "banner", "scrollMinDwellMs": 0}"#)
        XCTAssertEqual(view.resolvedScrollMinDwellMillis(for: zero), 1_000, "a non-positive dwell falls back")
    }

    func testScrollAwareSettingsSurviveTheLocalCache() throws {
        let decoded = try Self.decodeConfig(#"{"adType": "banner", "scrollAwareLoading": true, "scrollMinDwellMs": 1200}"#)
        let cached = try JSONDecoder().decode(RemoteAdConfiguration.self, from: JSONEncoder().encode(decoded))
        XCTAssertEqual(cached.config.scrollAwareLoading, true)
        XCTAssertEqual(cached.config.scrollMinDwellMs, 1200)
    }

    func testScrollAwareSettingsReachTheBuiltBannerAndAChangeReplacesIt() throws {
        let off = try Self.decodeConfig(#"{"adType": "banner"}"#)
        AudienzzRemoteConfig.shared.setAdUnitConfigsForTesting([off])
        let view = AURemoteConfigBannerView(adConfigId: "x")
        let size = CGSize(width: 320, height: 50)
        view.load(in: container, size: size, rootViewController: host)
        let first = try XCTUnwrap(banner())
        XCTAssertFalse(first.scrollAwareLoading)

        let on = try Self.decodeConfig(#"{"adType": "banner", "scrollAwareLoading": true, "scrollMinDwellMs": 800}"#)
        AudienzzRemoteConfig.shared.setAdUnitConfigsForTesting([on])
        view.load(in: container, size: size, rootViewController: host)
        let second = try XCTUnwrap(banner())
        XCTAssertFalse(second === first, "a changed setting must not be coalesced into the old banner")
        XCTAssertTrue(second.scrollAwareLoading)
        XCTAssertEqual(second.scrollMinDwellMillis, 800)
    }
}

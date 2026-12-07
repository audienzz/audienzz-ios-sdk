//
//  AudienzzRemoteConfig.swift
//  AudienzziOSSDK
//
//  Created by Maksym Ovcharuk on 28.10.2025.
//

import Foundation

public enum AudienzzRemoteConfigError: Error {
    case missingRemoteUrl
    case missingRemotePublisherId
}

@objcMembers
public class AudienzzRemoteConfig: NSObject {
    public static let shared = AudienzzRemoteConfig()

    private let remoteConfigCache: RemoteConfigCache

    // MARK: - Properties

    // Exposed read-only: analytics reports it as `website_id`.
    private(set) var publisherId: String?
    private var remoteUrl: URL?

    private(set) var publisherConfig: RemotePublisherConfiguration? {
        didSet { AUAnalyticsBatchSettings.shared.applyBackendConfig(publisherConfig?.analyticsBatchSize) }
    }
    /// Posts ``Notification.Name.auAdUnitConfigsDidChange`` on the main thread, so a view that was
    /// set up before the first config arrived (an anchor attached at launch) can load then.
    private(set) var adUnitConfigs: [RemoteAdConfiguration]? {
        didSet {
            let post = { NotificationCenter.default.post(name: .auAdUnitConfigsDidChange, object: self) }
            if Thread.isMainThread { post() } else { DispatchQueue.main.async(execute: post) }
        }
    }

    private override init() {
        // Load cached configs synchronously so remoteConfig(for:) returns values
        // immediately on subsequent launches, before the async fetch completes.
        let cache = RemoteConfigCache()
        self.remoteConfigCache = cache
        self.adUnitConfigs = cache.load()
        self.publisherConfig = cache.load()
        super.init()
    }

    public func configureRemote(remoteUrl: URL, publisherId: String) {
        AUAnalyticsBatchSettings.shared.applyBackendConfig(nil)
        self.remoteUrl = remoteUrl
        self.publisherId = publisherId
    }

    public func fetchPublisherConfig() async throws {
        guard let remoteUrl else {
            AULogEvent.logDebug("Audienzz Remote Config missing remote url")
            throw AudienzzRemoteConfigError.missingRemoteUrl
        }

        guard let publisherId else {
            AULogEvent.logDebug("Audienzz Remote Config missing publisher ur")
            throw AudienzzRemoteConfigError.missingRemotePublisherId
        }

        AULogEvent.logDebug("Audienzz Remote Config started fetching new config")

        do {
            let publisherConfig = try await RemoteConfigFetcher.shared.fetchPublisherConfig(
                remoteUrl: remoteUrl,
                publisherId: publisherId
            )
            let adUnitConfigs = try await RemoteConfigFetcher.shared.fetchAdUnitConfigs(
                remoteUrl: remoteUrl,
                publisherId: publisherId
            )
            remoteConfigCache.save(publisherConfig: publisherConfig, adUnitConfigs: adUnitConfigs)

            self.publisherConfig = publisherConfig
            self.adUnitConfigs = adUnitConfigs

            AULogEvent.logDebug("Audienzz Remote Config finished fetching new config, using it")
        } catch {
            AULogEvent.logDebug("Audienzz Remote Config fetch failed: \(error)")

            adUnitConfigs = remoteConfigCache.load()
            publisherConfig = remoteConfigCache.load()

            if remoteConfigCache.isCacheValid() {
                AULogEvent.logDebug("Audienzz Remote Config using valid cached config")
            }

            if adUnitConfigs == nil {
                throw error
            }
            
            AULogEvent.logDebug("Audienzz Remote Config using stale cached config")
        }
    }

    public func remoteConfig(for adConfigId: String) -> RemoteAdConfiguration? {
        adUnitConfigs?.first(where: { $0.id == adConfigId })
    }

    /// Adds ad configs that were fetched outside the SDK, for bridges that fetch the publisher's
    /// configs themselves (the Flutter plugin does, in Dart) and then use a view that reads them
    /// here, such as `AUAnchoredBannerView`. `json` is the backend's ad config JSON: one object or
    /// an array. A config replaces the one with the same id; nothing is cached, and the SDK's own
    /// fetch (`fetchPublisherConfig`) replaces them all. Call on the main thread.
    ///
    /// - Returns: How many configs were added (0 when `json` holds none).
    @discardableResult
    @objc(registerAdConfigsWithJSON:)
    public func registerAdConfigs(json: Data) -> Int {
        let decoder = JSONDecoder()
        let configs: [RemoteAdConfiguration]
        if let list = try? decoder.decode([RemoteAdConfiguration].self, from: json) {
            configs = list
        } else if let one = try? decoder.decode(RemoteAdConfiguration.self, from: json) {
            configs = [one]
        } else {
            AULogEvent.logDebug("Audienzz Remote Config: registerAdConfigs got no ad configs")
            return 0
        }
        guard !configs.isEmpty else { return 0 }
        let ids = Set(configs.map(\.id))
        adUnitConfigs = (adUnitConfigs ?? []).filter { !ids.contains($0.id) } + configs
        return configs.count
    }

    /// Seeds the config store without a network fetch, so ad-unit behaviour can be tested against
    /// a real configuration. `nil` models the window before any config has arrived.
    @nonobjc internal func setAdUnitConfigsForTesting(_ configs: [RemoteAdConfiguration]?) {
        adUnitConfigs = configs
    }

    // MARK: - Sticky Wrapper Helpers (ObjC-visible)

    /// Returns the backend-configured sticky max-height for an ad config, or 600 if absent.
    /// Exposed to ObjC for use by the React Native bridge.
    @objc(stickyMaxHeightForAdConfigId:)
    public func stickyMaxHeight(for adConfigId: String) -> CGFloat {
        let remote = remoteConfig(for: adConfigId)?.config.stickyMaxHeight
        return remote.map { CGFloat($0) } ?? 600
    }

    /// Returns the backend-configured sticky top offset for an ad config, or 0 if absent.
    /// Exposed to ObjC for use by the React Native bridge.
    @objc(stickyTopOffsetForAdConfigId:)
    public func stickyTopOffset(for adConfigId: String) -> CGFloat {
        let remote = remoteConfig(for: adConfigId)?.config.stickyTopOffset
        return remote.map { CGFloat($0) } ?? 0
    }
}

extension Notification.Name {
    /// The ad-unit configs were replaced (fetch, cache fallback). Posted on the main thread.
    static let auAdUnitConfigsDidChange = Notification.Name("AUAdUnitConfigsDidChange")
}

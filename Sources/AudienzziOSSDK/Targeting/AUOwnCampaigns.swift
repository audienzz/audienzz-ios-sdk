import Foundation
import GoogleMobileAds

/// Own campaigns (publisher self-bookings and other Xandr line items with priority >= 17, or
/// roadblocks) have to serve even when GAM would not pick them: a zero-price one sends `hb_pb=0.00`
/// and loses to AdX, and a priced one can still fall below the GAM floor.
///
/// On web, htag removes these creatives from mediation via the same list. The SDK instead marks the
/// GAM request with `au_mediationExcl=1` when such a creative wins Xandr, whatever its price, so a
/// sponsorship line item in GAM targeting that key serves the Prebid creative above AdX and the
/// floors. All `hb_*` keys stay as they are.
///
/// The list is global (not per publisher): ws-appnexus-proxy serves it as a JSON array of Xandr
/// creative ids and rebuilds it every 30 minutes. It is kept in memory and in `UserDefaults` and
/// refreshed in the background; a missing or stale list only means the key is not sent, which is
/// exactly the behaviour before this existed.
///
/// Stock Prebid iOS does not expose the winning bid's creative id on the original API. The SDK reads
/// it from the raw Prebid Server response (`AUBidResponseCreatives`, fed by Prebid's event
/// delegate), matched by `hb_cache_id`; that usually takes milliseconds. Only when the response has
/// not arrived within `responseWait` is it read from the bid's Prebid cache entry
/// (`{"adm": …, "crid": …}`), the same entry the Prebid Universal Creative later renders from. Both
/// together are bounded by `lookupTimeout`; on any failure the GAM request goes out without the key.
///
/// A publisher config with `mediationExclEnabled: false` turns all of this off for that publisher:
/// no lookup, and the key is always cleared.
final class AUOwnCampaigns {
    static let shared = AUOwnCampaigns()

    static let key = "au_mediationExcl"
    static let value = "1"
    static let listURL = URL(string: "https://api.adnz.co/api/ws-appnexus-proxy/creatives/mediation-excluded")!

    static let refreshInterval: TimeInterval = 30 * 60
    static let retryInterval: TimeInterval = 5 * 60

    private static let xandrBidder = "appnexus"
    private static let idsDefaultsKey = "com.audienzz.ownCampaigns.ids"
    private static let fetchedAtDefaultsKey = "com.audienzz.ownCampaigns.fetchedAt"

    /// Upper bound on how long a GAM request waits for the cache lookup. The cache host differs
    /// from the Prebid Server host, so the first lookup pays a TLS handshake (~0.4 s measured to a
    /// non-local Xandr data centre); later ones reuse URLSession's connection.
    var lookupTimeout: TimeInterval = 1.0
    /// How long a Xandr win waits for its Prebid Server response before falling back to the cache
    /// request. Prebid hands the response over right after the auction completes, on a background
    /// queue, so it normally arrives within a few milliseconds of the completion.
    var responseWait: TimeInterval = 0.2
    /// Creative ids from the raw Prebid Server responses. Replaced in tests.
    var creatives = AUBidResponseCreatives.shared

    /// Fetches the list body; `nil` on failure. Replaced in tests.
    var fetchList: (@escaping (Data?) -> Void) -> Void
    /// Fetches a Prebid cache entry; `nil` on failure. Replaced in tests.
    var fetchCacheEntry: (URL, @escaping (Data?) -> Void) -> Void
    var now: () -> Date = Date.init

    private let lock = NSLock()
    private var ids: Set<String> = []
    private var fetchedAt: Date = .distantPast
    private var lastAttempt: Date = .distantPast
    private var fetchInFlight = false
    private let defaults: UserDefaults?

    init(defaults: UserDefaults? = .standard, session: URLSession = .shared) {
        self.defaults = defaults
        fetchList = { completion in
            var request = URLRequest(url: AUOwnCampaigns.listURL)
            request.timeoutInterval = 10
            session.dataTask(with: request) { data, response, _ in
                let ok = (response as? HTTPURLResponse).map { (200..<300).contains($0.statusCode) } ?? false
                completion(ok ? data : nil)
            }.resume()
        }
        fetchCacheEntry = { url, completion in
            var request = URLRequest(url: url)
            request.timeoutInterval = 2
            session.dataTask(with: request) { data, response, _ in
                let ok = (response as? HTTPURLResponse).map { (200..<300).contains($0.statusCode) } ?? false
                completion(ok ? data : nil)
            }.resume()
        }
        if let stored = defaults?.stringArray(forKey: Self.idsDefaultsKey) {
            ids = Set(stored)
            fetchedAt = defaults?.object(forKey: Self.fetchedAtDefaultsKey) as? Date ?? .distantPast
        }
    }

    // MARK: - List

    /// Starts a background refresh when the list is older than `refreshInterval`. Never blocks.
    func refreshIfStale() {
        lock.lock()
        let current = now()
        guard current.timeIntervalSince(fetchedAt) >= Self.refreshInterval,
              current.timeIntervalSince(lastAttempt) >= Self.retryInterval,
              !fetchInFlight else {
            lock.unlock()
            return
        }
        fetchInFlight = true
        lastAttempt = current
        lock.unlock()

        fetchList { [weak self] data in
            guard let self else { return }
            let parsed = data.flatMap(Self.parse)
            self.lock.lock()
            self.fetchInFlight = false
            if let parsed {
                self.ids = parsed
                self.fetchedAt = self.now()
            }
            let count = self.ids.count
            self.lock.unlock()
            if let parsed {
                self.defaults?.set(Array(parsed), forKey: Self.idsDefaultsKey)
                self.defaults?.set(self.fetchedAt, forKey: Self.fetchedAtDefaultsKey)
                AULogEvent.logDebug("[AUOwnCampaigns] list refreshed: \(parsed.count) creative ids")
            } else {
                AULogEvent.logDebug("[AUOwnCampaigns] list refresh failed; keeping \(count) cached ids")
            }
        }
    }

    /// Test seam: replaces the in-memory list without touching `UserDefaults`.
    func setIds(_ newIds: Set<String>, fetchedAt date: Date) {
        lock.lock(); defer { lock.unlock() }
        ids = newIds
        fetchedAt = date
        lastAttempt = .distantPast
        fetchInFlight = false
    }

    func contains(_ creativeId: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return ids.contains(creativeId)
    }

    var isEmpty: Bool {
        lock.lock(); defer { lock.unlock() }
        return ids.isEmpty
    }

    /// The ws-appnexus-proxy body: a JSON array of creative ids (numbers or strings).
    static func parse(_ data: Data) -> Set<String>? {
        guard let array = (try? JSONSerialization.jsonObject(with: data)) as? [Any] else { return nil }
        return Set(array.compactMap { element -> String? in
            if let s = element as? String { return s }
            if let n = element as? NSNumber { return n.stringValue }
            return nil
        })
    }

    // MARK: - Auction

    /// What a Xandr win needs for the creative-id lookup, or nil when the win cannot be an own
    /// campaign (another bidder, no list yet, no cache id), so no lookup is made.
    struct Lookup {
        let cacheId: String
        let cacheURL: URL?
    }

    func lookup(targeting: [AnyHashable: Any]) -> Lookup? {
        func kw(_ key: String) -> String? { AUBannerView.keyword(key, in: targeting) }
        guard kw("hb_bidder")?.lowercased() == Self.xandrBidder,
              !isEmpty,
              let id = kw("hb_cache_id"), !id.isEmpty else { return nil }
        var url: URL?
        if let host = kw("hb_cache_host"), !host.isEmpty, let path = kw("hb_cache_path") {
            var components = URLComponents()
            components.scheme = "https"
            components.host = host
            components.path = path.hasPrefix("/") ? path : "/" + path
            components.queryItems = [URLQueryItem(name: "uuid", value: id)]
            url = components.url
        }
        return Lookup(cacheId: id, cacheURL: url)
    }

    /// Decides whether this auction's winner is an own campaign. Calls `completion` on the main
    /// queue: synchronously when no lookup is needed or the creative id is already known, otherwise
    /// once it arrives or `lookupTimeout` passes, whichever is first.
    func resolve(targeting: [AnyHashable: Any], completion: @escaping (Bool) -> Void) {
        refreshIfStale()
        guard Audienzz.shared.isMediationExclEnabled, let lookup = lookup(targeting: targeting) else {
            completion(false)
            return
        }
        if let crid = creatives.creativeId(forCacheId: lookup.cacheId) {
            completion(decide(crid))
            return
        }
        var finished = false
        let finish: (Bool) -> Void = { result in
            // Only ever touched on the main queue.
            guard !finished else { return }
            finished = true
            completion(result)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + lookupTimeout) {
            if !finished { AULogEvent.logDebug("[AUOwnCampaigns] creative id lookup timed out") }
            finish(false)
        }
        creatives.waitForCreativeId(cacheId: lookup.cacheId, timeout: responseWait) { [weak self] crid in
            guard let self, !finished else { return }
            if let crid {
                finish(self.decide(crid))
                return
            }
            guard let url = lookup.cacheURL else { finish(false); return }
            self.fetchCacheEntry(url) { [weak self] data in
                let crid = data.flatMap(Self.creativeId(fromCacheEntry:))
                DispatchQueue.main.async {
                    finish(crid.map { self?.decide($0) ?? false } ?? false)
                }
            }
        }
    }

    private func decide(_ crid: String) -> Bool {
        let own = contains(crid)
        if own { AULogEvent.logDebug("[AUOwnCampaigns] own campaign won (creative \(crid)): \(Self.key)=\(Self.value)") }
        return own
    }

    /// `crid` of a Prebid cache entry (`{"adm": …, "crid": …}`).
    static func creativeId(fromCacheEntry data: Data) -> String? {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        if let s = object["crid"] as? String, !s.isEmpty { return s }
        if let n = object["crid"] as? NSNumber { return n.stringValue }
        return nil
    }

    /// Sets or clears `au_mediationExcl`. Always clears first: the key is SDK-owned, so neither a publisher
    /// value nor a previous auction's value may survive.
    static func apply(_ isOwnCampaign: Bool, to request: AdManagerRequest) {
        var targeting = request.customTargeting ?? [:]
        targeting[key] = isOwnCampaign ? value : nil
        request.customTargeting = targeting
    }
}

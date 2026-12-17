import Foundation
import PrebidMobile

/// Creative ids (`crid`) of recent Prebid Server bids, keyed by the `hb_cache_id` Prebid puts in the
/// GAM targeting, read from the raw responses Prebid hands to its event delegate.
///
/// Stock Prebid iOS does not expose the winning bid's creative id on the original API, and
/// `AUOwnCampaigns` needs it for every Xandr win. Reading it here costs no request; the Prebid cache
/// lookup stays as the fallback for a response that arrives late or was never seen (for example
/// because the app replaced `Prebid.shared.eventDelegate` with its own).
///
/// Prebid calls the delegate on a background queue right after it completes the auction, so the
/// response can arrive just before or just after the fetchDemand completion: a win that finds no
/// entry yet waits briefly (`waitForCreativeId`).
final class AUBidResponseCreatives: NSObject, PrebidEventDelegate {
    static let shared = AUBidResponseCreatives()

    /// Entries older than this are dropped; a GAM request follows its auction within seconds.
    static let maxAge: TimeInterval = 120
    static let maxEntries = 200

    var now: () -> Date = Date.init

    private let lock = NSLock()
    private var entries: [String: (crid: String, at: Date)] = [:]
    private var waiters: [String: [(String?) -> Void]] = [:]
    /// A delegate the app had set before the SDK, still told about every response.
    private weak var forwarded: PrebidEventDelegate?

    /// Becomes Prebid's event delegate, keeping any delegate the app set. Idempotent.
    func install() {
        guard Prebid.shared.eventDelegate !== self else { return }
        forwarded = Prebid.shared.eventDelegate
        Prebid.shared.eventDelegate = self
    }

    // MARK: - PrebidEventDelegate

    func prebidBidRequestDidFinish(requestData: Data?, responseData: Data?) {
        forwarded?.prebidBidRequestDidFinish(requestData: requestData, responseData: responseData)
        guard let responseData else { return }
        record(Self.creativeIds(inResponse: responseData))
    }

    // MARK: - Lookup

    func creativeId(forCacheId cacheId: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        guard let entry = entries[cacheId], now().timeIntervalSince(entry.at) < Self.maxAge else { return nil }
        return entry.crid
    }

    /// Calls `completion` on the main queue with the creative id of `cacheId` once a response
    /// carrying it arrives, or with nil after `timeout`.
    func waitForCreativeId(cacheId: String, timeout: TimeInterval, completion: @escaping (String?) -> Void) {
        var done = false
        let finish: (String?) -> Void = { crid in
            DispatchQueue.main.async {
                guard !done else { return }
                done = true
                completion(crid)
            }
        }
        lock.lock()
        if let entry = entries[cacheId] {
            lock.unlock()
            finish(entry.crid)
            return
        }
        waiters[cacheId, default: []].append(finish)
        lock.unlock()
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
            self?.lock.lock()
            self?.waiters[cacheId] = nil
            self?.lock.unlock()
            finish(nil)
        }
    }

    /// Stores new entries and wakes the requests waiting for them.
    func record(_ found: [String: String]) {
        guard !found.isEmpty else { return }
        lock.lock()
        let at = now()
        found.forEach { entries[$0.key] = ($0.value, at) }
        entries = entries.filter { at.timeIntervalSince($0.value.at) < Self.maxAge }
        if entries.count > Self.maxEntries {
            let keep = entries.sorted { $0.value.at > $1.value.at }.prefix(Self.maxEntries)
            entries = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
        }
        var woken: [((String?) -> Void, String)] = []
        for (cacheId, crid) in found {
            if let list = waiters.removeValue(forKey: cacheId) {
                woken += list.map { ($0, crid) }
            }
        }
        lock.unlock()
        woken.forEach { $0.0($0.1) }
    }

    // MARK: - Parsing

    /// `hb_cache_id` → `crid` for every bid of an OpenRTB response. The cache id is the one Prebid
    /// copies into the GAM targeting: the bid's `ext.prebid.targeting` cache keys
    /// (`hb_cache_id`, `hb_cache_id_<bidder>`), or else `ext.prebid.cache.bids.cacheId`.
    static func creativeIds(inResponse data: Data) -> [String: String] {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let seatbids = root["seatbid"] as? [[String: Any]] else { return [:] }
        var found: [String: String] = [:]
        for seatbid in seatbids {
            for bid in seatbid["bid"] as? [[String: Any]] ?? [] {
                guard let crid = string(bid["crid"]), !crid.isEmpty else { continue }
                let prebid = (bid["ext"] as? [String: Any])?["prebid"] as? [String: Any]
                var cacheIds: Set<String> = []
                if let targeting = prebid?["targeting"] as? [String: Any] {
                    for (key, value) in targeting where key.hasPrefix("hb_cache_id") {
                        if let id = string(value), !id.isEmpty { cacheIds.insert(id) }
                    }
                }
                let cacheBids = (prebid?["cache"] as? [String: Any])?["bids"] as? [String: Any]
                if let id = string(cacheBids?["cacheId"]), !id.isEmpty { cacheIds.insert(id) }
                cacheIds.forEach { found[$0] = crid }
            }
        }
        return found
    }

    private static func string(_ value: Any?) -> String? {
        if let s = value as? String { return s }
        if let n = value as? NSNumber { return n.stringValue }
        return nil
    }

    /// Test seam: forgets every entry and waiter.
    func reset() {
        lock.lock(); defer { lock.unlock() }
        entries = [:]
        waiters = [:]
    }
}

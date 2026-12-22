import Foundation
import PrebidMobile

/// Key-values for ONE ad slot, e.g. `position = wideboard_3`, sent next to the global targeting.
///
/// Two layers that add up: a key both set sends the values of both (each value once). Neither
/// layer overrides the other:
/// - remote: the ad config's `targeting` object (remote-config ads only), replaced whenever the
///   config is applied;
/// - publisher: `addSlotTargeting` and friends on the ad.
///
/// A third layer holds the key-values the SDK computes for the slot (``sdkOwnedKeys``: `au_bp`,
/// `au_sm`). Those names belong to the SDK alone: values under them from either layer above are
/// never sent, so a report on them always means what the SDK measured.
///
/// Every auction sends the effective key-values to both ad servers:
/// - GAM: added to the request between the global targeting and the SDK's own keys (see
///   ``AUAuctionTargeting``), so a slot key overrides a global key of the same name but never an
///   SDK key.
/// - Prebid: through the Prebid ad unit's own global ORTB config, which Prebid deep-merges over
///   `Targeting.setGlobalORTBConfig` for this ad unit only. Key-values travel in
///   `app.content.keywords`, a single string, so a slot string would REPLACE the global one; the
///   slot string therefore carries the global key-values too (see ``mergedKeywords(global:slot:)``).
///
/// A reference type so a remote-config banner can share one instance with the banner it creates
/// later. Main thread only, like the ads that own it.
@objcMembers
public final class AUSlotTargeting: NSObject {

    private var remote: [String: Set<String>] = [:]
    private var publisher: [String: Set<String>] = [:]
    private var sdk: [String: Set<String>] = [:]

    /// Keys only the SDK sets on a slot: `au_bp` (slot width, rounded down to 10), `au_sm` (the
    /// matched size-mapping rule) and `au_teads` (Teads mediation on for the slot). Dropped from the
    /// remote and publisher layers.
    public static let sdkOwnedKeys: Set<String> = ["au_bp", "au_sm", "au_teads"]

    /// The key-values the next auction sends: both layers together, a key both set with the values
    /// of both (`position=wideboard_3` from the ad config and `position=top` from the publisher send
    /// `position=top,wideboard_3`).
    public var effective: [String: Set<String>] {
        remote.merging(publisher) { remote, publisher in remote.union(publisher) }
            .filter { !Self.sdkOwnedKeys.contains($0.key) }
            .merging(sdk) { _, sdk in sdk }
    }

    public var isEmpty: Bool { effective.isEmpty }

    // MARK: - Publisher layer

    public func add(key: String, value: String) {
        add(key: key, values: [value])
    }

    /// Sets a key's values, replacing any the publisher had set for it (as
    /// `AUTargeting.addGlobalTargeting` does). Values from the ad config stay and are sent as well.
    public func add(key: String, values: Set<String>) {
        guard let key = Self.cleanKey(key) else { return }
        let cleaned = Self.cleanValues(values)
        guard !cleaned.isEmpty else { return }
        publisher[key] = cleaned
    }

    /// Replaces the publisher's values of a key. An empty set removes the publisher's values; the ad
    /// config's stay.
    public func update(key: String, values: Set<String>) {
        guard let key = Self.cleanKey(key) else { return }
        let cleaned = Self.cleanValues(values)
        publisher[key] = cleaned.isEmpty ? nil : cleaned
    }

    /// Removes the publisher's values of a key. The ad config's values of the same key stay.
    public func remove(key: String) {
        guard let key = Self.cleanKey(key) else { return }
        publisher.removeValue(forKey: key)
    }

    /// Replaces every key the publisher set with these (for declarative hosts such as the React
    /// Native and Flutter bridges). Keys from the ad config stay; an empty dictionary clears.
    @objc(replaceWith:)
    public func replace(with targeting: [String: [String]]) {
        var layer: [String: Set<String>] = [:]
        targeting.forEach { key, values in
            guard let key = Self.cleanKey(key) else { return }
            let cleaned = Self.cleanValues(Set(values))
            if !cleaned.isEmpty { layer[key, default: []].formUnion(cleaned) }
        }
        publisher = layer
    }

    /// Removes every value the publisher set. The ad config's key-values stay.
    public func clear() {
        publisher.removeAll()
    }

    // MARK: - Remote layer

    /// Replaces the ad-config layer. `nil` or empty clears it.
    @nonobjc internal func setRemote(_ targeting: [String: [String]]?) {
        var layer: [String: Set<String>] = [:]
        targeting?.forEach { key, values in
            guard let key = Self.cleanKey(key) else { return }
            let cleaned = Self.cleanValues(Set(values))
            if !cleaned.isEmpty { layer[key] = cleaned }
        }
        remote = layer
    }

    /// Replaces the SDK layer (see ``sdkOwnedKeys``); keys outside that set are ignored.
    @nonobjc internal func setSdk(_ values: [String: String]) {
        sdk = values.reduce(into: [:]) { layer, entry in
            guard Self.sdkOwnedKeys.contains(entry.key), !entry.value.isEmpty else { return }
            layer[entry.key] = [entry.value]
        }
    }

    /// For bridges that work out `au_bp` / `au_sm` themselves (the Flutter plugin, which resolves the
    /// ad config in Dart). Replaces the SDK layer; keys outside ``sdkOwnedKeys`` are ignored. Apps
    /// do not call this.
    @objc(setSdkKeyValues:)
    public func setSdkKeyValues(_ values: [String: String]) {
        setSdk(values)
    }

    // MARK: - Per auction

    /// For the GAM request: values joined with ",", like the global targeting.
    @nonobjc internal var gamTargeting: [String: String] {
        effective.mapValues { $0.sorted().joined(separator: ",") }
    }

    /// Sets (or clears) the slot's ORTB on the Prebid ad unit. Called at the start of every auction,
    /// so a global key-value changed after the ad was created is in the slot's string as well.
    @nonobjc internal func apply(to adUnit: AdUnit?) {
        adUnit?.setGlobalOrtbConfig(prebidOrtb(globalOrtb: Targeting.shared.getGlobalORTBConfig()))
    }

    /// `{"app":{"content":{"keywords":"…"}}}`, or `nil` when the slot has no key-values (Prebid then
    /// sends the global config unchanged).
    @nonobjc internal func prebidOrtb(globalOrtb: String?) -> String? {
        let slot = effective
        guard !slot.isEmpty else { return nil }
        let keywords = Self.mergedKeywords(global: Self.globalKeywords(in: globalOrtb), slot: slot)
        let ortb: [String: Any] = ["app": ["content": ["keywords": keywords]]]
        guard let data = try? JSONSerialization.data(withJSONObject: ortb, options: [.sortedKeys]) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    /// `app.content.keywords` of a global ORTB config string.
    @nonobjc internal static func globalKeywords(in globalOrtb: String?) -> String? {
        guard let data = globalOrtb?.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let app = json["app"] as? [String: Any],
              let content = app["content"] as? [String: Any] else { return nil }
        return content["keywords"] as? String
    }

    /// The global keyword string with this slot's keys replaced by the slot's values:
    /// `department=accueil` + `position=wideboard_3` → `department=accueil,position=wideboard_3`.
    /// A global entry without `=` is kept as it is. Slot keys and values are sorted so the string
    /// is the same for the same key-values. A global entry under an SDK-owned key
    /// (``sdkOwnedKeys``) is dropped.
    @nonobjc internal static func mergedKeywords(global: String?, slot: [String: Set<String>]) -> String {
        let kept = (global ?? "")
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .filter { entry in
                guard let separator = entry.firstIndex(of: "=") else { return true }
                let key = entry[..<separator].trimmingCharacters(in: .whitespaces)
                return slot[key] == nil && !sdkOwnedKeys.contains(key)
            }
        let added = slot.keys.sorted().flatMap { key in
            slot[key, default: []].sorted().map { "\(key)=\($0)" }
        }
        return (kept + added).joined(separator: ",")
    }

    // MARK: - Cleaning

    /// Keys and values travel inside a comma-separated `key=value` string, so neither may contain a
    /// comma and a key may not contain `=`. Such a value is split on commas, as the global
    /// targeting does; such a key is dropped.
    private static func cleanKey(_ key: String) -> String? {
        let trimmed = key.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, !trimmed.contains(","), !trimmed.contains("=") else {
            AULogEvent.logDebug("[AUSlotTargeting] ignored key \"\(key)\": empty or contains ',' or '='")
            return nil
        }
        return trimmed
    }

    private static func cleanValues(_ values: Set<String>) -> Set<String> {
        Set(values
            .flatMap { $0.split(separator: ",") }
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty })
    }
}

/// An ad that sends its own key-values. Every original ad view, ``AURemoteConfigBannerView`` and
/// ``AURemoteConfigInterstitial``. From Objective-C, call the same methods on `slotTargeting`.
public protocol AUSlotTargetingOwner: AnyObject {
    var slotTargeting: AUSlotTargeting { get }
}

public extension AUSlotTargetingOwner {
    /// Adds a key-value for this ad only, e.g. `position = wideboard_3`. Takes effect from the
    /// next auction. A slot key overrides a global key of the same name for this ad. Adds to the
    /// ad config's values of the same key, never replaces them.
    func addSlotTargeting(key: String, value: String) {
        slotTargeting.add(key: key, value: value)
    }

    /// Sets several values for a key on this ad only, replacing any set on this ad before. The ad
    /// config's values of the same key are sent as well.
    func addSlotTargeting(key: String, values: Set<String>) {
        slotTargeting.add(key: key, values: values)
    }

    /// Replaces the values of a key set on this ad. An empty set removes them; the ad config's stay.
    func updateSlotTargeting(key: String, values: Set<String>) {
        slotTargeting.update(key: key, values: values)
    }

    /// Removes the values of a key set on this ad. The ad config's values of that key stay.
    func removeSlotTargeting(key: String) {
        slotTargeting.remove(key: key)
    }

    /// Replaces every key set on this ad with these. Keys from the ad config stay; an empty
    /// dictionary clears.
    func setSlotTargeting(_ targeting: [String: [String]]) {
        slotTargeting.replace(with: targeting)
    }

    /// Removes every key set on this ad. Keys from the ad config stay.
    func clearSlotTargeting() {
        slotTargeting.clear()
    }

    /// The key-values this ad's next auction sends: the ad config's and the publisher's together.
    func getSlotTargeting() -> [String: Set<String>] {
        slotTargeting.effective
    }
}

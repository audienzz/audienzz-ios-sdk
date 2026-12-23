# Changelog

## Unreleased

- **First launch without network recovers when the network returns.** With no cached config and a
  failed first fetch (offline, flaky network), the SDK never fetched again until the next app
  start, so no remote ad loaded for the whole session. It now retries in the background (after 5,
  15, 30, 60, 120 s, then every 5 min, and at once when `NWPathMonitor` sees the network come
  back), then sets up Prebid with the publisher config; remote banners waiting for their ad config
  load on the same fetch (`auAdUnitConfigsDidChange`).

## 0.4.13

- **Builds against PrebidMobile 3.5.0.** `Package.swift` allows `from: "3.3.1"`, so a fresh Swift
  Package Manager resolution (any new SPM app) picked 3.5.0 and the SDK failed to compile. The
  repo's own `Package.resolved` pins 3.3.1, so local builds never showed it. Prebid 3.5 made the
  no-argument initialisers of `NativeTitle`, `NativeImage`, `NativeData`,
  `NativeEventTrackerResponse` and `NativeAdMarkupAsset` internal and dropped
  `BidRequesterProtocol` from its `PBMInternal` SPI. Nothing in the SDK used the code that needed
  them: the internal `unwrap()` methods of the `AUNative*` response wrappers (they read Prebid's
  objects through their initialisers, which only need the public properties) and an unused
  `getPrivateBidRequester` helper. Both are removed, along with the `@_spi(PBMInternal)` import.
  The public API does not change. Verified against 3.3.1, 3.4.1 and 3.5.0.
- **Swift Package Manager requires PrebidMobile 3.5.0.** 3.5.0 reuses one `URLSession`, so
  auctions share the connection to the Prebid server (3.4.1 opened a new one per auction, about
  0.2 s each in Le Temps captures). The podspec's `~> 3.3` stays: Prebid 3.5.0 ships no podspec and
  CocoaPods trunk ends at 3.4.1, so CocoaPods apps (React Native, Flutter) get at most 3.4.1.

## 0.4.12

- **Lazy remote-config banners load at `prefetchDistanceDp` again.** `AURemoteConfigBannerView`
  adds the banner to its container before `createAd` gives it a request. The first visibility check
  fired the one-shot prefetch trigger at that moment, the banner could not load yet, and the trigger
  was spent: the slot then started its auction only once it was ≥20% on screen, so the prefetch
  distance did nothing on iOS (every RN and Flutter remote-config slot; Le Temps: 700 dp). The
  trigger now stays armed until the banner can act on it, and `createAd` re-evaluates it, so a
  banner within the distance starts loading right away. Android was not affected.
- **A remote-config banner loaded before its ad config arrived loads once it does.**
  `AURemoteConfigBannerView.load` did nothing when the config was not there yet (a first launch
  with nothing cached, and a host that does not wait for the SDK's initialisation), and the slot
  stayed empty until the host called `load` again. It now waits for the config and loads then;
  `destroy()` ends the wait.

## 0.4.11

- **Own campaigns are tagged whatever their price (`au_mediationExcl=1`).** The key used to be set
  only for a zero-price win (`hb_pb=0.00`), so a priced own campaign still had to beat the GAM floor
  through the regular Prebid line items, and lost (Le Nouvelliste: 2.56 CHF below a 3.25 CHF floor,
  0 of 32 delivered). Now any Xandr win whose creative is on the mediation-excluded list is tagged,
  on banners and interstitials, as htag does on web. Nothing changes in GAM.
- **Backend switch `mediationExclEnabled`.** A publisher config with `"mediationExclEnabled": false`
  never sends `au_mediationExcl` (for a publisher whose own GAM sponsorships must not be
  overbooked). Absent or `true` → on, so nothing changes until the backend sets it.
- **The creative id comes from the Prebid Server response.** The SDK now reads the winning `crid`
  from the raw response Prebid hands to `Prebid.shared.eventDelegate` (an app's own delegate is
  still called), so most Xandr wins need no extra request. The Prebid cache lookup remains the
  fallback after 200 ms; the 1 s bound is unchanged.

## 0.4.10

- **Own campaigns can win in GAM on interstitials too (`au_mediationExcl=1`).** A zero-price Xandr win
  whose creative is on the mediation-excluded list now tags the GAM request of `AUInterstitialView`
  and `AURemoteConfigInterstitial`, as it already did for banners (creative id from the Prebid cache,
  at most 1 s; every other request has the key cleared). Needs a sponsorship line item on the
  interstitial ad units targeting `au_mediationExcl=1`. Rewarded ads are unchanged.

## 0.4.9

- **Anchor: hidden until the first ad, and inline mode.** `AUAnchoredBannerView` no longer shows
  its bar, tab or safe-area inset before the first ad arrives: the slot is reserved but
  transparent (touches pass through), and the bar and tab fade in on fill; with no fill nothing
  appears. The ad itself is never hidden, so the viewport gate and impressions are unchanged. New
  `attachInline(to:rootViewController:)` puts the anchor in a container the app places (e.g. above
  its own tab bar) instead of docking it to the screen edge: it takes space in the layout (0 until
  the first ad, then ad plus tab), never touches the safe area, loads at once whatever `lazyLoad`
  says, and reports its height through `onInlineHeightChanged`; `isInline` tells the mode.
- **Interstitials request banner only by default.** An interstitial whose ad config has no
  `prebidConfig.format` (or an unknown value), and every hand-built interstitial, used to ask for
  banner + video. The bid is rendered by a GAM display creative (Prebid Universal Creative), which
  cannot play a video bid, and with video in the impression Xandr bid no banner line item: the
  ESH interstitials got no Xandr demand until their configs were set to `banner`. The default is
  now `banner`; `video` and `bannerAndVideo` stay available per ad config. The analytics subtype
  of a default interstitial changes from `multiformat` to `html`. See
  `docs/interstitial-capabilities.md`.
- **Ad sizes per slot: `config.sizeMapping` and `config.fitFilter`** (remote-config banners).
  - `sizeMapping` gives size lists per slot width (and optionally window height), so a tablet or
    landscape slot can request 728x90, 800x250 or 970x250 while a phone requests 320x50 and 300x250.
  - `fitFilter` keeps only the sizes that fit the slot's width and a share of the window height.
  - Both are checked again before every request, so a rotation or split view rebuilds the banner
    for the new space.
  - When no size is left, nothing is requested, and the delegate gets one failure with code
    `AURemoteConfigBannerView.noFittingSizeErrorCode` (1001), so the host can collapse the slot.
  - While nothing fits, the slot is watched: once it is resized and a size fits, the banner is built
    and loads without another call from the app.
  - New SDK-owned key-values `au_bp` (slot width, rounded down to 10) and `au_sm` (matched rule).
    They need to be created in GAM. A slot loaded before its host lays it out is measured again at
    its request: `au_bp` then carries the laid-out width, also when the same sizes still fit.
  - Off unless the ad config has the blocks. See `docs/ad-sizes-per-slot.md`.
- **Inline adaptive banners request their adaptive size.** With `adaptiveBannerConfig.enabled`,
  the SDK built the inline adaptive size but sent GAM only the config's fixed sizes: Google takes
  the request sizes from `validAdSizes` alone and does not add the banner's own size. The adaptive
  size is now sent first (e.g. `sz=402x600|300x250|320x50|320x480` instead of
  `300x250|320x50|320x480`); the fixed sizes stay so Prebid and direct line items on them still
  match. `includeReservationSizes: false` sends the adaptive size alone, as on Android.
- **Own campaigns can win in GAM (`au_mediationExcl=1`).** Publisher self-bookings and other own campaigns
  (Xandr priority >= 17 or roadblock) win Xandr at a price of zero, so they reached GAM as
  `hb_pb=0.00` and lost to AdX. A zero-price Xandr win whose creative is on the
  mediation-excluded list (the list htag uses, refreshed every 30 minutes) now adds `au_mediationExcl=1` to
  the GAM request, for a sponsorship line item to serve. The creative id is read from the bid's Prebid cache entry, only for these wins and for at most 1 s. Needs the `au_mediationExcl` key and the line
  item in GAM; until then the key has no effect. See `docs/ad-request-targeting.md`.
- **Clear distance** (`config.clearDistanceDp`, remote-config banners). A slot that gets farther
  than this from the visible area, and is still that far 0.5 s later (a page's first layout pass
  or a navigation transition can put a slot far away for a moment), loses its ad: the banner and its GAM view are destroyed, which
  ends OMID measurement on a creative nobody can see, and a fresh, unloaded banner takes its place at
  the same size, so the page does not move. Nothing is requested until the slot is back within the
  prefetch distance; that auction continues the slot (`is_refresh=true`, `slot_reload=1`, the same
  `au_slot`, `hb_refresh_count` counting on). Publishers that unmounted ad views off screen to stop
  OMID can keep them mounted instead, without a new slot and a first-load request on every return.
  Needs lazy loading and must be greater than the prefetch and the return distance, else it is
  ignored (`AUDZ slot config-invalid`). A hidden or detached slot is never cleared.
- **Refresh on return** (`config.refreshOnReturnMinSeconds`, `config.refreshOnReturnDistanceDp`).
  A slot that still shows its ad refreshes when it comes back within the return distance, if the ad
  is at least that many seconds old. The return distance defaults to the prefetch distance; with
  `0` the slot has to be back on screen (refresh-eligible) for 1 s without interruption, so a slot
  scrolled past is not refreshed. Above `0` the refresh starts where the slot came back, off screen.
  The ad stays until its replacement arrives and the periodic interval restarts. A return means
  back after having been within the return distance and then beyond it: each creative's first
  approach is not one. Slots without a fill keep their own retry and refresh behaviour. Works for
  eager placements (`lazyLoad: false`) too.
- Both are off in `AUGalleryAds` and cost nothing when not configured. New fields are read leniently: a non-negative number,
  anything else is off. Diagnostics: `AUDZ slot clear|returnRefresh|returnSkip` (reasons
  `not-loaded|no-creative|page-inactive|hold|inflight|young|blocked|not-eligible`, as on Android).
- **Public slot hooks for view layers that measure distance themselves** (the Flutter plugin):
  `AUBannerView.markContinuesSlot()` (before `createAd`, on a banner that replaces a cleared one
  with the same `requestContext`) and `refreshOnReturn(minSeconds:)` (refresh now if the creative is
  old enough; may start off screen, the host decides when the slot is back). Mirrors Android.
- **Anchor close duration and show triggers.** `AUAnchoredBannerView` reads three new
  `anchorConfig` fields (app values on the view win): `closeDuration` (`SESSION` default, `PAGE` =
  shows again on the next attach, or `<n>m` / `<n>h` / `<n>d`, stored in `UserDefaults` under
  `au_anchor_closed_until_<adConfigId>` and surviving app restarts), `showAfterScrollPoints`
  (points scrolled in the largest vertical `UIScrollView` the SDK finds in the host, or
  `triggerScrollView`) and `showAfterSeconds`. With a show condition the anchor neither lays out
  nor loads until the first condition is met; a scroll condition without a scroll view (and no
  delay) shows at once, and `detach()` cancels a pending trigger. New API: `closeDuration` /
  `CloseDuration`, `closeDurationSeconds`, `showAfterScrollPoints`, `showAfterSeconds`,
  `triggerScrollView`, `isWaitingForTrigger`, `parseDuration(_:)`; `resetClosedForSession()` also
  clears timed closes.
- **Anchor ads: frequency cap for the collapsible overlay.** Google opens a collapsible anchor
  expanded over the content once per load, so every new screen expanded it again.
  `AUAnchoredBannerView.collapsibleMaxPerSession` (expanded ads per ad config and app session) and
  `collapsibleMinIntervalSeconds` (time between two of them) cap that; a capped load asks for a
  normal anchored banner and shows the collapse tab, if set. Backend: `anchorConfig.collapsibleMaxPerSession`
  / `collapsibleMinIntervalSeconds`; app values win; `0` / missing = no cap. Only a collapsible
  ad that filled counts (`BannerView.isCollapsible`). Counted in memory only, nothing stored on
  the device. New: `requestsCollapsible`, `resetCollapsibleCapForSession()`.
- **Anchor ads: `AUAnchoredBannerView`.** A remote-config banner docked to the bottom (or top)
  safe-area edge. `attach(to:)` adds it to a view controller and grows the host's
  `additionalSafeAreaInsets` by the banner height, so content laid out against the safe area is not
  covered; `detach()` gives it back. It follows the system inset (home indicator, tab bar,
  rotation), keeps the ad inside the horizontal safe area, reloads for a new width, and waits for
  the remote config if attached before it arrives. Optional tab outside the ad: `controlStyle`
  `.collapse` (refresh paused while collapsed) or `.close` (hidden for this ad config for the rest
  of the app session). If the first request of an attach comes back empty, the bar and inset go
  away until a refresh fills it. Colors via `appearance` (light/dark). Banners are page-scoped, so
  attach it per screen after that screen's `pageImpression`.
- **`adaptiveBannerConfig.type = ANCHORED` is honoured.** It was treated like `INLINE`; it now
  requests Google's large anchored adaptive size. The anchored size is also sent to GAM: the request
  carried only the fixed `gamConfig.adSizes` (`validAdSizes`), so the adaptive size never reached
  the ad server, with or without Prebid. Anchored now sends `[anchored size] + gamConfig.adSizes`,
  or the anchored size alone with `includeReservationSizes: false`. (Same request-size rule as inline adaptive, above.)
- **Collapsible banners:** `AURemoteConfigBannerView.collapsiblePlacement` (`"bottom"` / `"top"`)
  adds Google's `collapsible` extras, with one `collapsible_request_id` per load so refreshes stay
  collapsed. Google demand only; with it on, the anchor's own collapse tab is not shown.
- `RemoteAdConfiguration.anchorConfig` (`position`, `control`, `collapsible`,
  `colors.{background,hairline,tab,icon}.{light,dark}`) is decoded leniently and applied by
  `AUAnchoredBannerView`; values the app sets win. The backend does not send it yet.
- `AudienzzRemoteConfig.shared.registerAdConfigs(json:)` adds ad configs fetched outside the SDK
  (one object or an array of the backend JSON; same id replaces, not cached). For bridges that fetch
  the configs themselves, such as the Flutter plugin, so `AUAnchoredBannerView` can read them.
- Objective-C names of the anchor enums: `AUAnchoredBannerPosition`, `AUAnchoredBannerControlStyle`.
- **Per-slot key-values.** `addSlotTargeting(key:value:)`, `addSlotTargeting(key:values:)`,
  `setSlotTargeting` (replace all), `updateSlotTargeting`, `removeSlotTargeting`, `clearSlotTargeting` and `getSlotTargeting` on every
  original ad view, `AURemoteConfigBannerView` and `AURemoteConfigInterstitial` (the
  `AUSlotTargetingOwner` protocol; from Objective-C, the same calls on `slotTargeting`). Sent with
  every auction to GAM (over global targeting, under the SDK's keys) and to Prebid through the Prebid
  ad unit's own global ORTB config, as `app.content.keywords` combined with the global key-values so
  the slot does not drop them. Remote-config ads also read a top-level `targeting` object from the
  ad config (string or list of strings per key). The two add up: a key set by both sends the values
  of both (each once); `removeSlotTargeting` / `clearSlotTargeting` remove only the app's values. See
  `docs/ad-request-targeting.md`.
- **Removing global targeting now reaches Prebid.** Removing the last `addGlobalTargeting` key, or
  `clearGlobalTargeting`, left the previous `app.content.keywords` in every later bid request.

## 0.4.8

- **Half the visibility work while scrolling.** Every banner re-evaluated its visibility twice per
  scroll frame: once for the scroll view's `contentOffset` and again for its `bounds`, whose origin
  is that offset. Each scroll position is now evaluated once, whichever arrives first; a scroll view
  moved by setting its `bounds` origin directly, or resized, is still evaluated. With
  several mounted slots in a deep (React Native) hierarchy this was a noticeable share of the main
  thread while scrolling.
- **`AURemoteConfigBannerView.hostSizesContainer`** (default `false`). Hosts that size the container
  themselves from `onAdSizeChanged` (the React Native bridge) set it so the SDK constrains only the
  banner inside the container, with no width or height constraint on the container and no layout
  pass on its superview.
- **A scroll made during a visibility check is evaluated.** A visibility callback that scrolled
  synchronously left the banner with its previous verdict after it was back on screen; such a
  scroll now gets one re-check right after the running one.
- The demo app no longer hardcodes a signing team.

## 0.4.7

- **Banners are sized to the Prebid creative.** When a Prebid bid renders through a GAM creative of
  another size (a 300x250 bid in a 300x600 creative was left smaller and off-centre; a 300x600 bid
  in a 300x250 creative was cut off), the banner is resized to the winning `hb_size` and
  `onAdSizeChanged` reports that size. A creative GAM served itself keeps GAM's size. The Prebid
  creative is recognised by GAM's `Prebid` app event or, for creatives that never send it, by
  `hb_size` in the creative's markup, read for up to 1 s after the load; meanwhile GAM's size is
  held back, so the slot no longer bounces (250 → 600 → 250). On by default
  (`AUBannerView.resizeToPrebidCreative = false` turns it off); `AURemoteConfigBannerView` takes it
  from the ad config's `config.resizeToPrebidCreative`. Fluid slots (`gamConfig.includeFluid`) are
  not resized: they span the host and take only GAM's height. The proper fix is still in GAM: size
  the Prebid line items' creatives by `hb_size`.
- **`AURemoteConfigBannerView.onAdSizeChanged`** reports the size the slot shows, once per load and
  on each change, including the Prebid creative's size. For hosts that do not lay out with the
  constraints the SDK installs (React Native, Flutter). A banner the owner has retired no longer
  reports.

## 0.4.6

- **Gallery ads (`AUGalleryAds`) for paged screens (ePaper).** Each
  `AUGalleryAdSlot(slotKey:adConfigId:pageIndex:)` requests its remote-config banner once the reader
  is within the ad config's new `config.preloadDistancePages` (default 2) of its page, instead of
  when the screen opens or when the page's cell is built. Feed the position with
  `updatePosition(_:)` (paging scroll view: `contentOffset.x / bounds.width`) and place the ad with
  `embed(_:in:)` (full width, centered vertically); the banner stays in a host view the gallery
  owns, so reusing cells never destroys it. Refresh is the ad config's `refreshTimeSeconds`,
  counted only while on screen. Leaving the gallery's screen and coming back keeps the ad
  (`keepsAdAcrossPages`), unless the ad config's new `config.refreshOnBack` is `true` (default
  `false`), which reloads it on return like any other banner.
- **Fix: a view controller passed as a screen is no longer retained.** `AUBannerView.setScreen` and
  `AURemoteConfigBannerView.setScreen` hold a `UIViewController` weakly (route keys stay strong): a
  screen that owns its banners was kept alive by them.
- **`AUBannerView.keepsAdAcrossPages`** (default `false`). When on, a banner that has loaded is
  only paused while its page is not the active one: the creative stays (no release, no blanking),
  no auction runs and no viewability or `placementVisible` is counted (an impression Google
  records meanwhile is recorded too, so the two agree); on return (page or foreground recovery) its refresh
  resumes with the remaining eligible interval instead of a forced new auction. For bridges'
  gallery (ePaper) slots that a reader leaves for an article and comes back to. Set before the
  first load.
- **Fluid GAM size for remote banners.** An ad config can set `gamConfig.includeFluid: true`. The
  banner then also asks GAM for the fluid size next to its fixed `gamConfig.adSizes`, so fluid
  creatives such as GAM native styles can serve into the same slot (full container width, height
  set by the creative). Prebid is unaffected and keeps bidding on `prebidConfig.adSizes`. Off when
  absent or not a JSON boolean. The host must give the container its width (as for full-width
  slots); a fixed creative served into a fluid slot is centered by Google.

## 0.4.5

- Every original-API GAM request now carries the reportable key-value `isIFAavailable` = `true` /
  `false`: whether a usable IDFA is available (ATT authorized, identifier not all zeros). It comes
  from the background IDFA cache, so the key is omitted until the first read after launch or
  activation completes. SDK-owned, like `au_sdk`. See `docs/ad-request-targeting.md`.
- New analytics event `placementVisible` (banners) for fill rate: sent once per auction when at
  least 1 pt of the slot is on screen with the app in the foreground after the auction ended,
  filled or not. Carries `auction_id` (same as `adImpression`), `slot_reload` and `ad_unit_code`.
  Never sent for a slot that does not appear; a refresh or leaving the page closes the auction.
- Analytics field `publisher_id` is renamed `sdk_id` (same ws-sdk-config id). Events queued by an
  older version are re-sent under the new name. Its value is the remote config's `sdkId`; before
  the config is available (or if it has none) it is the id passed to `configureRemote`.
- Remote config is fetched from ws-sdk-config `sdks/{sdkId}` (and `sdks/{sdkId}/ad-configs`)
  instead of `publishers/{id}`. Same response; a server without the new route (HTTP 404) falls
  back to the old one.
- Fix app hangs from analytics reading the IDFA on the main thread
  ([#62](https://github.com/audienzz/audienzz-ios-sdk/issues/62)). `advertisingIdentifier` is a
  blocking XPC call to `lsd` even when ATT is not authorized, and it was made for every analytics
  event. It is now read in the background at initialization and on every app activation, dropped
  when the app backgrounds (so a revocation in Settings is never reported), and events only take
  the cached value; events logged before the first read completes omit `device_id`.
- Analytics no longer blocks on the main thread to resolve the WebView user agent when an event is
  mapped off main, which could deadlock against the main thread logging an event.

## 0.4.4

- **Behavior change: a remote banner without a refresh interval no longer refreshes.** When the ad
  config's `refreshTimeSeconds` is missing or `null`, the banner now has no periodic refresh (same
  as `0`) instead of the 10-second fallback introduced in 0.4.3. Explicit backend values are
  unchanged. Initial prefetch and page/foreground/interstitial recovery reloads still apply.
- Fix backend app volume being ignored: the publisher config's `gamConfig.appVolume` is now read
  (the SDK looked for `setAppVolume`, which the backend never sends, so ads always started muted).
  The legacy `setAppVolume` key is still accepted.

## 0.4.3

- Banner periodic refresh now counts only eligible time, preserving the remaining interval across
  visibility, attachment, app, page, cover and publisher holds. Loading time is excluded.
- Remote banners use backend `config.refreshTimeSeconds`, defaulting to 10 seconds when absent/null.
  Positive intervals are honored without the old Prebid clamp; 0 disables periodic refresh.
  Initial prefetch and explicit page/foreground/interstitial recovery are unchanged.

## 0.4.0 (unreleased) — breaking: interstitial formats and API frameworks are backend-controlled

- **Publisher key-values and the SDK's never clear each other.** Prebid iOS deletes every `hb_` key
  before bidding; the SDK now puts back everything it removed (a publisher's `hb_` keys too) except
  the bid keys Prebid set, on every original ad type (rewarded, native and multiformat included).
  Global targeting and the SDK's keys are applied to a copy per auction: the publisher's request is
  no longer modified, and global key-values added or removed later reach the next refresh (they
  were frozen at `createAd`).
- `prebidConfig.format` (`banner` / `video` / `bannerAndVideo`, default `bannerAndVideo`) and
  `prebidConfig.apis` (default `[3, 5, 6, 7]`) now decide what every interstitial requests.
  Validated, and resolved once per accepted load. See `docs/interstitial-capabilities.md`.
- **Removed:** `AUInterstitialView(configId:adFormats:)`, `(configId:adFormats:isLazyLoad:)` and
  `(configId:adFormats:isLazyLoad:minWidthPerc:minHeightPerc:)`. Use `(configId:)`,
  `(configId:isLazyLoad:)` and `(configId:isLazyLoad:minWidthPerc:minHeightPerc:)`.
- An interstitial's `bannerParameters.api`, `videoParameters.api` and `impOrtbConfig` `api` /
  format keys are ignored; their other settings are kept.
- Remote interstitials now always declare `banner.api` (they sent none) and request playable video
  parameters when video is asked for; their analytics subtype follows the requested format.

## Unreleased — breaking interstitial presentation change

**Before upgrading from 0.3.2: audit every `AURemoteConfigInterstitial.load()` call.**
Previously it only loaded inventory. It now presents immediately after a successful load by default,
matching the Android remote interstitial. A call made early to prefetch can therefore display an ad
at that earlier point. Invoke default `load()` only at a publisher-approved presentation opportunity.

To keep the previous load-then-show behavior, opt out **before** loading:

```swift
let ad = AURemoteConfigInterstitial(adConfigId: "placement")
ad.automaticallyShowOnLoad = false
ad.load { result in
    // Loading only. Handle result; call show(from:) at your chosen opportunity.
}
```

Alternatively, use `preload(completion:)`, which never auto-presents, followed by
`showAtOpportunity(from:eligible:)`. A missed opportunity is skipped, never replayed at load completion.
Do not combine these with a second load or a queued automatic show. Apply publisher frequency limits.

This default change applies to the native remote interstitial API. Flutter's explicit load/show
bridge and React Native's `manualControl` flow retain their own presentation contracts.

Remote interstitials now emit Audienzz bid request/response/outcome and Google impression/click events.
A Prebid bid win is an auction result, not proof of the final Google render winner. Render winner and
revenue fields remain absent without evidence. These events require normal Audienzz analytics setup;
they do not change GAM's Ad Exchange render-rate calculation.

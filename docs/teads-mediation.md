# Teads mediation

Teads Media (formerly inRead: outstream video, also image) can serve into remote banner slots
(`AURemoteConfigBannerView`, and the anchor and gallery ads built on it). Teads takes part through
Ad Manager as a **custom event** with Teads' own Google Mobile Ads adapter. It does not bid in
Prebid: Ad Manager picks Teads by the CPM set on its line item or yield group entry.

Requires Xcode 26.2 or later (Teads ships binary frameworks built with Swift 6.2.3).

## App

1. Add the module.

   CocoaPods: Teads publishes its pods from git only, so list them with the subspec:

   ```ruby
   pod 'AudienzziOSSDK/Teads', :git => 'https://github.com/audienzz/audienzz-ios-sdk.git', :tag => '<version>'
   pod 'TeadsSDK',          :git => 'https://github.com/teads/TeadsSDK-iOS.git', :tag => '6.3.0'
   pod 'TeadsAdMobAdapter', :git => 'https://github.com/teads/TeadsSDK-iOS.git', :tag => '6.3.0'
   ```

   Swift Package Manager: the module is the package in `Teads/` (product `AudienzzTeads`). It is
   not a product of the root package on purpose: SwiftPM fetches every dependency of a package, and
   the Teads repository is about 1 GB, which every app would download. Until it has a repository
   of its own, add the `Teads` folder of a checkout as a local package.

2. Register Teads once at startup, **before** `MobileAds.shared.start` and before the first ad
   loads:

   ```swift
   import AudienzzTeads   // SPM only; with CocoaPods it is part of AudienzziOSSDK

   AUTeads.register()
   ```

   This keeps Teads' custom-event classes in the app (an optimised build strips classes nothing
   refers to, and Ad Manager could then not instantiate `GADMAdapterTeadsBanner`) and registers
   Teads with the Audienzz SDK.

3. Recommended: tell Teads which article is on screen. Teads uses the URL for brand safety and
   context, and fills less without it. Set it before the page's ads load:

   ```swift
   AUTeads.articleUrl = "https://example.com/article/123"
   ```

   Only absolute `http(s)://` URLs are sent. `AUTeads.debugLogging = true` turns on Teads' own
   logging (debug builds only).

4. Let the slot's container follow `onAdSizeChanged` (or its intrinsic height): a Teads creative has
   no fixed size (see below).

The publisher's `app-ads.txt` needs Teads' line: `teads.tv, <Teads publisher ID>, DIRECT, 15a9c44f6d26cbe1`.

## Ad Manager

Per Teads placement ID (PID, from Teads):

- A custom event (yield group entry, or a line item with an SDK-mediation creative) with
  - class name `GADMAdapterTeadsBanner`,
  - parameter: the Teads PID,
  - a CPM.
- Targeting: the ad units to serve, **and the key-value `au_teads=1`**. The SDK sends that key only
  from apps that registered Teads and only for slots whose ad config does not switch Teads off, so
  apps without the Teads SDK never get a Teads response they cannot render.
- Sizes: the slot's sizes (Teads' sample requests 300x250). The SDK resizes the slot to the
  creative itself.

The Android adapter class is `tv.teads.adapter.admob.TeadsAdapter`: give the Android ad units their
own custom event.

Teads' test PIDs for Media: 84242, 127546, 127547, 128779, 128780 (never in production).

## Ad config

```json
"mediation": { "teads": { "enabled": false } }
```

switches Teads off for that slot: no `au_teads`, no Teads settings on the request. Absent (or
anything but a boolean) means on, as registering Teads in the app is the opt-in.

## What the SDK does

For each GAM banner view of a slot with Teads on:

- adds `au_teads=1` to the slot's key-values (SDK-owned, like `au_bp`);
- adds Teads' settings (article URL, the banner view registered for resizing) to every request;
- when Teads reports the creative's aspect ratio (on fill and while it plays), resizes the GAM
  banner view to the container's full width and the height Teads computes for it, and reports the
  size through `AURemoteConfigBannerView.onAdSizeChanged` (React Native and Flutter size their
  views from it);
- keeps that size when Google completes the Teads load, instead of the requested 300x250;
- when a later refresh is filled by another source, sizes the banner to that creative as usual;
- drops the binding when the slot is rebuilt or destroyed.

With diagnostics on (`Audienzz.shared.diagnosticsEnabled = true`) the log shows
`AUDZ mediation teads registered=true`, `AUDZ mediation slot partners=teads`,
`AUDZ mediation fill source=… adapter=…` for every fill of such a slot, and
`AUDZ mediation resize width=… height=…`.

Teads' `TeadsAdRatio`, which its mediation delegate hands over, is marked deprecated in Teads 6.3.0
(in favour of Teads' own placements); the build shows that warning until Teads replaces the
mediation API.

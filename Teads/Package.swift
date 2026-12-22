// swift-tools-version:5.9

// Optional Teads mediation for the Audienzz iOS SDK (docs/teads-mediation.md).
//
// A package of its own, not a product of the root package: SwiftPM fetches every dependency of a
// package, even one only an unused product needs, and the Teads repository is about 1 GB. Apps on
// CocoaPods use the `AudienzziOSSDK/Teads` subspec instead.

import PackageDescription

let package = Package(
    name: "AudienzzTeads",
    platforms: [.iOS(.v15)],
    products: [
        .library(name: "AudienzzTeads", targets: ["AudienzzTeads"])
    ],
    dependencies: [
        .package(name: "audienzz-ios-sdk", path: ".."),
        .package(url: "https://github.com/googleads/swift-package-manager-google-mobile-ads.git", from: "13.0.0"),
        .package(url: "https://github.com/teads/TeadsSDK-iOS.git", "6.3.0"..<"7.0.0"),
    ],
    targets: [
        .target(
            name: "AudienzzTeads",
            dependencies: [
                .product(name: "AudienzziOSSDK", package: "audienzz-ios-sdk"),
                .product(name: "GoogleMobileAds", package: "swift-package-manager-google-mobile-ads"),
                .product(name: "TeadsSDK", package: "TeadsSDK-iOS"),
                .product(name: "TeadsAdMobAdapter", package: "TeadsSDK-iOS")
            ]
        ),
        .testTarget(
            name: "AudienzzTeadsTests",
            dependencies: ["AudienzzTeads"]
        )
    ]
)

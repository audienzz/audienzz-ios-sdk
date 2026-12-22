Pod::Spec.new do |spec|
    spec.name     = 'AudienzziOSSDK'
    spec.version  = '0.4.12'
    spec.license  = { :type => 'Apache-2.0', :file => 'LICENSE' }
    spec.homepage = 'https://github.com/audienzz/audienzz-ios-sdk'
    spec.authors  = { 'Audienzz <tech@audienzz.ch>' => 'https://audienzz.ch' }
    spec.summary  = 'iOS implementation of the Audienzz SDK'
    spec.source   = { :git => 'https://github.com/audienzz/audienzz-ios-sdk.git',
                      :tag => '0.4.12' }

    spec.swift_version         = '5.0'
    spec.ios.deployment_target = '15.0'

    spec.static_framework      = true
    spec.requires_arc          = true

    spec.default_subspec       = 'Core'

    spec.subspec 'Core' do |core|
        core.source_files = 'Sources/AudienzziOSSDK/**/*.swift'

        # Analytics reads bid economics from the Prebid targeting keywords + the GMA paid event, so
        # it works identically on SPM and CocoaPods against stock PrebidMobile (no fork required).
        core.dependency 'PrebidMobile', '~> 3.3'
        core.dependency 'PrebidMobileGAMEventHandlers', '~> 3.3'
        core.dependency 'SQLite.swift', '~> 0.14'
        core.dependency 'Google-Mobile-Ads-SDK', '~> 13.0'
        core.dependency 'GoogleAds-IMA-iOS-SDK', '~> 3.26'
    end

    # Optional Teads mediation (docs/teads-mediation.md): `pod 'AudienzziOSSDK/Teads'`. Teads
    # publishes its pods from git only, so the app's Podfile also lists `TeadsSDK` and
    # `TeadsAdMobAdapter` with `:git => 'https://github.com/teads/TeadsSDK-iOS.git', :tag => '6.3.0'`.
    spec.subspec 'Teads' do |teads|
        teads.source_files = 'Teads/Sources/AudienzzTeads/**/*.swift'
        teads.dependency 'AudienzziOSSDK/Core'
        teads.dependency 'TeadsAdMobAdapter', '~> 6.3'
    end
end

Pod::Spec.new do |spec|
    spec.name     = 'AudienzziOSSDK'
    spec.version  = '0.4.10'
    spec.license  = { :type => 'Apache-2.0', :file => 'LICENSE' }
    spec.homepage = 'https://github.com/audienzz/audienzz-ios-sdk'
    spec.authors  = { 'Audienzz <tech@audienzz.ch>' => 'https://audienzz.ch' }
    spec.summary  = 'iOS implementation of the Audienzz SDK'
    spec.source   = { :git => 'https://github.com/audienzz/audienzz-ios-sdk.git',
                      :tag => '0.4.10' }

    spec.swift_version         = '5.0'
    spec.ios.deployment_target = '15.0'

    spec.static_framework      = true
    spec.requires_arc          = true

    spec.source_files          = 'Sources/**/*.swift'
    spec.exclude_files         = 'Tests', 'Examples'

    # Analytics reads bid economics from the Prebid targeting keywords + the GMA paid event, so it
    # works identically on SPM and CocoaPods against stock PrebidMobile (no fork required).
    spec.dependency 'PrebidMobile', '~> 3.3'
    spec.dependency 'PrebidMobileGAMEventHandlers', '~> 3.3'
    spec.dependency 'SQLite.swift', '~> 0.14'
    spec.dependency 'Google-Mobile-Ads-SDK', '~> 13.0'
    spec.dependency 'GoogleAds-IMA-iOS-SDK', '~> 3.26'
end

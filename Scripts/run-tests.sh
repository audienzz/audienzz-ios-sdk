#!/usr/bin/env bash
# Runs the SPM test target.
#
# `xcodebuild test` in the repo root does not work: ExampleApp.xcworkspace sits next to
# Package.swift and xcodebuild prefers the workspace, whose AudienzziOSSDK scheme has no test
# bundle ("no test bundles available to test"). Building a directory that contains only the
# package makes xcodebuild pick up the package's own scheme instead.
#
# PREBID_VERSION=3.4.1 Scripts/run-tests.sh [destination]
#   runs the suite against exactly that PrebidMobile version instead of the pinned one. CocoaPods
#   apps (React Native, Flutter) can only get up to 3.4.1 (Prebid 3.5.0 ships no podspec), so the
#   SDK has to keep compiling and passing there as well as on the SPM version.
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DEST="${1:-platform=iOS Simulator,name=iPhone 17}"
PREBID_VERSION="${PREBID_VERSION:-}"

WORKDIR="$(mktemp -d)"
trap 'rm -rf "$WORKDIR"' EXIT

# The podspec is linked so a test can read it: it and AUSDKVersion are two independent literals
# that must agree, and nothing else enforces that.
for entry in Sources Tests AudienzziOSSDK.podspec; do
    ln -s "$REPO/$entry" "$WORKDIR/$entry"
done

if [[ -z "$PREBID_VERSION" ]]; then
    ln -s "$REPO/Package.swift" "$WORKDIR/Package.swift"
    ln -s "$REPO/Package.resolved" "$WORKDIR/Package.resolved"
else
    # A copy with the Prebid requirement replaced and no Package.resolved, so SPM resolves the
    # other dependencies afresh around the requested Prebid.
    sed -E "s#(prebid-mobile-ios\.git\", )from: \"[^\"]+\"#\1exact: \"$PREBID_VERSION\"#" \
        "$REPO/Package.swift" > "$WORKDIR/Package.swift"
    if ! grep -q "exact: \"$PREBID_VERSION\"" "$WORKDIR/Package.swift"; then
        echo "Could not pin PrebidMobile to $PREBID_VERSION in Package.swift" >&2
        exit 1
    fi
    echo "Testing against PrebidMobile $PREBID_VERSION"
fi

cd "$WORKDIR"
xcodebuild test -scheme AudienzziOSSDK -destination "$DEST"

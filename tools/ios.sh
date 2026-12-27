#!/usr/bin/env bash
set -euo pipefail

repo=$(cd -- "$(dirname -- "$0")/.." && pwd -P)
cache="$repo/.build/ios"
project="$repo/ios/PartRun.xcodeproj"

fail() {
    printf '%s\n' "$*" >&2
    exit 1
}

prepare_cache() {
    if [[ -L "$repo/.build" || -L "$cache" ]]; then
        fail "PartRun's build directory must be inside this checkout."
    fi
    mkdir -p -- "$cache"
}

generate_project() {
    command -v xcodegen >/dev/null || fail "Install XcodeGen to generate the PartRun project."
    xcodegen generate --spec "$repo/ios/project.yml" --project "$repo/ios"
}

case "${1:-doctor}" in
    clean)
        prepare_cache
        rm -rf -- "$cache/DerivedData" "$cache/SourcePackages"
        printf 'Cleared checkout-local Xcode build caches under %s\n' "$cache"
        ;;
    doctor)
        [[ "$(uname -s)" == Darwin ]] || fail "Run the iOS toolchain checks on macOS."
        sw_vers
        printf 'Architecture: %s\nActive developer directory: ' "$(uname -m)"
        xcode-select -p
        xcodebuild -version
        printf 'iPhoneSimulator SDK: '
        xcrun --sdk iphonesimulator --show-sdk-version
        xcrun simctl list runtimes
        df -h "$repo"
        ;;
    prepare)
        [[ "$(uname -s)" == Darwin ]] || fail "Prepare the iPhone simulator on macOS."
        runtime=${2:-com.apple.CoreSimulator.SimRuntime.iOS-26-2}
        device_name='PartRun iPhone 17'
        device_type=com.apple.CoreSimulator.SimDeviceType.iPhone-17
        device_id=$(xcrun simctl list --json devices available | python3 -c '
import json
import sys

runtime, name = sys.argv[1:]
devices = json.load(sys.stdin)["devices"].get(runtime, [])
print(next((device["udid"] for device in devices if device["name"] == name), ""))
' "$runtime" "$device_name")
        if [[ -n "$device_id" ]]; then
            printf 'Available: %s (%s)\n' "$device_name" "$device_id"
        else
            device_id=$(xcrun simctl create "$device_name" "$device_type" "$runtime")
            printf 'Created %s (%s)\n' "$device_name" "$device_id"
        fi
        ;;
    smoke)
        [[ "$(uname -s)" == Darwin ]] || fail "Run the iOS smoke build on macOS."
        prepare_cache
        scratch=$(mktemp -d "$cache/smoke.XXXXXX")
        trap 'rm -rf -- "$scratch"' EXIT
        sdk=$(xcrun --sdk iphonesimulator --show-sdk-path)
        version=$(xcrun --sdk iphonesimulator --show-sdk-version)
        swift=$(xcrun --sdk iphonesimulator --find swiftc)
        target="$(uname -m)-apple-ios${version}-simulator"
        cat > "$scratch/main.swift" <<'EOF'
import SwiftUI

let screen = Text(verbatim: "PartRun toolchain smoke")
EOF
        "$swift" -sdk "$sdk" -target "$target" \
            -module-cache-path "$scratch/ModuleCache" "$scratch/main.swift" -o "$scratch/partrun-smoke"
        file "$scratch/partrun-smoke"
        printf 'Compiled and linked a SwiftUI simulator binary for %s\n' "$target"
        ;;
    check-models)
        python3 "$repo/tools/check-strings.py"
        prepare_cache
        xcrun swiftc "$repo/ios/PartRun/Models.swift" "$repo/ios/PartRun/Inventory.swift" "$repo/ios/PartRun/Relay.swift" "$repo/ios/PartRun/Expedition.swift" "$repo/ios/PartRun/Build.swift" "$repo/ios/PartRun/ModelBundle.swift" "$repo/ios/PartRun/Money.swift" "$repo/ios/PartRun/InventoryFilter.swift" "$repo/ios/Checks/main.swift" -o "$cache/check-models"
        "$cache/check-models" "$repo/ios/PartRunUITests/cart.prm"
        ;;
    build|build-tests|test)
        [[ "$(uname -s)" == Darwin ]] || fail "Run iOS builds and tests on macOS."
        action=$1
        shift
        if [[ "$action" != build ]]; then
            [[ $# -ge 1 ]] || fail "Usage: tools/ios.sh $action 'platform=iOS Simulator,id=UUID' [-only-testing:PartRunUITests/PartRunUITests/TEST ...]"
            destination=$1
            shift
        else
            [[ $# == 0 ]] || fail "Usage: tools/ios.sh build"
            destination='generic/platform=iOS Simulator'
        fi
        prepare_cache
        generate_project
        arguments=(-project "$project" -scheme PartRun -destination "$destination"
            -derivedDataPath "$cache/DerivedData" -clonedSourcePackagesDirPath "$cache/SourcePackages")
        if [[ "$action" == build ]]; then
            xcodebuild -quiet "${arguments[@]}" build CODE_SIGNING_ALLOWED=NO
        elif [[ "$action" == build-tests ]]; then
            xcodebuild -quiet "${arguments[@]}" build-for-testing CODE_SIGNING_ALLOWED=NO
        else
            # On GitHub the log is all there is when a run dies, so it names each test.
            [[ -n "${CI:-}" ]] || arguments+=(-quiet)
            results="$(mktemp -d "$cache/test.XXXXXX")/PartRun.xcresult"
            status=0
            xcodebuild "${arguments[@]}" -parallel-testing-enabled NO \
                -resultBundlePath "$results" "$@" test CODE_SIGNING_ALLOWED=NO || status=$?
            if [[ -d "$results" ]]; then
                xcrun xcresulttool get test-results summary --path "$results" --compact | python3 -c '
import json
import sys

summary = json.load(sys.stdin)
passed = summary.get("passedTests", 0)
failed = summary.get("failedTests", 0)
print(f"Passed: {passed}. Failed: {failed}.")
if failed or not passed or summary.get("result") != "Passed":
    for failure in summary.get("testFailures", []):
        print(failure.get("testName", "Test"), failure.get("failureText", "failed"), file=sys.stderr)
    sys.exit(1)
'
            else
                fail "Xcode did not produce a test result bundle."
            fi
            exit "$status"
        fi
        ;;
    ipa)
        [[ "$(uname -s)" == Darwin ]] || fail "Package iOS builds on macOS."
        prepare_cache
        generate_project
        xcodebuild -quiet -project "$project" -scheme PartRun -configuration Debug \
            -sdk iphoneos -destination 'generic/platform=iOS' -derivedDataPath "$cache/DerivedData" \
            build ARCHS=arm64 SWIFT_OPTIMIZATION_LEVEL=-O ENABLE_DEBUG_DYLIB=NO CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY=
        scratch=$(mktemp -d "$cache/ipa.XXXXXX")
        trap 'rm -rf -- "$scratch"' EXIT
        mkdir -p "$scratch/Payload"
        app="$scratch/Payload/PartRun.app"
        ditto "$cache/DerivedData/Build/Products/Debug-iphoneos/PartRun.app" "$app"
        if codesign -d "$app" >/dev/null 2>&1; then
            codesign --remove-signature "$app"
        fi
        [[ "$(lipo -archs "$app/PartRun")" == arm64 ]] || fail "Expected an arm64 device binary."
        [[ ! -e "$app/embedded.mobileprovision" ]] || fail "Expected an unsigned app bundle."
        if [[ -n "$(find "$app" \( -name '*.xctest' -o -name 'XCTest*.framework' -o -name 'cart.prm' \) -print -quit)" ]]; then
            fail "Test bundle, XCTest framework or UI test fixture found in the app."
        fi
        ditto -c -k --keepParent "$scratch/Payload" "$scratch/PartRun.ipa"
        mv -f "$scratch/PartRun.ipa" "$cache/PartRun.ipa"
        shasum -a 256 "$cache/PartRun.ipa"
        ;;
    *)
        fail "Usage: tools/ios.sh {doctor|clean|prepare [RUNTIME]|smoke|check-models|build|build-tests DESTINATION|test DESTINATION|ipa}"
        ;;
esac

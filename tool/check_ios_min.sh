#!/usr/bin/env bash
# Compiles every Swift file of the iOS plugin for a real iPhone at the oldest iOS the
# plugin promises (Package.swift), so an API from a newer iOS fails here and not in a
# customer's App Store build. A `flutter build ios` is not enough: a recent Xcode
# raises an old minimum on its own and hides the error. Needs Xcode and Flutter.
set -euo pipefail
cd "$(dirname "$0")/.."

min=$(sed -n 's/.*\.iOS("\([0-9.]*\)").*/\1/p' ios/nabrila/Package.swift)
podspec_min=$(sed -n "s/.*s\.platform *= *:ios, *'\([0-9.]*\)'.*/\1/p" ios/nabrila.podspec)
if [[ -z "$min" || "$min" != "$podspec_min" ]]; then
  echo "iOS minimum differs: Package.swift '$min', nabrila.podspec '$podspec_min'" >&2
  exit 1
fi

flutter precache --ios >/dev/null
root=$(flutter --version --machine | python3 -c 'import json,sys; print(json.load(sys.stdin)["flutterRoot"])')
framework="$root/bin/cache/artifacts/engine/ios-release/Flutter.xcframework/ios-arm64"
sdk=$(xcrun --sdk iphoneos --show-sdk-path)

xcrun swiftc -typecheck -target "arm64-apple-ios$min" -sdk "$sdk" -F "$framework" \
  ios/nabrila/Sources/nabrila/*.swift ios/nabrila/Sources/nabrila/core/*.swift
echo "Swift compiles for iOS $min"

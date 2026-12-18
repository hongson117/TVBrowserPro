#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."

if ! command -v xcodegen >/dev/null 2>&1; then
  echo "Installing XcodeGen via Homebrew..."
  brew install xcodegen
fi

echo "==> Running TVBrowserCore tests..."
(cd Packages/TVBrowserCore && swift test)

echo "==> Generating TVBrowserPro.xcodeproj..."
xcodegen generate

echo "==> Archiving TVBrowserPro (tvOS arm64 unsigned)..."
rm -rf build
xcodebuild archive \
  -project TVBrowserPro.xcodeproj \
  -scheme TVBrowserPro \
  -destination "generic/platform=tvOS" \
  -archivePath build/TVBrowserPro.xcarchive \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  AD_HOC_CODE_SIGNING_ALLOWED=YES

echo "==> Packaging build/TVBrowserPro.ipa..."
mkdir -p build/tvOS/Payload
cp -R build/TVBrowserPro.xcarchive/Products/Applications/TVBrowserPro.app build/tvOS/Payload/
cp Sources/AppIcon*.png build/tvOS/Payload/TVBrowserPro.app/ || true
cp Sources/Icon*.png build/tvOS/Payload/TVBrowserPro.app/ || true
(cd build/tvOS && zip -r -q ../TVBrowserPro.ipa Payload)

echo "==> Done: build/TVBrowserPro.ipa"
ls -lh build/TVBrowserPro.ipa

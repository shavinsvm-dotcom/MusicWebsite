#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"

if ! command -v xcodegen >/dev/null 2>&1; then
  echo "Install XcodeGen first: brew install xcodegen" >&2
  exit 1
fi

xcodegen generate

xcodebuild \
  -project MOTIF.xcodeproj \
  -scheme MOTIF \
  -configuration Release \
  -sdk iphoneos \
  -derivedDataPath build \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY=""

rm -rf Payload MOTIF.ipa MOTIF.ipa.sha256
mkdir Payload
cp -R build/Build/Products/Release-iphoneos/MOTIF.app Payload/

# The app and its widget extension share data through one App Group. An
# unsigned IPA carries that group only if it is in the ad-hoc signature, so
# sign the extension first, then the app, with that group as the only
# entitlement. Without it the widget installs but stays empty.
GROUP=$(sed -n 's/.*static let appGroup = "\([^"]*\)".*/\1/p' MOTIF/SharedNowPlaying.swift | head -n 1)
test -n "$GROUP"
ENTITLEMENTS=$(mktemp)
cat > "$ENTITLEMENTS" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>com.apple.security.application-groups</key>
    <array>
        <string>$GROUP</string>
    </array>
</dict>
</plist>
EOF

codesign --force --sign - --entitlements "$ENTITLEMENTS" --timestamp=none \
  Payload/MOTIF.app/PlugIns/MOTIFWidgets.appex
codesign --force --sign - --entitlements "$ENTITLEMENTS" --timestamp=none \
  Payload/MOTIF.app
codesign --verify --deep --strict Payload/MOTIF.app
rm -f "$ENTITLEMENTS"

zip -qry MOTIF.ipa Payload
shasum -a 256 MOTIF.ipa > MOTIF.ipa.sha256

echo "Built $(pwd)/MOTIF.ipa"
echo "Check it with: shasum -a 256 -c MOTIF.ipa.sha256"

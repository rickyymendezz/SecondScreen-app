#!/bin/bash
# Makes SecondScreen-<version>.dmg, signed with Developer ID and approved by Apple's notary service.
#
#   ./make-download.sh TEAM_ID NEW_FOLDER
#
# The Mac needs a "Developer ID Application" certificate of that team, and Xcode must be signed in to its account.
set -euo pipefail
cd "$(dirname "$0")"

if [ $# -ne 2 ]; then
    echo "Usage: $0 TEAM_ID NEW_FOLDER" >&2
    exit 2
fi
team=$1
mkdir "$2"  # fails if it exists, so that nothing old ends up in the download
out=$(cd "$2" && pwd)
archive=$out/SecondScreen.xcarchive

echo "Building…"
xcodebuild archive -quiet -project SecondScreen.xcodeproj -scheme "SecondScreen Mac" -configuration Release \
    -destination "generic/platform=macOS" -derivedDataPath "$out/build" -archivePath "$archive" \
    DEVELOPMENT_TEAM="$team"

echo "Signing and sending it to Apple…"
cat > "$out/export.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>method</key><string>developer-id</string>
    <key>destination</key><string>upload</string>
    <key>signingStyle</key><string>manual</string>
    <key>signingCertificate</key><string>Developer ID Application</string>
    <key>teamID</key><string>$team</string>
</dict>
</plist>
PLIST
xcodebuild -exportArchive -archivePath "$archive" -exportOptionsPlist "$out/export.plist" \
    -exportPath "$out/upload" -allowProvisioningUpdates

echo "Waiting for Apple's answer…"
disk=$out/disk
for attempt in $(seq 1 60); do
    if xcodebuild -exportNotarizedApp -archivePath "$archive" -exportPath "$disk" > "$out/notary.log" 2>&1; then break; fi
    if [ "$attempt" -eq 60 ]; then
        cat "$out/notary.log" >&2
        exit 1
    fi
    sleep 30
done

app=$disk/SecondScreen.app
codesign --verify --deep --strict "$app"
xcrun stapler validate "$app"
spctl --assess --type execute --verbose "$app"

version=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$app/Contents/Info.plist")
ln -s /Applications "$disk/Applications"
hdiutil create -quiet -volname SecondScreen -srcfolder "$disk" -format ULMO "$out/SecondScreen-$version.dmg"
shasum -a 256 "$out/SecondScreen-$version.dmg"

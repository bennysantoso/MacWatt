#!/bin/sh
set -eu
cd "$(dirname "$0")"
export MACOSX_DEPLOYMENT_TARGET=14.0
mkdir -p build
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
app=build/MacWatt.app
mkdir -p "$app/Contents/MacOS"
cp app/Info.plist "$app/Contents/"
for unit in hardware sensors; do
    clang -fobjc-arc -O2 -c "$unit.m" -o "$tmp/$unit.o"
done
"${RUSTC:-rustc}" --edition 2021 --cfg macwatt_app -A dead_code --crate-type staticlib -C panic=abort -O app/bridge.rs -o "$tmp/libengine.a"
# swiftc ignores MACOSX_DEPLOYMENT_TARGET and defaults to the build Mac's macOS.
xcrun swiftc -target "arm64-apple-macos$MACOSX_DEPLOYMENT_TARGET" -module-cache-path "$PWD/build/ModuleCache" -parse-as-library -O -import-objc-header app/Bridge.h app/MacWatt.swift app/Channels.swift app/BatteryProfile.swift app/Apps.swift \
    "$tmp/libengine.a" "$tmp/hardware.o" "$tmp/sensors.o" -framework IOKit -framework Foundation \
    -o "$app/Contents/MacOS/MacWatt"
"${RUSTC:-rustc}" --edition=2021 -O main.rs -C link-arg="$tmp/sensors.o" -C link-arg="$tmp/hardware.o" -l framework=Foundation -l framework=IOKit -l objc -o "$app/Contents/MacOS/Probe"
codesign --force --sign - "$app/Contents/MacOS/Probe"
mkdir -p "$app/Contents/Resources"
cp LICENSE "$app/Contents/Resources/LICENSE"
xcrun swiftc -module-cache-path "$PWD/build/ModuleCache" app/Icon.swift -o "$tmp/icon"
"$tmp/icon" "$app/Contents/Resources/MacWatt.icns"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
echo "$app"

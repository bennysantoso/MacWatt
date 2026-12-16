#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
sh build.sh --test
sh build-app.sh
app=build/MacWatt.app
version=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
test "$(uname -m)" = arm64
test "${GITHUB_REF_NAME:-v$version}" = "v$version"
for exe in MacWatt Probe; do
    file="$app/Contents/MacOS/$exe"
    test "$(lipo -archs "$file")" = arm64
    if strings "$file" | grep -q '/Users/'; then echo 'Local path in binary' >&2; exit 1; fi
done
out="build/release/v$version"
mkdir -p "$out"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
zip="MacWatt-v$version-arm64.zip"
# Only allow known bundle files into the release archive.
test -z "$(find "$app" -type l -print)"
test -z "$(find "$app" -type f ! -path "$app/Contents/MacOS/Probe" \
    ! -path "$app/Contents/MacOS/MacWatt" ! -path "$app/Contents/Info.plist" \
    ! -path "$app/Contents/Resources/MacWatt.icns" \
    ! -path "$app/Contents/_CodeSignature/CodeResources" -print)"
ditto -c -k --norsrc --noextattr --keepParent "$app" "$tmp/$zip"
ditto -x -k "$tmp/$zip" "$tmp/unpacked"
check="$tmp/unpacked/MacWatt.app"
codesign --verify --strict --deep "$check"
"$check/Contents/MacOS/MacWatt" --check-session
mv "$tmp/$zip" "$out/$zip"
cd "$out"
shasum -a 256 "$zip" > SHA256SUMS.txt
shasum -a 256 -c SHA256SUMS.txt

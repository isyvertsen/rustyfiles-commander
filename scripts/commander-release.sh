#!/bin/bash
# Once per publisher: scripts/commander-release.sh --init
# Build locally: scripts/commander-release.sh
# Build and publish privately: scripts/commander-release.sh --publish
set -euo pipefail
cd "$(dirname "$0")/.."
keys="$HOME/Library/Application Support/RustyFiles Commander"
key="$keys/update-signing.key"
cloud="$HOME/Library/Mobile Documents/com~apple~CloudDocs/RustyFiles Commander"
case "${1:-}" in
    --init)
        if [[ -e "$key" || -L "$key" ]]; then echo "The signing key already exists." >&2; exit 1; fi
        mkdir -p -m 700 "$keys"
        swift scripts/commander-sign.swift "$key" --init
        exit ;;
    --publish|"") ;;
    *) echo "Use --init, --publish or no options." >&2; exit 1 ;;
esac
[[ -f "$key" && ! -L "$key" ]] || { echo "Missing private signing key. Restore it from backup." >&2; exit 1; }
[[ "$(uname -m)" == arm64 ]] || { echo "Build on Apple silicon." >&2; exit 1; }
public=$(swift scripts/commander-sign.swift "$key")
if [[ "${1:-}" == --publish ]]; then
    [[ -d "$(dirname "$cloud")" ]] || { echo "iCloud Drive is unavailable." >&2; exit 1; }
    mkdir -p "$cloud"
    if [[ -f "$cloud/publisher.txt" ]] && [[ "$(cat "$cloud/publisher.txt")" != "$public" ]]; then
        echo "This folder belongs to a different signing key." >&2
        exit 1
    fi
fi
# For Swift-only changes, a previously built Rust library and its matching bindings suffice.
if [[ "${RF_REUSE_RUST:-0}" == 1 ]]; then
    lib=target/mac/release/librf_mac.a
    [[ -f "$lib" && -f macos/Sources/RustyFiles/Generated/RustCore.swift && -d macos/build/rustyfiles.app ]]
    if [[ -n "$(find crates/{rf-mac,rf-core,rf-archive,rf-nearby}/src -name '*.rs' -newer "$lib" -print -quit)" ]]; then
        echo "Rust sources changed. Run a full build." >&2
        exit 1
    fi
    swift build --package-path macos -c release
else
    # Cargo strips release builds by default, and on macOS 27 the stripped macro libraries
    # no longer load ("mis-aligned LINKEDIT string pool"), which stops the build.
    RF_UNIVERSAL=0 CARGO_PROFILE_RELEASE_STRIP=false macos/build.sh release
fi
build=$(date -u +%Y%m%d%H%M%S)
out="$PWD/macos/build/Commander-$build"
mkdir "$out"
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
app="$stage/rustyfiles.app"
ditto macos/build/rustyfiles.app "$app"
if [[ "${RF_REUSE_RUST:-0}" == 1 ]]; then
    bin=$(swift build --package-path macos -c release --show-bin-path)
    cp "$bin/RustyFiles" "$app/Contents/MacOS/RustyFiles"
    python3 macos/tools/l10n.py macos/Sources/RustyFiles macos/Localization "$app/Contents/Resources"
fi
[[ "$(lipo -archs "$app/Contents/MacOS/RustyFiles")" == arm64 ]]
plist="$app/Contents/Info.plist"
plutil -replace CFBundleVersion -string "$build" "$plist"
plutil -insert RFCommanderPublicKey -string "$public" "$plist"
codesign --force --sign - "$app"
codesign --verify --deep --strict "$app"
package="Commander-arm64-$build.rfupdate"
dmg="RustyFiles-Commander-$build-arm64.dmg"
ditto -c -k --keepParent "$app" "$out/update.zip"
swift scripts/commander-sign.swift "$key" "$build" "$out/update.zip" "$out/$package"
rm "$out/update.zip"
ln -s /Applications "$stage/Applications"
hdiutil create -volname 'RustyFiles Commander' -srcfolder "$stage" -fs APFS -format ULFO -quiet "$out/$dmg"
hdiutil verify -quiet "$out/$dmg"
echo "$out/$dmg"
if [[ "${1:-}" == --publish ]]; then
    if [[ ! -e "$cloud/publisher.txt" ]]; then printf '%s\n' "$public" > "$cloud/publisher.txt"; fi
    for name in "$dmg" "$package"; do
        cp -n "$out/$name" "$cloud/.$name.partial"
        cmp "$out/$name" "$cloud/.$name.partial"
        mv -n "$cloud/.$name.partial" "$cloud/$name"
        cmp "$out/$name" "$cloud/$name"
    done
    echo "$cloud/$dmg"
fi

#!/bin/bash
# Test packaging, verification and an atomic replacement against disposable app copies.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir "$work/feed"
swift scripts/commander-sign.swift "$work/key" --init
public=$(swift scripts/commander-sign.swift "$work/key")
for build in 1 2; do
    app="$work/$build/rustyfiles.app"
    mkdir -p "$app/Contents/MacOS"
    echo "int main(void) {return 0;}" | cc -x c - -o "$app/Contents/MacOS/RustyFiles"
    plist="$app/Contents/Info.plist"
    sed 's/__VERSION__/1.0/g' macos/Info.plist > "$plist"
    plutil -replace CFBundleVersion -string "$build" "$plist"
    plutil -insert RFCommanderPublicKey -string "$public" "$plist"
    codesign --force --sign - "$app"
done
ditto -c -k --keepParent "$work/2/rustyfiles.app" "$work/update.zip"
swift scripts/commander-sign.swift "$work/key" 2 "$work/update.zip" "$work/feed/Commander-arm64-2.rfupdate"
swiftc macos/Sources/RustyFiles/CommanderUpdate.swift scripts/commander-update-test.swift -o "$work/check"
"$work/check" "$work" "$public"

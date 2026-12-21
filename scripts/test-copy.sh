#!/bin/zsh
# Runs a separate debug copy ("FF Test") against a sandbox folder: scripts/test-copy.sh <folder>
set -e
cd "${0:h}/.."
home=${1:?usage: scripts/test-copy.sh <folder to use as home>}
swift build --build-system native -Xswiftc -module-cache-path -Xswiftc "$PWD/.build/modules" --product FastFinder -j 4 2>&1 | grep -E "error|complete"
app="build/FF Test.app"
pkill -f "$app/Contents/MacOS/Volet" || true
rm -rf "$app"; cp -R "build/Volet.app" "$app"; rm "$app/Contents/MacOS/Volet"
cp .build/debug/FastFinder "$app/Contents/MacOS/Volet"
for k in CFBundleName CFBundleDisplayName; do plutil -replace $k -string "FF Test" "$app/Contents/Info.plist"; done
plutil -replace CFBundleIdentifier -string com.simonjoliveau.volet.test "$app/Contents/Info.plist"
./scripts/sign.sh "$app" 2>/dev/null
open -g --env FF_HOME="$home" "$app"

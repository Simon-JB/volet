#!/bin/zsh
# Runs the engine tests, with a small disk image mounted to exercise cross-disk moves.
set -e
cd "${0:h}/.."
tmp=$(mktemp -d)
hdiutil create -quiet -size 12m -fs APFS -volname FFTest "$tmp/v.dmg"
mkdir "$tmp/mnt"
hdiutil attach -quiet -nobrowse -mountpoint "$tmp/mnt" "$tmp/v.dmg"
trap 'hdiutil detach -quiet -force "$tmp/mnt"; rm -rf "$tmp"' EXIT

# Without full Xcode, the Testing framework has to be located by hand.
flags=()
clt=/Library/Developer/CommandLineTools/Library/Developer
if [[ "$(xcode-select -p)" == *CommandLineTools* ]]; then
  flags=(-Xswiftc -F -Xswiftc $clt/Frameworks -Xlinker -F -Xlinker $clt/Frameworks
         -Xlinker -rpath -Xlinker $clt/Frameworks -Xlinker -rpath -Xlinker $clt/usr/lib)
fi
FF_OTHER_VOLUME="$tmp/mnt" swift test --build-system native -Xswiftc -module-cache-path -Xswiftc "$PWD/.build/modules" --scratch-path .build/tests -j 4 $flags "$@"

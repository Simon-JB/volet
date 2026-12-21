#!/bin/zsh
# Signs an app: scripts/sign.sh <app>
# macOS ties permissions (Documents, Full Disk Access…) to the signature. With a certificate it stays the
# same from build to build; without one, every build counts as a new app and macOS asks again.
set -e
# The certificate used for releases comes first, so that permissions given to a build hold for the release too.
ids=$(security find-identity -v -p codesigning)
id=$(awk '/"Developer ID Application/ {print $2; exit}' <<< $ids)
[[ -n $id ]] || id=$(awk '/"Apple (Development|Distribution)/ {print $2; exit}' <<< $ids)
if [[ -n $id ]]; then
  codesign --force --timestamp=none --sign $id "$1"
else
  echo "No Apple certificate found: signed for this build only, so macOS will ask for permissions again."
  codesign --force --sign - "$1"
fi

#!/bin/zsh
# Makes "build/release/Volet-<version>.dmg", ready for others to download: scripts/release.sh
#
# Needs, once:
#   1. a "Developer ID Application" certificate with its private key, in the login keychain;
#   2. Apple credentials for notarization, kept in the keychain under the name "volet":
#        xcrun notarytool store-credentials volet --apple-id <email> --team-id <team>
#
# "scripts/release.sh --trial" skips Apple's check and takes any Apple certificate. The result opens
# on this Mac only, and shows whether the app and the disk image are put together properly.
set -eo pipefail
cd "${0:h}/.."
profile=${NOTARY_PROFILE:-volet}
[[ $1 == --trial ]] && trial=1 || trial=
find_id() { security find-identity -v -p codesigning | awk -v kind="$1" '$0 ~ kind {print $2; exit}' }

id=$(find_id '"Developer ID Application')
[[ -z $id && -n $trial ]] && id=$(find_id '"Apple (Distribution|Development)')
if [[ -z $id ]]; then
  echo "No \"Developer ID Application\" certificate with its private key in the keychain. See the top of $0." >&2
  exit 1
fi
if [[ -z $trial ]] && ! xcrun notarytool history --keychain-profile "$profile" > /dev/null 2>&1; then
  echo "Apple didn't accept the credentials named \"$profile\", or there are none. See the top of $0." >&2
  exit 1
fi

./scripts/build-app.sh release
out=build/release; stage=$out/stage
rm -rf "$out"; mkdir -p "$stage"
ditto build/Volet.app "$stage/Volet.app"
version=$(plutil -extract CFBundleShortVersionString raw "$stage/Volet.app/Contents/Info.plist")
dmg="$out/Volet-$version.dmg"
# Notarization asks for the hardened runtime and a signature with a date Apple vouches for.
[[ -n $trial ]] && stamp=--timestamp=none || stamp=--timestamp
codesign --force --options runtime $stamp --sign $id "$stage/Volet.app"
codesign --verify --strict --deep "$stage/Volet.app"

# Apple's answer is attached to the app as well as the disk image, so that both open without a connection.
notarize() {
  xcrun notarytool submit "$1" --keychain-profile "$profile" --wait | tee "$out/notary.txt"
  grep -q "status: Accepted" "$out/notary.txt" || { echo "Apple refused it. Its reasons: xcrun notarytool log <id> --keychain-profile $profile" >&2; exit 1 }
}
if [[ -z $trial ]]; then
  ditto -c -k --keepParent "$stage/Volet.app" "$out/Volet.zip"
  notarize "$out/Volet.zip"
  xcrun stapler staple "$stage/Volet.app"
  rm "$out/Volet.zip"
fi
ln -s /Applications "$stage/Applications"
hdiutil create -quiet -volname Volet -srcfolder "$stage" -fs APFS -format ULFO "$dmg"
codesign --force $stamp --sign $id "$dmg"
if [[ -z $trial ]]; then
  notarize "$dmg"
  xcrun stapler staple "$dmg"
  spctl --assess --type open --context context:primary-signature --verbose "$dmg"
  spctl --assess --type execute --verbose "$stage/Volet.app"
fi
rm -rf "$stage" "$out/notary.txt"
echo "Built $dmg${trial:+ (trial: for this Mac only)}"

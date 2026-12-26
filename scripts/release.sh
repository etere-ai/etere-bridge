#!/bin/zsh
# SPDX-License-Identifier: GPL-2.0-or-later
# Makes the disk image people download: app signed with a Developer ID and
# notarized, licences, and the source code it was built from.
#
# Needs a "Developer ID Application" certificate in the keychain, and an App
# Store Connect key for the notary. The key stays out of the repository: put
# ASC_PRIVATE_KEY_PATH, ASC_KEY_ID and ASC_ISSUER_ID in the environment, or in
# the file ASC_ENV points to.
set -eu
root=${0:A:h:h}
cd "$root"
source App/VERSION
identity=${SIGNING_IDENTITY:-Developer ID Application}
asc=${ASC_ENV:-$HOME/.secrets/appstoreconnect-api.env}

security find-identity -v -p codesigning | grep -q "$identity" || { echo "No \"$identity\" certificate in the keychain"; exit 1 }
# The archive in the image must be the source of the app next to it.
[[ -z $(git status --porcelain) ]] || { echo "Commit first: the source in the image comes from git"; exit 1 }
[[ -n ${ASC_KEY_ID:-} || ! -f $asc ]] || source "$asc"
: ${ASC_PRIVATE_KEY_PATH:?} ${ASC_KEY_ID:?} ${ASC_ISSUER_ID:?}

notarize() {
    xcrun notarytool submit "$1" --wait --timeout 30m \
        --key "$ASC_PRIVATE_KEY_PATH" --key-id "$ASC_KEY_ID" --issuer "$ASC_ISSUER_ID" | tee "$out/notary.log" | grep -E 'status:'
    grep -q 'status: Accepted' "$out/notary.log"
}

out="$root/build.noindex/release"
rm -rf "$out"
mkdir -p "$out/image"
# SKIP_BUILD=1 takes the app build-app.sh has just made.
if [[ ${SKIP_BUILD:-} != 1 ]]; then scripts/build-app.sh; fi
ditto "build.noindex/app/Etere Bridge.app" "$out/image/Etere Bridge.app"
app="$out/image/Etere Bridge.app"
for helper in rigctld RigKeeper; do
    codesign --force --options runtime --timestamp -s "$identity" -i "com.etereai.bridge.${helper:l}" "$app/Contents/Helpers/$helper"
done
codesign --force --options runtime --timestamp -s "$identity" "$app"
codesign --verify --strict --deep "$app"

# The app gets a ticket of its own, so it opens without internet once copied out.
ditto -c -k --keepParent "$app" "$out/app.zip"
notarize "$out/app.zip"
xcrun stapler staple -q "$app"

name="EtereBridge-$VERSION-beta"
git archive --format=tar.gz --prefix="$name-source/" -o "$out/image/$name-source.tar.gz" HEAD
# rigctld is built from this archive and scripts/build-hamlib.sh.
cp build.noindex/hamlib/hamlib-*.tar.gz "$out/image/"
cp "$out/image/"*.tar.gz "$out/"
cp LICENSE "$out/image/LICENSE.txt"
cp ThirdParty/libusb/COPYING "$out/image/LGPL-2.1.txt"
ln -s /Applications "$out/image/Applications"
hdiutil create -quiet -volname "Etere Bridge" -srcfolder "$out/image" -format UDZO -fs HFS+ "$out/$name.dmg"
codesign --force --timestamp -s "$identity" "$out/$name.dmg"
notarize "$out/$name.dmg"
xcrun stapler staple -q "$out/$name.dmg"

spctl -a -vv "$app"
spctl -a -vv -t open --context context:primary-signature "$out/$name.dmg"
# One copy of the app is enough for Launchpad and Spotlight.
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u "$app" 2>/dev/null || true
rm -rf "$out/image" "$out/app.zip"
# Without these the crash reports of this version cannot be read.
symbols="${DSYM_ARCHIVE:-$HOME/Library/Mobile Documents/com~apple~CloudDocs/Etere/dsym}/EtereBridge-$VERSION-$BUILD"
mkdir -p "$symbols"
cp -R build.noindex/dsym/*.dSYM "$symbols/"
shasum -a 256 "$out/$name.dmg" "$out/"*.tar.gz

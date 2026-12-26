#!/bin/zsh
# SPDX-License-Identifier: GPL-2.0-or-later
# Builds "Etere Bridge.app" for Apple silicon and Intel in build.noindex/app.
# Signed for this Mac only; scripts/release.sh signs it for everybody else.
set -eu
root=${0:A:h:h}
cd "$root"
source App/VERSION
flags=(-c release --arch arm64 --arch x86_64 -j 2 --scratch-path build.noindex)
swift build --product EtereBridge "${flags[@]}"
products=$(swift build "${flags[@]}" --show-bin-path)

app="$root/build.noindex/app/Etere Bridge.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources/Licenses"
cp "$products/EtereBridge" "$app/Contents/MacOS/"
sed -e "s/@VERSION@/$VERSION/" -e "s/@BUILD@/$BUILD/" App/Info.plist > "$app/Contents/Info.plist"
cp -R App/en.lproj App/it.lproj App/AppIcon.icns "$app/Contents/Resources/"
cp LICENSE "$app/Contents/Resources/Licenses/GPL-2.0.txt"
cp ThirdParty/libusb/COPYING "$app/Contents/Resources/Licenses/LGPL-2.1.txt"
cp ThirdParty/airspyhf/LICENSE.BSD "$app/Contents/Resources/Licenses/airspyhf-BSD-3-Clause.txt"
codesign --force --options runtime -s - "$app"
echo "$app"

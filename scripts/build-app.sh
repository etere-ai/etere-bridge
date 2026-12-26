#!/bin/zsh
# SPDX-License-Identifier: GPL-2.0-or-later
# Builds "Etere Bridge.app" for Apple silicon and Intel in build.noindex/app.
# Signed for this Mac only; scripts/release.sh signs it for everybody else.
set -eu
root=${0:A:h:h}
cd "$root"
source App/VERSION
flags=(-c release --arch arm64 --arch x86_64 -j 2 --scratch-path build.noindex)
rigctld=$(scripts/build-hamlib.sh)
swift build --product EtereBridge "${flags[@]}"
swift build --product RigKeeper "${flags[@]}"
products=$(swift build "${flags[@]}" --show-bin-path)

app="$root/build.noindex/app/Etere Bridge.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Helpers" "$app/Contents/Resources/Licenses"
cp "$products/EtereBridge" "$app/Contents/MacOS/"
cp "$products/RigKeeper" "$rigctld" "$app/Contents/Helpers/"
# Line numbers go in the dSYMs, to read crash reports with. The programs
# themselves go out without them, and without the folders of this Mac.
rm -rf build.noindex/dsym
mkdir -p build.noindex/dsym
cp -R "$rigctld.dSYM" build.noindex/dsym/
for program in MacOS/EtereBridge Helpers/RigKeeper; do
    dsymutil -o "build.noindex/dsym/${program:t}.dSYM" "$products/${program:t}"
    strip -S "$app/Contents/$program"
done
sed -e "s/@VERSION@/$VERSION/" -e "s/@BUILD@/$BUILD/" App/Info.plist > "$app/Contents/Info.plist"
cp -R App/en.lproj App/it.lproj App/AppIcon.icns "$app/Contents/Resources/"
cp LICENSE "$app/Contents/Resources/Licenses/GPL-2.0.txt"
cp ThirdParty/libusb/COPYING "$app/Contents/Resources/Licenses/LGPL-2.1.txt"
cp ThirdParty/airspyhf/LICENSE.BSD "$app/Contents/Resources/Licenses/airspyhf-BSD-3-Clause.txt"
cp App/airspyone-BSD-3-Clause.txt "$app/Contents/Resources/Licenses/"
codesign --force --options runtime -s - -i com.etereai.bridge.rigctld "$app/Contents/Helpers/rigctld"
codesign --force --options runtime -s - -i com.etereai.bridge.rigkeeper "$app/Contents/Helpers/RigKeeper"
codesign --force --options runtime -s - "$app"
echo "$app"

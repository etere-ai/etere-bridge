#!/bin/zsh
# SPDX-License-Identifier: GPL-2.0-or-later
# Draws the panel off screen, in both languages, in build.noindex/snapshots.
set -eu
root=${0:A:h:h}
cd "$root"
swift build --product Snapshots -j 2 --scratch-path build.noindex
tool="$root/build.noindex/snapshots/tool"
rm -rf "$root/build.noindex/snapshots"
# Dressed as a bundle, or it would not find the translations.
mkdir -p "$tool/Contents/MacOS" "$tool/Contents/Resources/Licenses"
cp "$(swift build --scratch-path build.noindex --show-bin-path)/Snapshots" "$tool/Contents/MacOS/"
cp -R App/*.lproj "$tool/Contents/Resources/"
cp LICENSE "$tool/Contents/Resources/Licenses/GPL-2.0.txt"
sed -e 's/>EtereBridge</>Snapshots</' -e 's/com.etereai.bridge/com.etereai.bridge.snapshots/' App/Info.plist > "$tool/Contents/Info.plist"
for language in en it; do
    mkdir -p "build.noindex/snapshots/$language"
    "$tool/Contents/MacOS/Snapshots" "$root/build.noindex/snapshots/$language" -AppleLanguages "($language)" -AppleLocale $language
done

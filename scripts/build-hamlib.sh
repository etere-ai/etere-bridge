#!/bin/zsh
# SPDX-License-Identifier: GPL-2.0-or-later
# Builds rigctld of Hamlib for Apple silicon and Intel in build.noindex/hamlib,
# from the archive pinned in ThirdParty/SOURCES. Static, with nothing from
# Homebrew in it: it asks the system for libSystem only. Without libusb, so the
# few receivers Hamlib drives by USB instead of a serial port are left out.
#
# HAMLIB_ARCHIVE takes an archive already on disk; the sum is checked anyway.
set -eu
root=${0:A:h:h}
IFS='|' read -r name version url sum inside <<< "$(grep '^hamlib|' "$root/ThirdParty/SOURCES")"
work="$root/build.noindex/hamlib"
archive="$work/hamlib-$version.tar.gz"
built="$work/rigctld"
stamp="$sum $(shasum -a 256 < "$0")"
if [[ -x $built && -f $work/stamp && $(<"$work/stamp") == $stamp ]]; then
    echo "$built"
    exit 0
fi

mkdir -p "$work"
if [[ ! -f $archive ]]; then
    if [[ -n ${HAMLIB_ARCHIVE:-} ]]; then cp "$HAMLIB_ARCHIVE" "$archive"; else curl -sfL -o "$archive" "$url"; fi
fi
echo "$sum  $archive" | shasum -a 256 -c - >/dev/null || { rm "$archive"; echo "$archive: not the pinned archive"; exit 1 }
rm -rf "$work/source" "$built" "$built.dSYM"
mkdir "$work/source"
tar xf "$archive" -C "$work/source" --strip-components 1
cd "$work/source"

# Homebrew's pkg-config and headers would bring in libraries other Macs lack.
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
export PKG_CONFIG=/usr/bin/false
./configure --quiet --disable-dependency-tracking --disable-shared --enable-static --disable-html-matrix --disable-pytest \
    --without-libusb --without-readline --without-indi --without-cxx-binding \
    CC="clang -arch arm64 -arch x86_64" CFLAGS="-O2 -g -mmacosx-version-min=15.0 -w" > "$work/build.log" 2>&1
# Everything rigctld is made of, and none of the other programs.
make -j2 SUBDIRS='macros include lib security $(BACKEND_LIST) $(RIG_BACKEND_LIST) $(ROT_BACKEND_LIST) $(AMP_BACKEND_LIST) src' \
    >> "$work/build.log" 2>&1
make -j2 -C tests rigctld >> "$work/build.log" 2>&1
# Kept apart, to read crash reports with; see scripts/symbolicate.sh.
dsymutil -o "$built.dSYM" tests/rigctld 2>> "$work/build.log"
strip -o "$built" tests/rigctld
for arch in arm64 x86_64; do lipo "$built" -verify_arch $arch; done
otool -L "$built" | grep -v ':$' | grep -qv '/usr/lib/libSystem' && { otool -L "$built"; echo "Links more than libSystem"; exit 1 }
print -r -- "$stamp" > "$work/stamp"
rm -rf "$work/source"
echo "$built"

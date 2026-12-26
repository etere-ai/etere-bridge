#!/bin/zsh
# SPDX-License-Identifier: GPL-2.0-or-later
# No long dashes, no keys, in anything that is ours.
set -eu
cd "${0:A:h:h}"
ours=($(git ls-files --cached --others --exclude-standard | grep -vE '^(LICENSE|ThirdParty/(librtlsdr|libusb|airspyhf)/|.*\.icns$)'))
found=0
grep -nF -e $'\u2013' -e $'\u2014' $ours && found=1
grep -nE 'sk-[A-Za-z0-9]{20,}|BEGIN [A-Z ]*PRIVATE KEY-' $ours && found=1
echo "text checked: ${#ours} files"
exit $found

#!/bin/zsh
# SPDX-License-Identifier: GPL-2.0-or-later
# No long dashes, no keys, in anything that is ours.
set -eu
cd "${0:A:h:h}"
ours=($(git ls-files --cached --others --exclude-standard | grep -vE '^(LICENSE|ThirdParty/(librtlsdr|libusb|airspyhf)/|.*\.icns$)'))
! grep -nP '\x{2013}|\x{2014}' $ours
! grep -nE 'sk-[A-Za-z0-9]{20,}|BEGIN [A-Z ]*PRIVATE KEY' $ours
echo "text checked: ${#ours} files"

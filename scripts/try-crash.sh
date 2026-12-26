#!/bin/zsh
# SPDX-License-Identifier: GPL-2.0-or-later
# Crashes copies of the three programs for real, waits for macOS to write the
# reports, then prints what the app would ask to send. Nothing is sent.
# After scripts/snapshots.sh, which builds the copies.
set -eu
cd "${0:A:h:h}"
tool="build.noindex/snapshots/tool/Contents"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
sign() { codesign --force -s - -i "$2" "$1" 2>/dev/null; }
mkdir -p "$work/T.app/Contents/MacOS"
cp "$tool/MacOS/Snapshots" "$work/T.app/Contents/MacOS/EtereBridge"
cp "$tool/Helpers/rigctld" "$tool/Helpers/RigKeeper" "$work/"
sign "$work/T.app/Contents/MacOS/EtereBridge" com.etereai.bridge
sign "$work/rigctld" com.etereai.bridge.rigctld
sign "$work/RigKeeper" com.etereai.bridge.rigkeeper
since=$(date +%s)
touch "$work/before"
"$work/T.app/Contents/MacOS/EtereBridge" --crash "$HOME/somewhere" 2>/dev/null || true
"$work/rigctld" -m 1 -T 127.0.0.1 -t 24533 >/dev/null 2>&1 & rig=$!
sleep 1 | "$work/RigKeeper" /bin/sleep 5 & sleep 0.5
kill -SEGV $rig
pkill -ABRT -f "^$work/RigKeeper" || true
wait || true
for _ in {1..30}; do
    [[ $(find ~/Library/Logs/DiagnosticReports -name '*.ips' -newer "$work/before" \( -name 'EtereBridge*' -o -name 'rigctld*' -o -name 'RigKeeper*' \) | wc -l) -ge 3 ]] && break
    sleep 1
done
"$tool/MacOS/Snapshots" --reports "$since"

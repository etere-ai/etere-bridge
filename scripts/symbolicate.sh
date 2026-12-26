#!/bin/zsh
# SPDX-License-Identifier: GPL-2.0-or-later
# Puts file names and line numbers in a crash report that came from the app:
#   scripts/symbolicate.sh report.txt
# It looks for the dSYM with the same identifier in build.noindex/dsym and in
# DSYM_ARCHIVE, where release.sh leaves them.
set -eu
root=${0:A:h:h}
report=${1:?report.txt}
archive=${DSYM_ARCHIVE:-$HOME/Library/Mobile Documents/com~apple~CloudDocs/Etere/dsym}

typeset -A arch dwarf
while read -r name cpu uuid; do
    arch[$name]=$cpu
    for file in "$root"/build.noindex/dsym/**/Contents/Resources/DWARF/$name(N) "$archive"/**/Contents/Resources/DWARF/$name(N); do
        if dwarfdump --uuid "$file" | grep -qi "$uuid"; then dwarf[$name]=$file; break; fi
    done
    [[ -n ${dwarf[$name]:-} ]] || echo "No dSYM for $name $cpu $uuid" >&2
done < <(tr -d '\r' < "$report" | grep -E '^(EtereBridge|rigctld|RigKeeper) (arm64|x86_64) [0-9A-Fa-f-]{36}$')

tr -d '\r' < "$report" | while IFS= read -r line; do
    if [[ $line =~ '^([0-9]+) (EtereBridge|rigctld|RigKeeper) (0x[0-9a-f]+)' && -n ${dwarf[$match[2]]:-} ]]; then
        print -r -- "$match[1] $match[2] $(atos -o "${dwarf[$match[2]]}" -arch "${arch[$match[2]]}" -offset "$match[3]")"
    else
        print -r -- "$line"
    fi
done

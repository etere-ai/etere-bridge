#!/bin/zsh
# SPDX-License-Identifier: GPL-2.0-or-later
# Downloads the pinned archives again and checks that every file in ThirdParty
# that is not ours is the one upstream published.
set -eu
root=${0:A:h:h}
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
grep -v '^#' "$root/ThirdParty/SOURCES" | while IFS='|' read -r name version url sum inside; do
    mkdir "$work/$name"
    curl -sfL -o "$work/$name.archive" "$url"
    echo "$sum  $work/$name.archive" | shasum -a 256 -c - >/dev/null
    # Not kept here, only built: the sum is all there is to check.
    if [[ ! -d "$root/ThirdParty/$name" ]]; then echo "$name $version: archive as published"; continue; fi
    tar xf "$work/$name.archive" -C "$work/$name" --strip-components 1
    checked=0
    for file in "$root/ThirdParty/$name"/**/*(.); do
        rel=${file#$root/ThirdParty/$name/}
        [[ $rel == *module.modulemap ]] && continue
        found=
        # libairspyhf keeps its public header next to the sources; here it has a folder.
        for place in "$inside/$rel" "$rel" "$inside/src/${rel:t}"; do
            [[ -f "$work/$name/$place" ]] && cmp -s "$file" "$work/$name/$place" && found=1 && break
        done
        [[ -n $found ]] || { echo "DIFFERS: $name/$rel"; exit 1 }
        checked=$((checked + 1))
    done
    echo "$name $version: $checked files as published"
done

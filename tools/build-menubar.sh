#!/bin/sh
set -eu

if [ "$#" -ne 2 ]; then
    echo "usage: $0 MENUBAR_SWIFT OUTPUT" >&2
    exit 2
fi

src=$1
out=$2
mkdir -p "$(dirname "$out")"
tmp="$out.tmp.$$"
trap 'rm -f "$tmp"' EXIT HUP INT TERM
xcrun swiftc -O -swift-version 5 -parse-as-library "$src" -o "$tmp"
chmod 755 "$tmp"
mv "$tmp" "$out"
trap - EXIT HUP INT TERM

#!/bin/bash
# Inspect the final archive, including the copy downloaded from GitHub. Only the build Mac
# needs the SDK tools used to inspect the two executables.
set -euo pipefail
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
pkgutil --expand-full "${1:?pass the path to the installer}" "$work/expanded"
product="$work/expanded"
printers="$product/component.pkg/Payload/Library/Printers"
driver="$printers/BrotherOSS"

for page in welcome conclusion; do
    grep -F "file=\"$page.html\"" "$product/Distribution"
    test -s "$product/Resources/$page.html"
done
for script in printer ppd-identity uninstall as-root; do
    test -x "$driver/scripts/$script.sh"
    bash -n "$driver/scripts/$script.sh"
done

for binary in "$driver/bin/pxltool" "$driver/filter/rastertobrother"; do
    test -x "$binary"
    codesign --verify --strict "$binary"
    lipo -verify_arch arm64 "$binary"
    # A Homebrew, Xcode or checkout library might be present on the build Mac only.
    otool -L "$binary" | awk '
        NR > 1 && $1 !~ /^\/(System\/Library|usr\/lib)\// { print "External library:", $1; bad=1 }
        END { exit (bad || NR < 2) }
    '
done

# Generate the expected models from the packaged tool, with no project files or toolchain.
cd "$work"
env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin "$driver/bin/pxltool" ppd --out "$work/expected"
for ppd in "$work"/expected/Brother-*.ppd; do
    gzip -dc "$printers/PPDs/Contents/Resources/${ppd##*/}.gz" | cmp "$ppd" -
done

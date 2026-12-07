#!/bin/sh
# Regenerates macos/Resources/AppIcon.icns. Needs only the Command Line Tools (swiftc + iconutil).
set -eu
HERE=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
WORK=$(/usr/bin/mktemp -d)
trap '/bin/rm -rf "$WORK"' EXIT
/usr/bin/xcrun swiftc -O -o "$WORK/make-icon" "$HERE/make-icon.swift"
"$WORK/make-icon" "$WORK"
/usr/bin/iconutil -c icns "$WORK/AppIcon.iconset" -o "$HERE/../Resources/AppIcon.icns"

#!/bin/sh
# make-dmg.sh <App.app> <out.dmg>
# Plain drag-to-Applications disk image. Only macOS tools: ditto, hdiutil, ln.
set -eu
APP=$1
OUT=$2
NAME=$(/usr/bin/basename "$APP" .app)
STAGE=$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/zapret-dmg.XXXXXX")
trap '/bin/rm -rf "$STAGE"' EXIT
/usr/bin/ditto "$APP" "$STAGE/$NAME.app"
/bin/ln -s /Applications "$STAGE/Applications"
/bin/rm -f "$OUT"
/usr/bin/hdiutil create -quiet -volname "$NAME" -srcfolder "$STAGE" -fs HFS+ -format UDZO -imagekey zlib-level=9 -ov "$OUT"
/usr/bin/hdiutil verify -quiet "$OUT"
echo "built $OUT"

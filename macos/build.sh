#!/bin/sh
# ./macos/build.sh          builds ZapretMac.app
# ./macos/build.sh debug    builds ZapretMacDebug.app (own name and bundle id, so it can live next to the release app)
set -eu

NAME=ZapretMac
BUNDLE_ID=io.github.flowseal.zapretmac.app
if [ "${1:-}" = debug ]; then
    NAME=ZapretMacDebug
    BUNDLE_ID=io.github.flowseal.zapretmac.app.debug
fi

ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
BUILD="$ROOT/build/macos"
DIST="$ROOT/dist"
APP="$BUILD/$NAME.app"
CONTENTS="$APP/Contents"
MACOS="$CONTENTS/MacOS"
RESOURCES="$CONTENTS/Resources"
SDK=$(/usr/bin/xcrun --sdk macosx --show-sdk-path)
SWIFTC=$(/usr/bin/xcrun -f swiftc)
CLANG=$(/usr/bin/xcrun -f clang)

/bin/rm -rf "$BUILD"
/bin/mkdir -p "$MACOS" "$RESOURCES" "$DIST"
/usr/bin/make -C "$ROOT/nfq2" clean mac CC="$CLANG" SDKROOT="$SDK"
for ARCH in x86_64 arm64; do
    "$SWIFTC" -O -parse-as-library -sdk "$SDK" -target "$ARCH-apple-macos14.0" -framework AppKit "$ROOT"/macos/App/*.swift -o "$BUILD/ZapretMac-$ARCH"
done
/usr/bin/lipo -create "$BUILD/ZapretMac-x86_64" "$BUILD/ZapretMac-arm64" -output "$MACOS/$NAME"
/bin/cp "$ROOT/macos/Info.plist" "$CONTENTS/Info.plist"
if [ "$NAME" != ZapretMac ]; then
    /usr/libexec/PlistBuddy \
        -c "Set :CFBundleExecutable $NAME" \
        -c "Set :CFBundleName $NAME" \
        -c "Set :CFBundleDisplayName $NAME" \
        -c "Set :CFBundleIdentifier $BUNDLE_ID" \
        "$CONTENTS/Info.plist"
fi
/usr/bin/ditto "$ROOT/macos/Resources" "$RESOURCES"
/bin/cp "$ROOT/LICENSE" "$RESOURCES/LICENSE.txt"
/bin/cp "$ROOT/THIRD-PARTY-NOTICES.md" "$RESOURCES/THIRD-PARTY-NOTICES.md"
/usr/bin/ditto "$ROOT/macos/Payload" "$RESOURCES/Payload"
/bin/cp "$ROOT/nfq2/utunws" "$RESOURCES/Payload/bin/utunws"
/bin/chmod 755 "$MACOS/$NAME" "$RESOURCES/Payload/bin/utunws" "$RESOURCES"/Payload/*.sh
/usr/bin/codesign --force --deep --options runtime --sign - "$APP"
/bin/rm -f "$DIST/$NAME-macOS-universal.zip"
/usr/bin/ditto -c -k --sequesterRsrc --keepParent "$APP" "$DIST/$NAME-macOS-universal.zip"
/usr/bin/file "$MACOS/$NAME" "$RESOURCES/Payload/bin/utunws"
/usr/bin/codesign --verify --deep --strict "$APP"

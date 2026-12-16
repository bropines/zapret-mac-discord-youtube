#!/bin/sh
# ./macos/build.sh          builds ZapretMac2.app
# ./macos/build.sh debug    builds ZapretMac2Debug.app (own name and bundle id, so it can live next to the release app)
set -eu

NAME=ZapretMac2
BUNDLE_ID=io.github.flowseal.zapretmac2.app
if [ "${1:-}" = debug ]; then
    NAME=ZapretMac2Debug
    BUNDLE_ID=io.github.flowseal.zapretmac2.app.debug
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
    "$SWIFTC" -O -parse-as-library -sdk "$SDK" -target "$ARCH-apple-macos12.0" -framework AppKit "$ROOT"/macos/App/*.swift -o "$BUILD/ZapretMac2-$ARCH"
done
/usr/bin/lipo -create "$BUILD/ZapretMac2-x86_64" "$BUILD/ZapretMac2-arm64" -output "$MACOS/$NAME"
/bin/cp "$ROOT/macos/Info.plist" "$CONTENTS/Info.plist"
if [ "$NAME" != ZapretMac2 ]; then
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
/bin/cp "$ROOT/nfq2/utunws" "$RESOURCES/Payload/bin/utunws2"
/bin/chmod 755 "$MACOS/$NAME" "$RESOURCES/Payload/bin/utunws2" "$RESOURCES"/Payload/*.sh
/usr/bin/codesign --force --deep --options runtime --sign - "$APP"
/bin/rm -f "$DIST/$NAME-macOS-universal.zip"
/usr/bin/ditto -c -k --sequesterRsrc --keepParent "$APP" "$DIST/$NAME-macOS-universal.zip"
/usr/bin/codesign --verify --deep --strict "$APP"

# Обновления старых версий требуют Universal ZIP. Для ручной установки
# оставляем в каждом образе только нужную архитектуру приложения и движка.
for ARCH in x86_64 arm64; do
    case "$ARCH" in
        x86_64) LABEL=Intel ;;
        arm64) LABEL=Apple-Silicon ;;
    esac
    THIN="$BUILD/$ARCH/$NAME.app"
    /usr/bin/ditto "$APP" "$THIN"
    for BIN in "Contents/MacOS/$NAME" Contents/Resources/Payload/bin/utunws2; do
        /usr/bin/lipo "$APP/$BIN" -thin "$ARCH" -output "$THIN/$BIN"
        test "$(/usr/bin/lipo -archs "$THIN/$BIN")" = "$ARCH"
    done
    /usr/bin/codesign --force --deep --options runtime --sign - "$THIN"
    /usr/bin/codesign --verify --deep --strict "$THIN"
    /bin/sh "$ROOT/macos/make-dmg.sh" "$THIN" "$DIST/$NAME-$LABEL.dmg"
done

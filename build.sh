#!/bin/bash
# Builds build/Adamlon.app for Apple silicon and Intel.
set -euo pipefail
cd "$(dirname "$0")"
[ -e Vendor/.ready ] && [ -e Vendor/resources/nikud-tokenizer.json ] || scripts/deps.sh

APP=build/Adamlon.app
swift build -c release --arch arm64 --arch x86_64 --product Adamlon
BIN=$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)
rm -rf "$APP"
mkdir -p "$APP"/Contents/{MacOS,Frameworks,Resources}
cp "$BIN/Adamlon" "$APP/Contents/MacOS/"
install_name_tool -delete_rpath "$PWD/Vendor/lib" "$APP/Contents/MacOS/Adamlon"
strip -x -o "$APP/Contents/Frameworks/libonnxruntime.1.23.2.dylib" Vendor/lib/libonnxruntime.1.23.2.dylib 2>/dev/null
cp App/Info.plist "$APP/Contents/"
cp App/AppIcon.icns "$APP/Contents/Resources/"
cp -R Vendor/resources "$APP/Contents/Resources/speech"
cp CREDITS.md LICENSE "$APP/Contents/Resources/"

# Signed without a certificate unless SIGN names one. The fixed requirement lets macOS keep the screen permission
# from one build to the next.
SIGN=${SIGN:--}
codesign --force --sign "$SIGN" "$APP/Contents/Frameworks/libonnxruntime.1.23.2.dylib"
if [ "$SIGN" = - ]; then
  codesign --force --sign - -r='designated => identifier "com.adamlon.app"' "$APP"
else
  codesign --force --options runtime --timestamp --sign "$SIGN" "$APP"
fi
codesign --verify --strict "$APP"
echo "Built $APP"

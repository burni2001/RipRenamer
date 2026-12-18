#!/bin/zsh
# Builds RipRenamer.app and packs it into build/RipRenamer.zip and build/RipRenamer.dmg.
# "./build.sh install" also copies the app to ~/Applications.
set -euo pipefail
cd "$(dirname "$0")"

# Build files live outside the project: OneDrive sync interferes with the build.
SCRATCH="$HOME/Library/Caches/RipRenamer-build"
swift build -c release --scratch-path "$SCRATCH"
BIN="$(swift build -c release --scratch-path "$SCRATCH" --show-bin-path)/RipRenamer"

# The app bundle is assembled in the cache too; only the zip and the disk image go to build/.
APP="$SCRATCH/RipRenamer.app"
rm -rf "$APP" build/RipRenamer.app
mkdir -p build
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/RipRenamer"
# SwiftPM stamps the executable with SDK 15.0, which makes macOS 26+ run it in the old look (no Liquid
# Glass). Stamp the real SDK version instead; the minimum OS stays 15.0.
SDK="$(xcrun --sdk macosx --show-sdk-version)"
vtool -set-build-version macos 15.0 "$SDK" -replace -output "$APP/Contents/MacOS/RipRenamer" "$APP/Contents/MacOS/RipRenamer"
cp Resources/Info.plist "$APP/Contents/Info.plist"
# The version comes from the VERSION file (one line, e.g. 0.2.0).
VERSION="$(tr -d '[:space:]' < VERSION)"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $(git rev-list --count HEAD 2>/dev/null || echo 1)" "$APP/Contents/Info.plist"
# Resources/AppIcon.icns is generated from Resources/AppIcon.iconset (iconutil -c icns Resources/AppIcon.iconset).
[[ -f Resources/AppIcon.icns ]] && cp Resources/AppIcon.icns "$APP/Contents/Resources/"
cp Resources/autorip.sh "$APP/Contents/Resources/"
codesign --force --deep -s - "$APP"
echo "Built: $APP"

rm -f build/RipRenamer.zip
ditto -c -k --keepParent "$APP" build/RipRenamer.zip
echo "Zipped: $PWD/build/RipRenamer.zip"

# Disk image with the app and an Applications link to drag it onto. The zip stays as a release asset
# because installed versions look for RipRenamer.zip when they update.
rm -f build/RipRenamer.dmg
DMGBUILD="$(command -v dmgbuild || true)"
[[ -z "$DMGBUILD" && -x "$HOME/.local/bin/dmgbuild" ]] && DMGBUILD="$HOME/.local/bin/dmgbuild"
if [[ -n "$DMGBUILD" ]] && "$DMGBUILD" -s Resources/dmg-settings.py -D app="$APP" \
     -D background=Resources/dmg-background.tiff "RipRenamer" build/RipRenamer.dmg >/dev/null; then
  :
else
  # Plain disk image without the installer layout (install dmgbuild: python3 -m venv ~/.local/share/dmgbuild-venv && ~/.local/share/dmgbuild-venv/bin/pip install dmgbuild, then link it to ~/.local/bin).
  echo "Note: dmgbuild not available or failed; building a plain disk image."
  rm -f build/RipRenamer.dmg
  STAGE="$(mktemp -d "${TMPDIR:-/tmp}/riprenamer-dmg.XXXXXX")"
  cp -R "$APP" "$STAGE/"
  ln -s /Applications "$STAGE/Applications"
  hdiutil create -quiet -volname "RipRenamer" -srcfolder "$STAGE" -ov -format UDZO build/RipRenamer.dmg
  rm -rf "$STAGE"
fi
echo "Disk image: $PWD/build/RipRenamer.dmg"

if [[ "${1:-}" == "install" ]]; then
  mkdir -p ~/Applications
  rm -rf ~/Applications/RipRenamer.app
  cp -R "$APP" ~/Applications/
  echo "Installed: ~/Applications/RipRenamer.app"
fi

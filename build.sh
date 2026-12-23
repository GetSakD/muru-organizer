#!/bin/bash
# Builds dist/File Organizer.app and dist/File-Organizer.zip. Needs Xcode 26 on an Apple Silicon Mac.
set -euo pipefail
cd "$(dirname "$0")"
APP="dist/File Organizer.app"

# the AI library compiles GPU (Metal) code; newer Xcode downloads that compiler separately
xcrun metal -v >/dev/null 2>&1 || xcodebuild -downloadComponent MetalToolchain

xcodebuild -scheme FileOrganizer -configuration Release -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath .xcbuild -skipMacroValidation -skipPackagePluginValidation ONLY_ACTIVE_ARCH=YES -quiet build

products=.xcbuild/Build/Products/Release
rm -rf dist; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" .build/AppIcon.iconset
cp "$products/FileOrganizer" "$APP/Contents/MacOS/"
cp Info.plist "$APP/Contents/"
for b in "$products"/*.bundle; do [ -e "$b" ] && cp -R "$b" "$APP/Contents/Resources/"; done
# MLX's compiled GPU kernels, where it looks for them
metallib="$(find "$products" -maxdepth 5 -name '*.metallib' | head -1)"
[ -n "$metallib" ] || { echo "no GPU kernels were built"; exit 1; }
cp "$metallib" "$APP/Contents/MacOS/mlx.metallib"
cp "$metallib" "$APP/Contents/Resources/default.metallib"
# what the small Qwen learned from sorting files
[ -d Trained ] && cp -R Trained "$APP/Contents/Resources/"
for s in 16 32 128 256 512; do
  sips -z $s $s icon.png --out ".build/AppIcon.iconset/icon_${s}x${s}.png" >/dev/null
  sips -z $((s*2)) $((s*2)) icon.png --out ".build/AppIcon.iconset/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns .build/AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns"
codesign --force --deep --sign - "$APP"
codesign --verify --deep --strict "$APP"
ditto -c -k --keepParent "$APP" dist/File-Organizer.zip
echo "Built $APP"

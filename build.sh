#!/bin/zsh
# Builds "Terrazzo Run.app" next to this script. Needs only Xcode or its command line tools.
set -e
cd "${0:A:h}"
A="Terrazzo Run.app/Contents"
mkdir -p "$A/MacOS" "$A/Resources"
swiftc -swift-version 5 -O -whole-module-optimization -target arm64-apple-macos14.0 -o "$A/MacOS/TerrazzoRun" Sources/*.swift
cp Sources/Shaders.metal "$A/Resources/"
[ -f icon/AppIcon.icns ] && cp icon/AppIcon.icns "$A/Resources/"
cat > "$A/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>TerrazzoRun</string>
<key>CFBundleIdentifier</key><string>local.terrazzo-run</string>
<key>CFBundleName</key><string>Terrazzo Run</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSApplicationCategoryType</key><string>public.app-category.games</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
P
codesign --force --sign - "Terrazzo Run.app" 2>/dev/null
echo "Built: ${0:A:h}/Terrazzo Run.app"
if [ "$1" = "--install" ]; then
  ditto "Terrazzo Run.app" "/Applications/Terrazzo Run.app"
  echo "Installed: /Applications/Terrazzo Run.app"
fi

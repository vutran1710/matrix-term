#!/bin/zsh
# Builds build/MatrixTerminal.app. Pass "Probe" to build the developer probe the same way.
# VERSION=1.2.3 sets the app's version; UNIVERSAL=1 builds for Intel as well as Apple silicon.
set -euo pipefail
cd "${0:A:h}/.."
product=${1:-MatrixTerminal}
version=${VERSION:-0.0.0}  # 0.0.0 does not look for updates by itself
if [[ -n ${UNIVERSAL:-} ]]; then triples=(arm64-apple-macosx x86_64-apple-macosx); else triples=("$(uname -m)-apple-macosx"); fi
binaries=()
for triple in $triples; do
  swift build -c release --product "$product" --triple "$triple"
  binaries+=(".build/$triple/release/$product")
done
app="build/$product.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
lipo -create $binaries -output "$app/Contents/MacOS/$product"
cp -R Resources/* reference/presets.json "$app/Contents/Resources/"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Matrix Terminal</string>
<key>CFBundleExecutable</key><string>$product</string>
<key>CFBundleIdentifier</key><string>local.${product:l}</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>${version%%-*}</string>
<key>CFBundleVersion</key><string>${version%%-*}</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
codesign --force --sign - "$app"
echo "$app"

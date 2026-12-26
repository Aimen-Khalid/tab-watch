#!/bin/zsh
# Builds "Tabs & Trees.app" in this folder for Apple and Intel Macs. It needs Apple's command line tools: xcode-select --install
set -e
cd "${0:A:h}"
work=$(mktemp -d); app="$work/Tabs & Trees.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$work/icon.iconset"
for chip in arm64 x86_64; do
  swiftc -swift-version 5 -parse-as-library -O -target $chip-apple-macosx14.0 Sources/*.swift -o "$work/$chip"
done
lipo -create "$work/arm64" "$work/x86_64" -output "$app/Contents/MacOS/Tabs & Trees"
swiftc icon.swift -o "$work/icon" && "$work/icon" "$work/icon.iconset" && iconutil -c icns "$work/icon.iconset" -o "$app/Contents/Resources/icon.icns"
cp Info.plist "$app/Contents/Info.plist"
codesign -s - --force "$app"
ditto "$app" "Tabs & Trees.app"
echo "Built $PWD/Tabs & Trees.app"

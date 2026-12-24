#!/usr/bin/env bash
set -euo pipefail
app='build/macos/Build/Products/Release/Ark Novel.app'
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
lipo "$app/Contents/MacOS/Ark Novel" -verify_arch arm64
ditto "$app" "$stage/Ark Novel.app"
codesign --verify --deep --strict "$stage/Ark Novel.app"
ln -s /Applications "$stage/Applications"
cp LICENSE "$stage/LICENSE.txt"
mkdir -p build/packages
dmg="build/packages/ArkNovel-${1:?}-macos-arm64.dmg"
hdiutil create -quiet -volname 'Ark Novel' -srcfolder "$stage" -format UDZO -fs HFS+ "$dmg"
hdiutil verify -quiet "$dmg"

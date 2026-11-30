#!/bin/bash
# make_dmg.sh - 打 DMG（mktemp 全新 staging，走废纸篓收尾，规避 safe-delete 拦截与嵌套坑）
# 用法：./make_dmg.sh
set -e
cd "$(dirname "$0")"

APP_NAME="GLB查看器"
VERSION=$(plutil -extract CFBundleShortVersionString raw "build/${APP_NAME}.app/Contents/Info.plist")
DMG="build/15-${APP_NAME}-${VERSION}-arm64.dmg"

STAGING=$(mktemp -d "${TMPDIR:-/tmp}/GLBViewer-dmg.XXXXXX")
cp -R "build/${APP_NAME}.app" "${STAGING}/"
ln -s /Applications "${STAGING}/Applications"

hdiutil create -volname "${APP_NAME}" -srcfolder "${STAGING}" -ov -format UDZO "${DMG}"

# staging 走废纸篓收尾（不 rm）
mv "$STAGING" "$HOME/.Trash/GLBViewer-dmg-staging-$(date +%s)" 2>/dev/null || true

echo "DMG 完成：${DMG}"
ls -lh "${DMG}"

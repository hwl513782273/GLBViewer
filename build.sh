#!/bin/bash
# build.sh - GLB查看器 构建脚本（swiftc 直编 SwiftUI/AppKit/WebKit）
# 用法：./build.sh
set -e
cd "$(dirname "$0")"

APP_NAME="GLB查看器"
BIN_NAME="GLB查看器"          # 可执行文件名决定系统如何称呼本 App（通知/登录项/进程名）
SRC=Sources
APP="build/${APP_NAME}.app"

echo "== 1. swiftc 编译 =="
mkdir -p "${APP}/Contents/MacOS" "${APP}/Contents/Resources"
swiftc -O \
  "${SRC}/GLBViewerApp.swift" \
  "${SRC}/AppState.swift" \
  "${SRC}/TextureLibrary.swift" \
  "${SRC}/EffectAnimLibrary.swift" \
  "${SRC}/MainView.swift" \
  "${SRC}/ViewerPane.swift" \
  "${SRC}/DstsScheme.swift" \
  "${SRC}/LocalServer.swift" \
  -o "${APP}/Contents/MacOS/${BIN_NAME}"

echo "== 2. 拷贝资源 =="
cp Resources/Info.plist "${APP}/Contents/Info.plist"
# 图标：有 ICNS 就带上
if [ -f Resources/AppIcon.icns ]; then
  cp Resources/AppIcon.icns "${APP}/Contents/Resources/"
fi
# three.js 离线页面整目录拷入（ditto 合并覆盖，规避 cp -R 目标已存在时的嵌套坑）
ditto Resources/web "${APP}/Contents/Resources/web"
# v1.8：dsts-viewer 整站产物拷入（cel 渲染模式，WKURLSchemeHandler 经 dsts:// 访问）
if [ -d Resources/dsts ]; then
  ditto Resources/dsts "${APP}/Contents/Resources/dsts"
fi
# 清理旧构建可能留下的嵌套目录（走废纸篓）
if [ -d "${APP}/Contents/Resources/web/web" ]; then
  mv "${APP}/Contents/Resources/web/web" "$HOME/.Trash/glbviewer-web-web-$(date +%s)"
fi

echo "== 3. ad-hoc 签名 =="
codesign --force --deep --sign - "${APP}"

echo "== 4. 校验 =="
file "${APP}/Contents/MacOS/${BIN_NAME}"
plutil -lint "${APP}/Contents/Info.plist"
codesign -vvv "${APP}" 2>&1 | tail -2
echo "构建完成：${APP}"

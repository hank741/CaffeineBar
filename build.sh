#!/usr/bin/env bash
#
# 手工组装 CaffeineBar.app（本机只有 Command Line Tools，没有 Xcode.app，
# 因此不能用 xcodebuild，也不生成 .xcodeproj）。
#
set -euo pipefail

cd "$(dirname "$0")"

APP_NAME="CaffeineBar"
BUILD_CONFIG="release"
APP_DIR="$PWD/${APP_NAME}.app"

# 说明：本机（以及本次构建所处的受限执行环境）不允许嵌套 sandbox-exec，
# SwiftPM 默认会给「解析 Package.swift」这一步套自己的沙箱，导致
# "sandbox-exec: sandbox_apply: Operation not permitted"。因此显式关掉 SwiftPM 沙箱。
SWIFT_FLAGS=(--disable-sandbox)

echo "==> [1/7] 清理上一次的产物"
rm -rf "$APP_DIR"

echo "==> [2/7] 准备 App 图标（Resources/AppIcon.icns）"
if [ ! -f "Resources/AppIcon.icns" ]; then
    echo "    未找到 Resources/AppIcon.icns，用 tools/make-icon.swift 生成"
    swift tools/make-icon.swift
else
    echo "    已存在 Resources/AppIcon.icns，跳过生成（想重新生成请先删除该文件）"
fi

echo "==> [3/7] swift build -c ${BUILD_CONFIG}"
swift build -c "$BUILD_CONFIG" --product "$APP_NAME" "${SWIFT_FLAGS[@]}"

BIN_DIR="$(swift build -c "$BUILD_CONFIG" --show-bin-path "${SWIFT_FLAGS[@]}")"
BIN_PATH="${BIN_DIR}/${APP_NAME}"
if [ ! -x "$BIN_PATH" ]; then
    echo "构建失败：找不到可执行文件 $BIN_PATH" >&2
    exit 1
fi
echo "    可执行文件：$BIN_PATH"

echo "==> [4/7] 创建 .app 目录结构"
mkdir -p "${APP_DIR}/Contents/MacOS"
mkdir -p "${APP_DIR}/Contents/Resources"

echo "==> [5/7] 拷入可执行文件、Info.plist 与 AppIcon.icns"
cp "$BIN_PATH" "${APP_DIR}/Contents/MacOS/${APP_NAME}"
cp "Resources/Info.plist" "${APP_DIR}/Contents/Info.plist"
cp "Resources/AppIcon.icns" "${APP_DIR}/Contents/Resources/AppIcon.icns"
chmod +x "${APP_DIR}/Contents/MacOS/${APP_NAME}"

echo "==> [6/7] ad-hoc 签名（--sign -）"
codesign --force --deep --sign - "$APP_DIR"
codesign --verify --strict "$APP_DIR" && echo "    签名校验通过"

echo "==> [7/7] 完成"
echo "    App 路径：$APP_DIR"
echo "    图标：$APP_DIR/Contents/Resources/AppIcon.icns"
echo "    启动方式：open \"$APP_DIR\""

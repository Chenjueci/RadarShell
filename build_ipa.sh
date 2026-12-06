#!/usr/bin/env bash
# 无签名打出 RadarShell.ipa。需要 macOS + Xcode 15+ 与 XcodeGen。
# TrollStore 可直接装未签名包；Sideloadly / AltStore / ESign 会自己重签。
set -euo pipefail
cd "$(dirname "$0")"

need() {
  if ! command -v "$1" >/dev/null 2>&1; then
    echo "[!] 缺少 $1 —— $2"
    exit 1
  fi
}

need xcodegen "brew install xcodegen"
need xcodebuild "在 App Store 安装 Xcode 后执行 sudo xcode-select -s /Applications/Xcode.app"
need plutil "随 Xcode 一起提供"

echo "==> 校验 Info.plist"
plutil -lint Resources/Info.plist

echo "==> 生成 Xcode 工程"
xcodegen generate
xcodebuild -list -project RadarShell.xcodeproj

echo "==> 编译 Release（无签名）"
rm -rf build
mkdir -p build
xcodebuild \
  -project RadarShell.xcodeproj \
  -scheme RadarShell \
  -configuration Release \
  -sdk iphoneos \
  -destination 'generic/platform=iOS' \
  -archivePath build/RadarShell.xcarchive \
  CODE_SIGN_IDENTITY="" \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGNING_ALLOWED=NO \
  archive 2>&1 | tee build/xcodebuild.log

APP="build/RadarShell.xcarchive/Products/Applications/RadarShell.app"
if [ ! -d "$APP" ]; then
  echo "[x] 没找到 $APP —— 看 build/xcodebuild.log"
  exit 1
fi
if [ ! -f "$APP/Info.plist" ]; then
  echo "[x] app 包内缺少 Info.plist，工程配置有问题"
  exit 1
fi

echo "==> 打包 Payload/RadarShell.ipa"
rm -rf build/Payload build/RadarShell.ipa
mkdir -p build/Payload
cp -R "$APP" build/Payload/
(cd build && zip -qry RadarShell.ipa Payload)

echo
echo "[+] 产物：$(pwd)/build/RadarShell.ipa"
du -h build/RadarShell.ipa
echo
echo "安装方式："
echo "  1) TrollStore：把 ipa 传到设备，用 TrollStore 打开（免签，永久有效）"
echo "  2) Sideloadly / AltStore：填自己 Apple ID，7 天有效期，可自动续签"
echo "  3) 企业签 / 超级签：找签服务商重签后再装"
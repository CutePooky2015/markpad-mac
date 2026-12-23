#!/bin/bash
# 编译并打包 MarkPad.app
set -e
cd "$(dirname "$0")"

APP_NAME="MarkPad"
APP="build/${APP_NAME}.app"
ARCH="$(uname -m)"
TARGET="${ARCH}-apple-macos12.0"

echo "==> 清理"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

echo "==> 编译 Swift（${TARGET}）"
swiftc -O -swift-version 5 \
  -target "$TARGET" \
  -framework Cocoa -framework WebKit \
  Sources/*.swift \
  -o "$APP/Contents/MacOS/$APP_NAME"

echo "==> 拷贝资源"
cp Info.plist "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"
cp -R Web "$APP/Contents/Resources/Web"

echo "==> 中文本地化"
mkdir -p "$APP/Contents/Resources/zh-Hans.lproj" "$APP/Contents/Resources/zh_CN.lproj"
for lang in zh-Hans zh_CN; do
  cat > "$APP/Contents/Resources/$lang.lproj/InfoPlist.strings" <<'STRINGS'
"CFBundleName" = "MarkPad";
"CFBundleDisplayName" = "MarkPad";
"NSHumanReadableCopyright" = "MarkPad · 本地 Markdown 写作工具";
STRINGS
done

if [ -f "AppIcon.icns" ]; then
  cp AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
fi

echo "==> 签名（ad-hoc）"
codesign --force --deep --sign - "$APP" 2>/dev/null || echo "签名跳过"

echo "==> 完成：$APP"
du -sh "$APP"

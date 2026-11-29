#!/bin/zsh
set -e

ROOT="${0:A:h}"
DIST="$ROOT/dist"
APP="$DIST/KeyLink.app"
CONTENTS="$APP/Contents"

echo "==> 清理旧构建"
rm -rf "$APP"
mkdir -p "$DIST" "$CONTENTS/MacOS" "$CONTENTS/Resources"

echo "==> 编译（swiftc -O，Sources/ 下全部源码）"
swiftc -O "$ROOT"/Sources/*.swift -o "$CONTENTS/MacOS/KeyLink"

if [ -f "$ROOT/Resources/Info.plist" ]; then
    cp "$ROOT/Resources/Info.plist" "$CONTENTS/Info.plist"
fi

if [ -f "$ROOT/Resources/AppIcon.icns" ]; then
    cp "$ROOT/Resources/AppIcon.icns" "$CONTENTS/Resources/"
fi

echo "==> 签名（ad-hoc，本地运行）"
codesign --force --deep --sign - "$APP"

echo "==> 完成: $APP"

#!/bin/zsh
set -e

ROOT="${0:A:h}"
DIST="$ROOT/dist"

mkdir -p "$DIST"

# 清理旧的平铺产物（改用分目录后不再需要）
rm -rf "$DIST/KeyLink.app" "$DIST/KeyLink-x86_64.app" "$DIST/KeyLink-arm64.app"

build_app() {
    local arch="$1"
    local target="$2"
    local dir="$DIST/$arch"
    local app="$dir/KeyLink.app"
    local contents="$app/Contents"

    echo "==> 清理旧构建 ($arch)"
    rm -rf "$dir"
    mkdir -p "$contents/MacOS" "$contents/Resources"

    echo "==> 编译 $arch（swiftc -O + strip，Sources/ 下全部源码）"
    swiftc -O -target "$target" "$ROOT"/Sources/*.swift -o "$contents/MacOS/KeyLink"
    strip "$contents/MacOS/KeyLink"

    if [ -f "$ROOT/Resources/Info.plist" ]; then
        cp "$ROOT/Resources/Info.plist" "$contents/Info.plist"
    fi

    if [ -f "$ROOT/Resources/AppIcon.icns" ]; then
        cp "$ROOT/Resources/AppIcon.icns" "$contents/Resources/"
    fi

    # 本地化资源：zh.lproj / en.lproj
    for lproj in "$ROOT"/Resources/*.lproj; do
        [ -d "$lproj" ] && cp -R "$lproj" "$contents/Resources/"
    done

    echo "==> 签名（ad-hoc，$arch）"
    codesign --force --deep --sign - "$app"

    echo "==> 完成: $app"
}

build_app "x86_64" "x86_64-apple-macos13.0"
build_app "arm64" "arm64-apple-macos13.0"

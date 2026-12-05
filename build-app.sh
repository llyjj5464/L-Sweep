#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
APP="$ROOT/L-Sweep.app"
SOURCE_ARCHIVE="$ROOT/L-Sweep-source.tar.gz"

build_app() {
    swift build --package-path "$ROOT" -c release
    rm -rf "$APP"
    mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
    cp "$ROOT/.build/release/LSweep" "$APP/Contents/MacOS/LSweep"
    cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
    cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
    codesign --force --sign - "$APP" >/dev/null
    printf '已生成：%s\n' "$APP"
}

# GPL 要求对外分发二进制时同时提供对应源码；先构建应用，再从当前目录打包。
build_source() {
    tar \
        --exclude='.build' \
        --exclude='build' \
        --exclude='.DS_Store' \
        --exclude='*.app' \
        --exclude='*-source.tar.gz' \
        --exclude='AGENTS.md' \
        -czf "$SOURCE_ARCHIVE" \
        -C "$(dirname "$ROOT")" "$(basename "$ROOT")"
    printf '已生成源码包：%s\n' "$SOURCE_ARCHIVE"
}

case "${1:-app}" in
    app)
        build_app
        ;;
    source)
        build_source
        ;;
    *)
        printf '用法：%s [app|source]\n' "$0"
        exit 1
        ;;
esac

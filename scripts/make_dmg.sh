#!/usr/bin/env bash
# 为 macOS 原生构建产物打包可分发的 .dmg 镜像。
#
# 零外部依赖——直接调用系统自带 `hdiutil`。运行前请先通过 Xcode / xcodebuild 构建 Release 版 `Open Filmly.app`。
#
# 用法：
#   scripts/make_dmg.sh [output.dmg] [path/to/Open Filmly.app]
#
# 默认输出：build/Open-Filmly.dmg
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$ROOT_DIR"

APP_NAME="Open Filmly"
OUTPUT="${1:-build/Open-Filmly.dmg}"
EXPLICIT_APP="${2:-}"

if [[ -n "$EXPLICIT_APP" && -d "$EXPLICIT_APP" ]]; then
  BUILT_APP="$EXPLICIT_APP"
else
  BUILT_APP=""
  for CANDIDATE in \
    "native/build/release-derived/Build/Products/Release/Open Filmly.app" \
    "native/build/Release/Open Filmly.app" \
    "native/build/release-archives/OpenFilmly-macOS.xcarchive/Products/Applications/Open Filmly.app"; do
    if [[ -d "$CANDIDATE" ]]; then
      BUILT_APP="$CANDIDATE"
      break
    fi
  done
fi

if [[ -z "$BUILT_APP" || ! -d "$BUILT_APP" ]]; then
  echo "error: 未找到 Open Filmly.app，请先构建 native OpenFilmly-macOS (Release) 或传入 .app 路径。" >&2
  exit 1
fi

STAGING="$(mktemp -d)"
trap 'rm -rf "$STAGING"' EXIT

# 放入展示名称 .app 与 /Applications 拖放快捷方式。
cp -R "$BUILT_APP" "$STAGING/$APP_NAME.app"
ln -s /Applications "$STAGING/Applications"

mkdir -p "$(dirname "$OUTPUT")"
rm -f "$OUTPUT"

echo "Packaging $APP_NAME.app → $OUTPUT"
hdiutil create \
  -volname "$APP_NAME" \
  -srcfolder "$STAGING" \
  -ov \
  -format UDZO \
  "$OUTPUT" >/dev/null

echo "✓ Built $OUTPUT ($(du -h "$OUTPUT" | cut -f1))"

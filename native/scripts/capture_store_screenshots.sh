#!/usr/bin/env bash
# Open Filmly App Store 合规宣传截图自动化采集脚本（iOS 6.9" + macOS 1280x800/2560x1600）
# 严格使用 --ui-testing 内存演示片库隔离运行，绝不触碰真实 open_filmly.db。
# 说明：请在 macOS 本机终端中运行本脚本（需要完整版 Xcode 与模拟器）。
# 用法：cd /Users/xiaoyu/code/open-filmly-testflight/native && bash scripts/capture_store_screenshots.sh

set -euo pipefail

export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
NATIVE_DIR="$(cd "$(dirname "$0")/.." && pwd)"
OUT_DIR="${NATIVE_DIR}/store-assets/screenshots"
IOS_OUT="${OUT_DIR}/ios"
MAC_OUT="${OUT_DIR}/macos"
DERIVED="${NATIVE_DIR}/build/screenshots-derived"
BUNDLE_ID="com.openfilmly.openFilmly"

mkdir -p "${IOS_OUT}" "${MAC_OUT}" "${DERIVED}"

echo "============================================================"
echo "1. 采集 iOS 6.9 英寸模拟器高清截图（--ui-testing 隔离模式）"
echo "============================================================"

# 优先选择 iPhone 17 Pro Max / iPhone 17 Pro / iPhone 16 Pro Max
SIM_UDID=$(xcrun simctl list devices available -j | python3 -c '
import json, sys
data = json.load(sys.stdin)
preferred = ["iPhone 17 Pro Max", "iPhone 17 Pro", "iPhone 16 Pro Max", "iPhone 16 Pro"]
candidates = []
for rt, devs in data.get("devices", {}).items():
    if "iOS" not in rt: continue
    for d in devs:
        if d.get("isAvailable"):
            candidates.append(d)
for name in preferred:
    for d in candidates:
        if d.get("name") == name:
            print(d["udid"])
            sys.exit(0)
if candidates:
    print(candidates[0]["udid"])
')

echo "[INFO] 选用模拟器 UDID: ${SIM_UDID}"
xcrun simctl boot "${SIM_UDID}" 2>/dev/null || true
xcrun simctl bootstatus "${SIM_UDID}" -b

# 构建 Debug 包（仅 Debug 支持 --ui-testing 与 --debug-route 隔离截图）
xcodebuild build \
  -project "${NATIVE_DIR}/OpenFilmly.xcodeproj" \
  -scheme "OpenFilmly-iOS" \
  -configuration Debug \
  -destination "id=${SIM_UDID}" \
  -derivedDataPath "${DERIVED}" \
  | tail -n 15

IOS_APP="${DERIVED}/Build/Products/Debug-iphonesimulator/Open Filmly.app"
xcrun simctl install "${SIM_UDID}" "${IOS_APP}"

capture_ios() {
  local NAME="$1"
  local ROUTE="$2"
  local THEME="$3"
  xcrun simctl terminate "${SIM_UDID}" "${BUNDLE_ID}" 2>/dev/null || true
  if [[ -n "${ROUTE}" ]]; then
    xcrun simctl launch "${SIM_UDID}" "${BUNDLE_ID}" --ui-testing --debug-theme "${THEME}" --debug-route "${ROUTE}" >/dev/null
  else
    xcrun simctl launch "${SIM_UDID}" "${BUNDLE_ID}" --ui-testing --debug-theme "${THEME}" >/dev/null
  fi
  sleep 3.5
  xcrun simctl io "${SIM_UDID}" screenshot "${IOS_OUT}/${NAME}.png"
  echo "[OK] iOS 截图已保存: ${IOS_OUT}/${NAME}.png"
}

capture_ios "01_ios_home_dark" "" "dark"
capture_ios "02_ios_home_light" "" "light"
capture_ios "03_ios_detail" "media:demo-dune2" "dark"
capture_ios "04_ios_agent" "push:agent" "dark"
capture_ios "05_ios_sources" "tab:sources" "dark"
capture_ios "06_ios_player" "play:demo-dune2@@2340000" "dark"
xcrun simctl terminate "${SIM_UDID}" "${BUNDLE_ID}" 2>/dev/null || true

echo ""
echo "============================================================"
echo "2. 采集 macOS 2560x1600（逻辑 1280x800 @2x）高清截图"
echo "============================================================"

xcodebuild build \
  -project "${NATIVE_DIR}/OpenFilmly.xcodeproj" \
  -scheme "OpenFilmly-macOS" \
  -configuration Debug \
  -destination "platform=macOS" \
  -derivedDataPath "${DERIVED}" \
  | tail -n 15

MAC_BIN="${DERIVED}/Build/Products/Debug/Open Filmly.app/Contents/MacOS/Open Filmly"

capture_mac() {
  local NAME="$1"
  local ROUTE="$2"
  local THEME="$3"
  local OUT_FILE="${MAC_OUT}/${NAME}.png"
  local ARGS=(--ui-testing --debug-theme "${THEME}" --debug-window 1280x800 --debug-snapshot "${OUT_FILE}" --debug-snapshot-delay 3.5)
  if [[ -n "${ROUTE}" ]]; then
    ARGS+=(--debug-route "${ROUTE}")
  fi
  "${MAC_BIN}" "${ARGS[@]}"
  echo "[OK] macOS 截图已保存: ${OUT_FILE}"
}

capture_mac "01_macos_home_dark" "" "dark"
capture_mac "02_macos_home_light" "" "light"
capture_mac "03_macos_detail" "media:demo-dune2" "dark"
capture_mac "04_macos_agent" "item:agent" "dark"
capture_mac "05_macos_sources" "item:sources" "dark"
capture_mac "06_macos_player" "play:demo-dune2@@2340000" "dark"

echo ""
echo "✅ 全部 12 张 App Store 宣传截图已采集完成："
ls -lh "${IOS_OUT}" "${MAC_OUT}"

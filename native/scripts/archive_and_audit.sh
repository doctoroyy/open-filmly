#!/usr/bin/env bash
# Open Filmly iOS & macOS Release Archive 构建与包体合规自检脚本
# 说明：请在 macOS 本机终端中运行本脚本（需要完整版 Xcode）。
# 用法：cd /Users/xiaoyu/code/open-filmly-testflight/native && bash scripts/archive_and_audit.sh

set -euo pipefail

export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
NATIVE_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_DIR="${NATIVE_DIR}/build/release-archives"
IOS_ARCHIVE="${BUILD_DIR}/OpenFilmly-iOS.xcarchive"
MAC_ARCHIVE="${BUILD_DIR}/OpenFilmly-macOS.xcarchive"
REAL_DB="/Users/xiaoyu/Library/Application Support/OpenFilmlyNative/open_filmly.db"

mkdir -p "${BUILD_DIR}"

echo "============================================================"
echo "1. 检查 Xcode 与本机真实媒体库基线（只读）"
echo "============================================================"
xcodebuild -version
if [[ -f "${REAL_DB}" ]]; then
  BEFORE_COUNT=$(sqlite3 -readonly "${REAL_DB}" "SELECT count(*) FROM media;")
  echo "[OK] 真实媒体库当前记录数（只读基线）: ${BEFORE_COUNT}"
else
  echo "[WARN] 未在本机发现 ${REAL_DB}"
fi

# 支持三级签名回退：自动签名 → Apple Distribution（无需注册测试设备）→ 无签名本地自检构建
run_archive() {
  local LABEL="$1"
  local SCHEME="$2"
  local DEST="$3"
  local ARCHIVE_PATH="$4"
  local LOG_PATH="$5"
  local SIGNED_FLAG_VAR="$6"

  rm -rf "${ARCHIVE_PATH}"
  echo ""
  echo "============================================================"
  echo "构建 ${LABEL} Release Archive (${SCHEME})"
  echo "============================================================"

  if xcodebuild archive \
      -project "${NATIVE_DIR}/OpenFilmly.xcodeproj" \
      -scheme "${SCHEME}" \
      -configuration Release \
      -destination "${DEST}" \
      -archivePath "${ARCHIVE_PATH}" \
      -allowProvisioningUpdates \
      > "${LOG_PATH}" 2>&1; then
    echo "[OK] ${LABEL} 自动签名归档成功"
    eval "${SIGNED_FLAG_VAR}=1"
    return 0
  fi

  echo "[WARN] ${LABEL} 自动签名归档失败（常见原因：Team 未注册测试设备），尝试 Apple Distribution 签名..."
  rm -rf "${ARCHIVE_PATH}"
  if xcodebuild archive \
      -project "${NATIVE_DIR}/OpenFilmly.xcodeproj" \
      -scheme "${SCHEME}" \
      -configuration Release \
      -destination "${DEST}" \
      -archivePath "${ARCHIVE_PATH}" \
      CODE_SIGN_IDENTITY="Apple Distribution" \
      -allowProvisioningUpdates \
      >> "${LOG_PATH}" 2>&1; then
    echo "[OK] ${LABEL} Apple Distribution 签名归档成功"
    eval "${SIGNED_FLAG_VAR}=1"
    return 0
  fi

  echo "[WARN] ${LABEL} Apple Distribution 签名不可用，回退至无签名 Release Archive 完成全量编译与包体自检..."
  rm -rf "${ARCHIVE_PATH}"
  if xcodebuild archive \
      -project "${NATIVE_DIR}/OpenFilmly.xcodeproj" \
      -scheme "${SCHEME}" \
      -configuration Release \
      -destination "${DEST}" \
      -archivePath "${ARCHIVE_PATH}" \
      CODE_SIGNING_ALLOWED=NO \
      CODE_SIGNING_REQUIRED=NO \
      CODE_SIGN_IDENTITY="" \
      >> "${LOG_PATH}" 2>&1; then
    echo "[OK] ${LABEL} 无签名 Release Archive 编译成功（上传 App Store 前需在 Xcode Organizer 重新签名）"
    eval "${SIGNED_FLAG_VAR}=0"
    return 0
  fi

  echo "[FAIL] ${LABEL} Release Archive 编译失败，最后 40 行日志如下："
  tail -n 40 "${LOG_PATH}"
  return 1
}

IOS_SIGNED=0
MAC_SIGNED=0

run_archive "iOS" "OpenFilmly-iOS" "generic/platform=iOS" "${IOS_ARCHIVE}" "${BUILD_DIR}/ios-archive.log" IOS_SIGNED
run_archive "macOS" "OpenFilmly-macOS" "generic/platform=macOS" "${MAC_ARCHIVE}" "${BUILD_DIR}/macos-archive.log" MAC_SIGNED

audit_app() {
  local PLATFORM="$1"
  local APP_PATH="$2"
  local INFO_PLIST="$3"
  local PRIVACY_PATH="$4"
  local BIN_PATH="$5"
  local FW_DIR="$6"
  local IS_SIGNED="$7"

  echo ""
  echo "------------------------------------------------------------"
  echo "包体自检: ${PLATFORM}（已签名=${IS_SIGNED}）"
  echo "路径: ${APP_PATH}"
  echo "------------------------------------------------------------"

  # 1) PrivacyInfo.xcprivacy
  if [[ -f "${PRIVACY_PATH}" ]]; then
    echo "[PASS] PrivacyInfo.xcprivacy 已打入包内: ${PRIVACY_PATH}"
  else
    echo "[FAIL] 缺少 PrivacyInfo.xcprivacy: ${PRIVACY_PATH}"
    exit 1
  fi

  # 2) Info.plist 合规项
  local ENCRYPT VERSION BUILD ATS
  ENCRYPT=$(/usr/libexec/PlistBuddy -c "Print :ITSAppUsesNonExemptEncryption" "${INFO_PLIST}" 2>/dev/null || echo "MISSING")
  VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "${INFO_PLIST}" 2>/dev/null || echo "MISSING")
  BUILD=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "${INFO_PLIST}" 2>/dev/null || echo "MISSING")
  ATS=$(/usr/libexec/PlistBuddy -c "Print :NSAppTransportSecurity:NSAllowsArbitraryLoads" "${INFO_PLIST}" 2>/dev/null || echo "MISSING")
  echo "[INFO] 版本号: ${VERSION} (${BUILD}) | ITSAppUsesNonExemptEncryption=${ENCRYPT} | ATS=${ATS}"
  [[ "${ENCRYPT}" == "false" ]] || { echo "[FAIL] ITSAppUsesNonExemptEncryption 应为 false"; exit 1; }

  # 3) 代码签名与 macOS 沙盒权限
  if [[ "${IS_SIGNED}" == "1" ]]; then
    codesign --verify --deep --strict --verbose=2 "${APP_PATH}"
    echo "[PASS] codesign 严格签名校验通过"
    if [[ "${PLATFORM}" == "macOS" ]]; then
      echo "[INFO] macOS Entitlements 校验："
      codesign -d --entitlements :- "${APP_PATH}" 2>/dev/null
      if codesign -d --entitlements :- "${APP_PATH}" 2>/dev/null | grep -q "files.downloads.read-write"; then
        echo "[FAIL] 检测到多余权限 files.downloads.read-write"
        exit 1
      else
        echo "[PASS] 无多余 files.downloads.read-write 权限"
      fi
    fi
  else
    echo "[WARN] 当前为无签名自检包，跳过 codesign 校验（上传前请在 Xcode 勾选 Team 签名）"
  fi

  # 4) 嵌入式 VLCKit 框架架构检查
  if [[ -d "${FW_DIR}" ]]; then
    for fw in "${FW_DIR}"/*.framework; do
      [[ -e "${fw}" ]] || continue
      local fw_name
      fw_name="$(basename "${fw}" .framework)"
      local fw_bin="${fw}/${fw_name}"
      [[ -f "${fw_bin}" ]] || fw_bin="${fw}/Versions/A/${fw_name}"
      if [[ -f "${fw_bin}" ]]; then
        echo "[INFO] 框架架构 (${fw_name}): $(lipo -info "${fw_bin}" 2>&1 || file "${fw_bin}")"
        if [[ "${PLATFORM}" == "iOS" ]] && lipo -info "${fw_bin}" 2>&1 | grep -qE "armv7|i386|x86_64"; then
          echo "[WARN] iOS ${fw_name} 包含非 arm64 切片，App Store Export 时需确认自动剥离（或用 lipo -thin arm64 预处理）"
        fi
      fi
    done
  fi

  # 5) 剥离 DEBUG 调试开关与 2.3.10 敏感词扫描
  local DEBUG_HITS
  DEBUG_HITS=$(strings "${BIN_PATH}" | grep -E "^--(ui-testing|debug-route|debug-snapshot|debug-smb-port|theme-light)$|开发者：AI Pro 内购调试|DEBUG 解锁构建" || true)
  if [[ -n "${DEBUG_HITS}" ]]; then
    echo "[FAIL] Release 二进制残留调试字符串:"
    echo "${DEBUG_HITS}"
    exit 1
  else
    echo "[PASS] Release 二进制已彻底剥离 #if DEBUG 调试入口与文案"
  fi

  local SENSITIVE_HITS
  SENSITIVE_HITS=$(strings "${BIN_PATH}" | grep -E "Google Play|该云盘类型暂未开放" || true)
  if [[ -n "${SENSITIVE_HITS}" ]]; then
    echo "[FAIL] Release 二进制命中敏感/占位文案:"
    echo "${SENSITIVE_HITS}"
    exit 1
  else
    echo "[PASS] 无 Google Play 或未开放占位敏感文案"
  fi
}

IOS_APP="${IOS_ARCHIVE}/Products/Applications/Open Filmly.app"
MAC_APP="${MAC_ARCHIVE}/Products/Applications/Open Filmly.app"

audit_app "iOS" \
  "${IOS_APP}" \
  "${IOS_APP}/Info.plist" \
  "${IOS_APP}/PrivacyInfo.xcprivacy" \
  "${IOS_APP}/Open Filmly" \
  "${IOS_APP}/Frameworks" \
  "${IOS_SIGNED}"

audit_app "macOS" \
  "${MAC_APP}" \
  "${MAC_APP}/Contents/Info.plist" \
  "${MAC_APP}/Contents/Resources/PrivacyInfo.xcprivacy" \
  "${MAC_APP}/Contents/MacOS/Open Filmly" \
  "${MAC_APP}/Contents/Frameworks" \
  "${MAC_SIGNED}"

echo ""
echo "============================================================"
echo "4. 最终核对真实媒体库记录数（严禁破坏）"
echo "============================================================"
if [[ -f "${REAL_DB}" ]]; then
  AFTER_COUNT=$(sqlite3 -readonly "${REAL_DB}" "SELECT count(*) FROM media;")
  echo "[OK] 真实媒体库当前记录数: ${AFTER_COUNT}"
  if [[ "${AFTER_COUNT}" != "2280" ]]; then
    echo "[WARN] 记录数不为 2280（当前 ${AFTER_COUNT}），请立即核查！"
  fi
fi

echo ""
echo "✅ 全部 Release Archive 与包体合规自检完成！"
echo "  iOS   Archive: ${IOS_ARCHIVE} (signed=${IOS_SIGNED})"
echo "  macOS Archive: ${MAC_ARCHIVE} (signed=${MAC_SIGNED})"

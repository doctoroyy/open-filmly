#!/usr/bin/env bash
# 自动获取 Open Filmly Apple 原生端所需的 MobileVLCKit（iOS）与 VLCKit（macOS）预编译二进制包。
# 完全脱离 Flutter / CocoaPods 工程目录，使用固定版本的 VideoLAN 官方发布包并校验 SHA-256。
#
# 用法：
#   native/scripts/fetch_vlckit.sh [ios|macos|all]
set -euo pipefail

TARGET="${1:-all}"
NATIVE_DIR="$(cd "$(dirname "$0")/.." && pwd)"
VENDOR_DIR="${NATIVE_DIR}/Vendor"

MOBILE_VLC_VERSION="3.6.1b1"
MOBILE_VLC_URL="https://download.videolan.org/pub/cocoapods/unstable/MobileVLCKit-3.6.1b1-8e652244-ac310b4b.tar.xz"
MOBILE_VLC_SHA256="12f49f43342aff755cab6103e255f45bc9c3da44414b7d977c7249007ff41563"

MACOS_VLC_VERSION="3.7.3"
MACOS_VLC_URL="https://download.videolan.org/pub/cocoapods/prod/VLCKit-3.7.3-319ed2c0-79128878.tar.xz"
MACOS_VLC_SHA256="019afdae4e2e2d0f3ac325fac8f7ba0af25dca70b9d157df7d60db88e0be8e5d"

fetch_framework() {
  local NAME="$1"
  local VERSION="$2"
  local URL="$3"
  local EXPECTED_SHA="$4"
  local DEST_SUBDIR="$5"
  local DEST_FRAMEWORK="${VENDOR_DIR}/${DEST_SUBDIR}/${NAME}.xcframework"

  if [[ -f "${DEST_FRAMEWORK}/Info.plist" ]]; then
    echo "[SKIP] ${NAME} (${VERSION}) 已就绪: ${DEST_FRAMEWORK}"
    return 0
  fi

  local TMP_DIR
  TMP_DIR="$(mktemp -d)"
  trap 'rm -rf "${TMP_DIR}"' RETURN

  local ARCHIVE="${TMP_DIR}/${NAME}-${VERSION}.tar.xz"
  echo "[FETCH] 下载 ${NAME} (${VERSION})..."
  curl -fL --retry 3 --retry-delay 2 "${URL}" -o "${ARCHIVE}"

  local ACTUAL_SHA
  ACTUAL_SHA="$(shasum -a 256 "${ARCHIVE}" | awk '{print $1}')"
  if [[ "${ACTUAL_SHA}" != "${EXPECTED_SHA}" ]]; then
    echo "[ERROR] ${NAME} SHA-256 校验失败: 期望 ${EXPECTED_SHA}，实际 ${ACTUAL_SHA}" >&2
    exit 1
  fi

  echo "[EXTRACT] 解压 ${NAME}.xcframework..."
  local EXTRACT_DIR="${TMP_DIR}/extracted"
  mkdir -p "${EXTRACT_DIR}"
  tar -xf "${ARCHIVE}" -C "${EXTRACT_DIR}"

  local FOUND_FW
  FOUND_FW="$(find "${EXTRACT_DIR}" -maxdepth 4 -type d -name "${NAME}.xcframework" | head -n 1)"
  if [[ -z "${FOUND_FW}" || ! -f "${FOUND_FW}/Info.plist" ]]; then
    echo "[ERROR] 解压包内未找到 ${NAME}.xcframework" >&2
    exit 1
  fi

  rm -rf "${VENDOR_DIR}/${DEST_SUBDIR}"
  mkdir -p "${VENDOR_DIR}/${DEST_SUBDIR}"
  cp -a "${FOUND_FW}" "${DEST_FRAMEWORK}"
  local COPYING_FILE
  COPYING_FILE="$(find "${EXTRACT_DIR}" -maxdepth 4 -type f -name "COPYING*" | head -n 1 || true)"
  if [[ -n "${COPYING_FILE}" ]]; then
    cp -a "${COPYING_FILE}" "${VENDOR_DIR}/${DEST_SUBDIR}/"
  fi
  echo "[OK] ${NAME} (${VERSION}) 已安装至 ${DEST_FRAMEWORK}"
}

case "${TARGET}" in
  ios)
    fetch_framework "MobileVLCKit" "${MOBILE_VLC_VERSION}" "${MOBILE_VLC_URL}" "${MOBILE_VLC_SHA256}" "MobileVLCKit"
    ;;
  macos)
    fetch_framework "VLCKit" "${MACOS_VLC_VERSION}" "${MACOS_VLC_URL}" "${MACOS_VLC_SHA256}" "VLCKit"
    ;;
  all)
    fetch_framework "MobileVLCKit" "${MOBILE_VLC_VERSION}" "${MOBILE_VLC_URL}" "${MOBILE_VLC_SHA256}" "MobileVLCKit"
    fetch_framework "VLCKit" "${MACOS_VLC_VERSION}" "${MACOS_VLC_URL}" "${MACOS_VLC_SHA256}" "VLCKit"
    ;;
  *)
    echo "用法: $0 [ios|macos|all]" >&2
    exit 2
    ;;
esac

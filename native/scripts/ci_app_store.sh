#!/usr/bin/env bash
# Open Filmly Apple App Store Connect 归档、包体合规审计与云端签名上传工具（本地与 GitHub Actions 共用）。
#
# 子命令：
#   write-auth-key <out-path>
#   export-options <plist-path> <upload|export> [team-id]
#   archive <iOS|macOS> <archive-path> <derived-data-path> [build-number] [marketing-version]
#   audit <iOS|macOS> <archive-path>
#   export <archive-path> <export-path> <export-options-plist>
set -euo pipefail

NATIVE_DIR="$(cd "$(dirname "$0")/.." && pwd)"
XCODEBUILD_BIN="${XCODEBUILD_BIN:-xcodebuild}"
DEFAULT_TEAM_ID="${APPLE_TEAM_ID:-JM3HNWA799}"

die() {
  echo "[ERROR] $*" >&2
  exit 1
}

cmd_write_auth_key() {
  local out_path="${1:-}"
  [[ -n "${out_path}" ]] || die "用法: $0 write-auth-key <out-path>"

  local raw="${APP_STORE_CONNECT_API_PRIVATE_KEY:-}"
  [[ -n "${raw}" ]] || die "未设置环境变量 APP_STORE_CONNECT_API_PRIVATE_KEY"

  mkdir -p "$(dirname "${out_path}")"
  umask 077
  if [[ "${raw}" == *"-----BEGIN PRIVATE KEY-----"* ]]; then
    printf '%s\n' "${raw}" > "${out_path}"
  else
    printf '%s' "${raw}" | tr -d '[:space:]' | openssl base64 -d -A > "${out_path}" 2>/dev/null \
      || die "APP_STORE_CONNECT_API_PRIVATE_KEY Base64 解码失败"
  fi

  if ! grep -q -- "-----BEGIN PRIVATE KEY-----" "${out_path}" \
    || ! grep -q -- "-----END PRIVATE KEY-----" "${out_path}"; then
    rm -f "${out_path}"
    die "解码后的内容不是合法的 .p8 PRIVATE KEY（缺少 PEM 头尾）"
  fi
  chmod 600 "${out_path}"
}

cmd_export_options() {
  local plist_path="${1:-}"
  local destination="${2:-upload}"
  local team_id="${3:-${DEFAULT_TEAM_ID}}"

  [[ -n "${plist_path}" ]] || die "用法: $0 export-options <plist-path> <upload|export> [team-id]"
  case "${destination}" in
    upload|export) ;;
    *) die "非法的 destination: '${destination}'（仅支持 upload 或 export）" ;;
  esac
  [[ -n "${team_id}" ]] || die "teamID 不能为空"

  mkdir -p "$(dirname "${plist_path}")"
  cat > "${plist_path}" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>destination</key>
	<string>${destination}</string>
	<key>manageAppVersionAndBuildNumber</key>
	<false/>
	<key>method</key>
	<string>app-store-connect</string>
	<key>signingStyle</key>
	<string>automatic</string>
	<key>teamID</key>
	<string>${team_id}</string>
	<key>uploadSymbols</key>
	<true/>
</dict>
</plist>
EOF
}

cmd_archive() {
  local platform="${1:-}"
  local archive_path="${2:-}"
  local derived_data="${3:-}"
  local build_number="${4:-}"
  local marketing_version="${5:-}"

  [[ -n "${platform}" && -n "${archive_path}" && -n "${derived_data}" ]] \
    || die "用法: $0 archive <iOS|macOS> <archive-path> <derived-data-path> [build-number] [marketing-version]"

  local scheme destination
  local -a signing_args
  case "${platform}" in
    iOS)
      scheme="OpenFilmly-iOS"
      destination="generic/platform=iOS"
      signing_args=(
        "CODE_SIGN_IDENTITY="
        "CODE_SIGNING_REQUIRED=NO"
        "CODE_SIGNING_ALLOWED=NO"
      )
      ;;
    macOS)
      scheme="OpenFilmly-macOS"
      destination="generic/platform=macOS"
      # macOS 归档采用 ad-hoc 签名：无需 Apple 证书即可将 macOS-Release.entitlements 沙盒权限嵌入包体，
      # 随后 exportArchive 通过 Apple Cloud Signing 替换为正式 Apple Distribution 与 Installer 签名。
      signing_args=(
        "CODE_SIGN_STYLE=Manual"
        "CODE_SIGN_IDENTITY=-"
        "PROVISIONING_PROFILE_SPECIFIER="
      )
      ;;
    *)
      die "不支持的平台: '${platform}'（仅支持 iOS 或 macOS）"
      ;;
  esac

  local -a version_args=()
  if [[ -n "${build_number}" ]]; then
    [[ "${build_number}" =~ ^[0-9]+$ ]] || die "build_number 必须为纯数字: '${build_number}'"
    version_args+=("CURRENT_PROJECT_VERSION=${build_number}")
  fi
  if [[ -n "${marketing_version}" ]]; then
    [[ "${marketing_version}" =~ ^[0-9]+(\.[0-9]+){1,2}$ ]] \
      || die "marketing_version 必须为 X.Y 或 X.Y.Z 格式: '${marketing_version}'"
    version_args+=("MARKETING_VERSION=${marketing_version}")
  fi

  rm -rf "${archive_path}"
  mkdir -p "$(dirname "${archive_path}")" "${derived_data}"

  local -a cmd=(
    "${XCODEBUILD_BIN}"
    -project "${NATIVE_DIR}/OpenFilmly.xcodeproj"
    -scheme "${scheme}"
    -configuration Release
    -destination "${destination}"
    -derivedDataPath "${derived_data}"
    -archivePath "${archive_path}"
    "${signing_args[@]}"
  )
  if [[ "${#version_args[@]}" -gt 0 ]]; then
    cmd+=("${version_args[@]}")
  fi
  cmd+=(archive)

  "${cmd[@]}"
}

audit_macos_entitlements() {
  local app_path="$1"
  local entitlements
  entitlements="$(codesign -d --entitlements - --xml "${app_path}" 2>/dev/null || true)"
  grep -q "com.apple.security.app-sandbox" <<< "${entitlements}" \
    || die "macOS 包体缺少必需的 App Sandbox 权限（com.apple.security.app-sandbox）"
  if grep -q "files.downloads.read-write" <<< "${entitlements}"; then
    die "macOS 包体检测到多余权限 files.downloads.read-write"
  fi
}

cmd_audit() {
  local platform="${1:-}"
  local archive_path="${2:-}"
  [[ -n "${platform}" && -n "${archive_path}" ]] || die "用法: $0 audit <iOS|macOS> <archive-path>"

  local app_path="${archive_path}/Products/Applications/Open Filmly.app"
  local info_plist privacy_path bin_path
  case "${platform}" in
    iOS)
      info_plist="${app_path}/Info.plist"
      privacy_path="${app_path}/PrivacyInfo.xcprivacy"
      bin_path="${app_path}/Open Filmly"
      ;;
    macOS)
      info_plist="${app_path}/Contents/Info.plist"
      privacy_path="${app_path}/Contents/Resources/PrivacyInfo.xcprivacy"
      bin_path="${app_path}/Contents/MacOS/Open Filmly"
      ;;
    *)
      die "不支持的平台: '${platform}'（仅支持 iOS 或 macOS）"
      ;;
  esac

  [[ -f "${privacy_path}" ]] || die "缺少 PrivacyInfo.xcprivacy: ${privacy_path}"
  [[ -f "${info_plist}" ]] || die "缺少 Info.plist: ${info_plist}"
  [[ -f "${bin_path}" ]] || die "缺少可执行二进制: ${bin_path}"

  local encrypt version build
  encrypt="$(/usr/libexec/PlistBuddy -c "Print :ITSAppUsesNonExemptEncryption" "${info_plist}" 2>/dev/null || echo "MISSING")"
  version="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "${info_plist}" 2>/dev/null || echo "")"
  build="$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "${info_plist}" 2>/dev/null || echo "")"
  [[ "${encrypt}" == "false" ]] || die "ITSAppUsesNonExemptEncryption 必须为 false，实际: ${encrypt}"
  [[ -n "${version}" && -n "${build}" ]] || die "版本号或构建号为空: version='${version}', build='${build}'"

  if [[ "${platform}" == "macOS" ]]; then
    audit_macos_entitlements "${app_path}"
  fi

  local debug_hits sensitive_hits
  debug_hits="$(strings "${bin_path}" | grep -E "^--(ui-testing|debug-route|debug-snapshot|debug-smb-port|theme-light)$|开发者：AI Pro 内购调试|DEBUG 解锁构建" || true)"
  [[ -z "${debug_hits}" ]] || die "Release 二进制残留 DEBUG 调试入口: ${debug_hits}"

  sensitive_hits="$(strings "${bin_path}" | grep -E "Google Play|该云盘类型暂未开放" || true)"
  [[ -z "${sensitive_hits}" ]] || die "Release 二进制命中商店敏感文案: ${sensitive_hits}"

  echo "[PASS] ${platform} 合规审计通过: v${version} (${build})"
}

cmd_export() {
  local archive_path="${1:-}"
  local export_path="${2:-}"
  local export_options="${3:-}"
  [[ -n "${archive_path}" && -n "${export_path}" && -n "${export_options}" ]] \
    || die "用法: $0 export <archive-path> <export-path> <export-options-plist>"

  local key_path="${APP_STORE_CONNECT_API_KEY_PATH:-}"
  local key_id="${APP_STORE_CONNECT_API_KEY_ID:-}"
  local issuer_id="${APP_STORE_CONNECT_API_ISSUER_ID:-}"

  local -a auth_args=()
  if [[ -n "${key_path}" || -n "${key_id}" || -n "${issuer_id}" ]]; then
    [[ -n "${key_path}" && -n "${key_id}" && -n "${issuer_id}" ]] \
      || die "App Store Connect API 认证变量不完整：需同时设置 APP_STORE_CONNECT_API_KEY_PATH、APP_STORE_CONNECT_API_KEY_ID 与 APP_STORE_CONNECT_API_ISSUER_ID"
    [[ -f "${key_path}" ]] || die "找不到认证私钥文件: ${key_path}"
    auth_args=(
      -authenticationKeyPath "${key_path}"
      -authenticationKeyID "${key_id}"
      -authenticationKeyIssuerID "${issuer_id}"
    )
  fi

  rm -rf "${export_path}"
  mkdir -p "${export_path}"

  local -a cmd=(
    "${XCODEBUILD_BIN}"
    -exportArchive
    -archivePath "${archive_path}"
    -exportPath "${export_path}"
    -exportOptionsPlist "${export_options}"
    -allowProvisioningUpdates
  )
  if [[ "${#auth_args[@]}" -gt 0 ]]; then
    cmd+=("${auth_args[@]}")
  fi

  "${cmd[@]}"
}

main() {
  local subcmd="${1:-}"
  shift || true
  case "${subcmd}" in
    write-auth-key) cmd_write_auth_key "$@" ;;
    export-options) cmd_export_options "$@" ;;
    archive)        cmd_archive "$@" ;;
    audit)          cmd_audit "$@" ;;
    export)         cmd_export "$@" ;;
    *)
      die "未知子命令: '${subcmd}'（可选: write-auth-key | export-options | archive | audit | export）"
      ;;
  esac
}

main "$@"

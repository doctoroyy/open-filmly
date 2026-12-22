#!/usr/bin/env bash
# 单元测试：校验 native/scripts/ci_app_store.sh 的参数构造、密钥解码、ExportOptions 生成与包体合规审计。
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
TARGET="${SCRIPT_DIR}/ci_app_store.sh"

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "${TMP_DIR}"' EXIT

FAILURES=0

assert_eq() {
  local expected="$1"
  local actual="$2"
  local label="$3"
  if [[ "${expected}" != "${actual}" ]]; then
    echo "[FAIL] ${label}: expected '${expected}', got '${actual}'" >&2
    FAILURES=$((FAILURES + 1))
  else
    echo "[PASS] ${label}"
  fi
}

assert_contains() {
  local haystack="$1"
  local needle="$2"
  local label="$3"
  if [[ "${haystack}" != *"${needle}"* ]]; then
    echo "[FAIL] ${label}: expected output to contain '${needle}'" >&2
    echo "       actual: ${haystack}" >&2
    FAILURES=$((FAILURES + 1))
  else
    echo "[PASS] ${label}"
  fi
}

assert_fails() {
  local label="$1"
  shift
  if "$@" >/dev/null 2>&1; then
    echo "[FAIL] ${label}: expected non-zero exit" >&2
    FAILURES=$((FAILURES + 1))
  else
    echo "[PASS] ${label}"
  fi
}

if [[ ! -x "${TARGET}" ]]; then
  echo "[FAIL] ${TARGET} does not exist or is not executable" >&2
  exit 1
fi

# 1. write-auth-key：支持 Base64 与原始 PEM，并校验权限 600 与非法输入拒绝
SAMPLE_PEM=$'-----BEGIN PRIVATE KEY-----\nMIGHAgEAMBMGByqGSM49AgEGCCqGSM49AwEHBG0wawIBAQQgtestkeydata\n-----END PRIVATE KEY-----'
SAMPLE_B64="$(printf '%s\n' "${SAMPLE_PEM}" | base64 | tr -d '\n')"

APP_STORE_CONNECT_API_PRIVATE_KEY="${SAMPLE_B64}" bash "${TARGET}" write-auth-key "${TMP_DIR}/from-b64.p8"
assert_contains "$(cat "${TMP_DIR}/from-b64.p8")" "-----BEGIN PRIVATE KEY-----" "write-auth-key decodes base64 PEM"
assert_eq "600" "$(stat -f '%Lp' "${TMP_DIR}/from-b64.p8")" "write-auth-key sets 600 permissions"

APP_STORE_CONNECT_API_PRIVATE_KEY="${SAMPLE_PEM}" bash "${TARGET}" write-auth-key "${TMP_DIR}/from-raw.p8"
assert_contains "$(cat "${TMP_DIR}/from-raw.p8")" "MIGHAgEAMBMGByqGSM49AgEGCCqGSM49AwEHBG0wawIBAQQgtestkeydata" "write-auth-key accepts raw PEM"

assert_fails "write-auth-key rejects empty key" env APP_STORE_CONNECT_API_PRIVATE_KEY="" bash "${TARGET}" write-auth-key "${TMP_DIR}/empty.p8"
assert_fails "write-auth-key rejects invalid non-PEM payload" env APP_STORE_CONNECT_API_PRIVATE_KEY="bm90LWEtcGVt" bash "${TARGET}" write-auth-key "${TMP_DIR}/bad.p8"

# 2. export-options：生成合法 plist，覆盖 upload / export 与自定义 teamID
bash "${TARGET}" export-options "${TMP_DIR}/upload.plist" upload JM3HNWA799
plutil -lint "${TMP_DIR}/upload.plist" >/dev/null
assert_eq "upload" "$(/usr/libexec/PlistBuddy -c 'Print :destination' "${TMP_DIR}/upload.plist")" "export-options sets destination=upload"
assert_eq "app-store-connect" "$(/usr/libexec/PlistBuddy -c 'Print :method' "${TMP_DIR}/upload.plist")" "export-options sets method=app-store-connect"
assert_eq "automatic" "$(/usr/libexec/PlistBuddy -c 'Print :signingStyle' "${TMP_DIR}/upload.plist")" "export-options sets signingStyle=automatic"
assert_eq "JM3HNWA799" "$(/usr/libexec/PlistBuddy -c 'Print :teamID' "${TMP_DIR}/upload.plist")" "export-options sets teamID"
assert_eq "false" "$(/usr/libexec/PlistBuddy -c 'Print :manageAppVersionAndBuildNumber' "${TMP_DIR}/upload.plist")" "export-options sets manageAppVersionAndBuildNumber=false"
assert_eq "true" "$(/usr/libexec/PlistBuddy -c 'Print :uploadSymbols' "${TMP_DIR}/upload.plist")" "export-options sets uploadSymbols=true"

bash "${TARGET}" export-options "${TMP_DIR}/export.plist" export
assert_eq "export" "$(/usr/libexec/PlistBuddy -c 'Print :destination' "${TMP_DIR}/export.plist")" "export-options supports destination=export"
assert_fails "export-options rejects invalid destination" bash "${TARGET}" export-options "${TMP_DIR}/bad.plist" invalid

# 3. archive：通过 stub xcodebuild 验证 iOS 无签名归档、macOS ad-hoc 签名归档与可选版本覆盖
STUB_XCODEBUILD="${TMP_DIR}/stub_xcodebuild.sh"
cat > "${STUB_XCODEBUILD}" << 'EOF'
#!/usr/bin/env bash
printf '%s\n' "$@" > "${STUB_ARGS_FILE}"
EOF
chmod +x "${STUB_XCODEBUILD}"

STUB_ARGS_FILE="${TMP_DIR}/ios-args.txt" XCODEBUILD_BIN="${STUB_XCODEBUILD}" \
  bash "${TARGET}" archive iOS "${TMP_DIR}/iOS.xcarchive" "${TMP_DIR}/dd-ios" "11" "2.0.2"
IOS_ARGS="$(tr '\n' ' ' < "${TMP_DIR}/ios-args.txt")"
assert_contains "${IOS_ARGS}" "-scheme OpenFilmly-iOS" "archive iOS uses OpenFilmly-iOS scheme"
assert_contains "${IOS_ARGS}" "generic/platform=iOS" "archive iOS uses generic iOS destination"
assert_contains "${IOS_ARGS}" "CODE_SIGNING_ALLOWED=NO" "archive iOS disables code signing during archive"
assert_contains "${IOS_ARGS}" "CODE_SIGNING_REQUIRED=NO" "archive iOS sets CODE_SIGNING_REQUIRED=NO"
assert_contains "${IOS_ARGS}" "CURRENT_PROJECT_VERSION=11" "archive iOS forwards build number override"
assert_contains "${IOS_ARGS}" "MARKETING_VERSION=2.0.2" "archive iOS forwards marketing version override"

STUB_ARGS_FILE="${TMP_DIR}/mac-args.txt" XCODEBUILD_BIN="${STUB_XCODEBUILD}" \
  bash "${TARGET}" archive macOS "${TMP_DIR}/macOS.xcarchive" "${TMP_DIR}/dd-mac"
MAC_ARGS="$(tr '\n' ' ' < "${TMP_DIR}/mac-args.txt")"
assert_contains "${MAC_ARGS}" "-scheme OpenFilmly-macOS" "archive macOS uses OpenFilmly-macOS scheme"
assert_contains "${MAC_ARGS}" "generic/platform=macOS" "archive macOS uses generic macOS destination"
assert_contains "${MAC_ARGS}" "CODE_SIGN_STYLE=Manual" "archive macOS sets manual signing style for ad-hoc"
assert_contains "${MAC_ARGS}" "CODE_SIGN_IDENTITY=-" "archive macOS uses ad-hoc signing to preserve entitlements"
assert_contains "${MAC_ARGS}" "PROVISIONING_PROFILE_SPECIFIER=" "archive macOS clears provisioning profile specifier"

assert_fails "archive rejects unknown platform" env STUB_ARGS_FILE="${TMP_DIR}/bad.txt" XCODEBUILD_BIN="${STUB_XCODEBUILD}" \
  bash "${TARGET}" archive tvOS "${TMP_DIR}/tv.xcarchive" "${TMP_DIR}/dd-tv"
assert_fails "archive rejects non-numeric build number" env STUB_ARGS_FILE="${TMP_DIR}/bad.txt" XCODEBUILD_BIN="${STUB_XCODEBUILD}" \
  bash "${TARGET}" archive iOS "${TMP_DIR}/iOS.xcarchive" "${TMP_DIR}/dd-ios" "abc"
assert_fails "archive rejects invalid marketing version" env STUB_ARGS_FILE="${TMP_DIR}/bad.txt" XCODEBUILD_BIN="${STUB_XCODEBUILD}" \
  bash "${TARGET}" archive iOS "${TMP_DIR}/iOS.xcarchive" "${TMP_DIR}/dd-ios" "11" "2.0.1-beta"

# 4. export：验证 ASC API Key 认证参数传递、本地免参数模式以及半配置拦截
STUB_ARGS_FILE="${TMP_DIR}/export-args.txt" XCODEBUILD_BIN="${STUB_XCODEBUILD}" \
  APP_STORE_CONNECT_API_KEY_PATH="${TMP_DIR}/from-b64.p8" \
  APP_STORE_CONNECT_API_KEY_ID="KEY1234567" \
  APP_STORE_CONNECT_API_ISSUER_ID="11111111-2222-3333-4444-555555555555" \
  bash "${TARGET}" export "${TMP_DIR}/iOS.xcarchive" "${TMP_DIR}/out" "${TMP_DIR}/upload.plist"
EXPORT_ARGS="$(tr '\n' ' ' < "${TMP_DIR}/export-args.txt")"
assert_contains "${EXPORT_ARGS}" "-exportArchive" "export runs xcodebuild -exportArchive"
assert_contains "${EXPORT_ARGS}" "-allowProvisioningUpdates" "export enables -allowProvisioningUpdates for Cloud Signing"
assert_contains "${EXPORT_ARGS}" "-authenticationKeyPath ${TMP_DIR}/from-b64.p8" "export passes -authenticationKeyPath"
assert_contains "${EXPORT_ARGS}" "-authenticationKeyID KEY1234567" "export passes -authenticationKeyID"
assert_contains "${EXPORT_ARGS}" "-authenticationKeyIssuerID 11111111-2222-3333-4444-555555555555" "export passes -authenticationKeyIssuerID"

STUB_ARGS_FILE="${TMP_DIR}/export-local.txt" XCODEBUILD_BIN="${STUB_XCODEBUILD}" \
  APP_STORE_CONNECT_API_KEY_PATH="" APP_STORE_CONNECT_API_KEY_ID="" APP_STORE_CONNECT_API_ISSUER_ID="" \
  bash "${TARGET}" export "${TMP_DIR}/iOS.xcarchive" "${TMP_DIR}/out-local" "${TMP_DIR}/upload.plist"
LOCAL_EXPORT_ARGS="$(tr '\n' ' ' < "${TMP_DIR}/export-local.txt")"
assert_contains "${LOCAL_EXPORT_ARGS}" "-allowProvisioningUpdates" "export without ASC env still enables -allowProvisioningUpdates"
if [[ "${LOCAL_EXPORT_ARGS}" == *"-authenticationKeyPath"* ]]; then
  echo "[FAIL] export without ASC env must not pass -authenticationKeyPath" >&2
  FAILURES=$((FAILURES + 1))
else
  echo "[PASS] export without ASC env omits -authenticationKeyPath"
fi

assert_fails "export rejects partial ASC credentials" env \
  STUB_ARGS_FILE="${TMP_DIR}/export-bad.txt" XCODEBUILD_BIN="${STUB_XCODEBUILD}" \
  APP_STORE_CONNECT_API_KEY_PATH="${TMP_DIR}/from-b64.p8" \
  APP_STORE_CONNECT_API_KEY_ID="KEY1234567" \
  APP_STORE_CONNECT_API_ISSUER_ID="" \
  bash "${TARGET}" export "${TMP_DIR}/iOS.xcarchive" "${TMP_DIR}/out" "${TMP_DIR}/upload.plist"

# 5. audit：构造最小模拟 iOS/macOS archive 验证合规检查（通过与失败路径）
make_mock_ios_archive() {
  local root="$1"
  local app="${root}/Products/Applications/Open Filmly.app"
  mkdir -p "${app}"
  touch "${app}/PrivacyInfo.xcprivacy"
  printf 'clean binary payload\n' > "${app}/Open Filmly"
  cat > "${app}/Info.plist" << 'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleShortVersionString</key><string>2.0.1</string>
  <key>CFBundleVersion</key><string>10</string>
  <key>ITSAppUsesNonExemptEncryption</key><false/>
</dict></plist>
PLIST
}

make_mock_macos_archive() {
  local root="$1"
  local entitlements_xml="$2"
  local app="${root}/Products/Applications/Open Filmly.app"
  mkdir -p "${app}/Contents/MacOS" "${app}/Contents/Resources"
  touch "${app}/Contents/Resources/PrivacyInfo.xcprivacy"
  cp /usr/bin/true "${app}/Contents/MacOS/Open Filmly"
  cat > "${app}/Contents/Info.plist" << 'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleExecutable</key><string>Open Filmly</string>
  <key>CFBundleIdentifier</key><string>com.openfilmly.openFilmly</string>
  <key>CFBundleShortVersionString</key><string>2.0.1</string>
  <key>CFBundleVersion</key><string>10</string>
  <key>ITSAppUsesNonExemptEncryption</key><false/>
</dict></plist>
PLIST
  if [[ -n "${entitlements_xml}" ]]; then
    printf '%s\n' "${entitlements_xml}" > "${root}/ent.plist"
    codesign --force --sign - --entitlements "${root}/ent.plist" "${app}" >/dev/null 2>&1
  else
    codesign --force --sign - "${app}" >/dev/null 2>&1
  fi
}

make_mock_ios_archive "${TMP_DIR}/good-ios.xcarchive"
bash "${TARGET}" audit iOS "${TMP_DIR}/good-ios.xcarchive"
echo "[PASS] audit iOS passes on valid mock archive"

make_mock_ios_archive "${TMP_DIR}/bad-debug-ios.xcarchive"
printf '%s\n' "--ui-testing" >> "${TMP_DIR}/bad-debug-ios.xcarchive/Products/Applications/Open Filmly.app/Open Filmly"
assert_fails "audit iOS rejects debug flag in binary" bash "${TARGET}" audit iOS "${TMP_DIR}/bad-debug-ios.xcarchive"

make_mock_ios_archive "${TMP_DIR}/bad-privacy-ios.xcarchive"
rm -f "${TMP_DIR}/bad-privacy-ios.xcarchive/Products/Applications/Open Filmly.app/PrivacyInfo.xcprivacy"
assert_fails "audit iOS rejects missing PrivacyInfo.xcprivacy" bash "${TARGET}" audit iOS "${TMP_DIR}/bad-privacy-ios.xcarchive"

make_mock_ios_archive "${TMP_DIR}/bad-sensitive-ios.xcarchive"
printf '%s\n' "Google Play" >> "${TMP_DIR}/bad-sensitive-ios.xcarchive/Products/Applications/Open Filmly.app/Open Filmly"
assert_fails "audit iOS rejects 2.3.10 sensitive strings" bash "${TARGET}" audit iOS "${TMP_DIR}/bad-sensitive-ios.xcarchive"

GOOD_MAC_ENT='<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd"><plist version="1.0"><dict><key>com.apple.security.app-sandbox</key><true/></dict></plist>'
BAD_MAC_ENT='<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd"><plist version="1.0"><dict><key>com.apple.security.app-sandbox</key><true/><key>com.apple.security.files.downloads.read-write</key><true/></dict></plist>'

make_mock_macos_archive "${TMP_DIR}/good-mac.xcarchive" "${GOOD_MAC_ENT}"
bash "${TARGET}" audit macOS "${TMP_DIR}/good-mac.xcarchive"
echo "[PASS] audit macOS passes with App Sandbox entitlement"

make_mock_macos_archive "${TMP_DIR}/no-sandbox-mac.xcarchive" ""
assert_fails "audit macOS rejects missing App Sandbox entitlement" bash "${TARGET}" audit macOS "${TMP_DIR}/no-sandbox-mac.xcarchive"

make_mock_macos_archive "${TMP_DIR}/extra-ent-mac.xcarchive" "${BAD_MAC_ENT}"
assert_fails "audit macOS rejects extra files.downloads.read-write entitlement" bash "${TARGET}" audit macOS "${TMP_DIR}/extra-ent-mac.xcarchive"

if [[ "${FAILURES}" -gt 0 ]]; then
  echo "Tests failed: ${FAILURES}" >&2
  exit 1
fi
echo "All ci_app_store.sh tests passed!"

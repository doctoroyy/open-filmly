# Open Filmly — Agent Guide

本文件面向在本仓库工作的 Coding Agents（Claude Code、Codex、Antigravity 等），记录项目结构、Apple App Store 自动化发版流程与常用校验命令。

## 仓库结构
- `native/`：Apple 原生端（SwiftUI + `OpenFilmlyCore` Swift Package，XcodeGen 工程见 `native/project.yml`）。
- `native-android/`：Android（Kotlin Compose）与 Windows Desktop（Compose + LibVLC）端。
- `tmdb-proxy/`：Cloudflare Worker 只读 TMDB 公共缓存代理（Edge Cache + D1，线上域名 `https://api.filmly.doctoroyy.net/tmdb/3`，用户留空 TMDB Key 时客户端自动走此代理，自填 Key 时直连）。
- `site/`：官网、隐私政策、使用条款、技术支持与开源许可静态页（`https://filmly.doctoroyy.net`）。
- `native/store-assets/APP_STORE_SUBMISSION.md`：App Store Connect 提审文案、审核备注、内购与自动化配置详情。

## Apple App Store 发版流程（优先使用 GitHub Actions）

**不要在本地手动折腾证书导出、`.p12` 或 Xcode Organizer 上传**；仓库已配置好基于 **Xcode Cloud Signing** 的 GitHub Actions 自动归档、合规审计与上传流程：

- 工作流：`.github/workflows/app-store-release.yml`（名称：`App Store Release (iOS & macOS)`）
- 共享脚本：`native/scripts/ci_app_store.sh`（单测：`native/scripts/test_ci_app_store.sh`）
- 认证方式：仓库已配置 3 个 App Store Connect API Key Secrets（`APP_STORE_CONNECT_API_KEY_ID`、`APP_STORE_CONNECT_API_ISSUER_ID`、`APP_STORE_CONNECT_API_PRIVATE_KEY`），默认 Team ID 为 `JM3HNWA799`（可通过仓库变量 `APPLE_TEAM_ID` 覆盖）。无需 `.p12` 证书或手动 Provisioning Profile。
- Runner 设计：故意合并为 **单台 `macos-latest` runner** 串行执行校验、iOS 与 macOS 归档上传，避免 GitHub MacCloud arm64 高峰期多 job 抢机子触发 15 分钟排队超时。改动 Apple workflow 时请保持单 runner 结构。
- 签名机制：
  - **iOS**：无签名 Release Archive（`CODE_SIGNING_ALLOWED=NO`）→ `xcodebuild -exportArchive -allowProvisioningUpdates` 由 Apple Cloud Signing 重签并嵌入 App Store Profile。
  - **macOS**：ad-hoc 签名归档（`CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="-"`）以保留 `native/Resources/macOS-Release.entitlements` 全部 5 项 App Sandbox 权限 → `xcodebuild -exportArchive` 由 Apple Cloud Signing 重签为 `Apple Distribution` 与 `3rd Party Mac Developer Installer`（`.pkg`）。

### 触发方式
1. **升级版本号（发正式版前）**：
   - 同步更新 `native/project.yml` 里的 `MARKETING_VERSION` 与 `CURRENT_PROJECT_VERSION`，运行 `cd native && xcodegen generate` 同步 `OpenFilmly.xcodeproj/project.pbxproj`。
   - 运行 `bash native/scripts/test_store_version.sh` 确认双端 Info.plist 与 `project.yml` / `project.pbxproj` 一致，然后合并推到 `main`。
2. **命令行触发直传 App Store Connect（推荐）**：
   ```bash
   gh workflow run "app-store-release.yml" \
     -R doctoroyy/open-filmly \
     --ref main \
     -f platform=all \
     -f destination=upload
   ```
   - 仅试跑云端签名而不上传：把 `-f destination=upload` 改为 `-f destination=export`（会在 Run Artifacts 产出签好名的 `.ipa` 与 `.pkg`）。
   - 仅发单端：`-f platform=iOS` 或 `-f platform=macOS`。
   - 临时覆盖版本号/构建号（不改源码）：额外传 `-f build_number=<数字> -f marketing_version=<X.Y.Z>`。
3. **Tag 自动触发**：
   ```bash
   git tag appstore-vX.Y.Z && git push origin appstore-vX.Y.Z
   ```

## 常用本地校验命令
- Apple 核心单测：`swift test --package-path native`
- 商店版本号一致性：`bash native/scripts/test_store_version.sh`
- App Store CI 脚本单测：`bash native/scripts/test_ci_app_store.sh`
- TMDB 代理单测：`node --test tmdb-proxy/test/index.test.mjs`
- 本机如需排查 `ci_app_store.sh`：支持独立调用 `archive`、`audit`、`export-options`、`export` 子命令；如传 `APP_STORE_CONNECT_API_KEY_PATH` / `KEY_ID` / `ISSUER_ID` 则走 API Key，不传则沿用本机 Xcode 账号会话。

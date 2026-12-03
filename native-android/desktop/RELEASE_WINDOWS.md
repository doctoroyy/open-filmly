# Open Filmly Windows 桌面端发布与 Microsoft Store 上架指南

本文档说明 Open Filmly Windows x64 桌面端（Compose Multiplatform + `:core` 共享业务层 + JNA 动态链接 LGPLv2.1+ LibVLC）的环境要求、打包与验证步骤，以及 Microsoft Store 免费上架流程与提审文案。

## 1. 环境与工具要求

| 组件 | 推荐版本 | 用途 |
| :--- | :--- | :--- |
| JDK | Temurin JDK 21（兼容 JDK 17 目标） | Gradle 构建、`jpackage` 与 Compose Desktop 分发 |
| WiX Toolset v3 | v3.14 / v3.11 | `:desktop:packageMsi` 生成 Windows MSI 安装包（`candle.exe` / `light.exe`） |
| Windows 10/11 SDK | 10.0.19041+ | 提供 `makeappx.exe` 用于打包 MSIX |
| 官方 LGPL LibVLC | 3.0.21 (win64) | 运行时通过 JNA 动态加载 `libvlc.dll`、`libvlccore.dll` 与 `plugins/` |

> **LGPLv2.1+ 合规说明**：Open Filmly 桌面端在运行时通过 JNA FFI 动态链接官方未修改的 LGPLv2.1+ LibVLC 共享库，不引入 GPLv3 的 `vlcj`，并在所有分发形态（Portable ZIP、MSI、MSIX）及输出目录随包附带 `native-android/desktop/packaging/THIRD-PARTY-LICENSES.txt`。

## 2. 本地测试与离屏冒烟渲染验收

在 `native-android/` 目录下执行：

```bash
# 全量单元测试与桌面端编译验证
./gradlew :core:test :desktop:test :desktop:compileKotlin :app:testDebugUnitTest --console=plain

# 无头离屏冒烟渲染（生成 5 张 1280x800 PNG 截图）
./gradlew :desktop:run --args="--smoke-render-dir=/tmp/open-filmly-smoke" --console=plain
```

冒烟渲染成功后，目标目录将产出：
- `01_home_dark.png`（暗色首页）
- `02_home_light.png`（浅色首页）
- `03_detail_no_artwork.png`（无图紧凑详情页）
- `04_settings_legal.png`（设置页与法律/LGPL 声明入口）
- `05_player_overlay.png`（桌面播放器暖琥珀控制层）

## 3. Windows 自动化打包与脚本审校清单

### 3.1 GitHub Actions 工作流
工作流位于 `.github/workflows/windows-desktop.yml`（运行于 `windows-latest`）：
1. 配置 **Temurin JDK 21** 与 `native-android/` Gradle 依赖缓存。
2. 自动检测或安装 **WiX Toolset v3**，并将 `candle.exe` / `light.exe` 所在目录加入构建 `PATH`。
3. 运行 `:core:test :desktop:test :desktop:compileKotlin` 单元测试与编译检查。
4. 调用打包脚本产出 Portable ZIP、MSI、MSIX 与 `THIRD-PARTY-LICENSES.txt`，并上传至 `windows-desktop-packages` 构建产物。

### 3.2 随包资源与脚本加固项
- `desktop/build.gradle.kts` 已配置 `appResourcesRootDir` 指向 `desktop/build/app-resources`，确保后续执行 `:desktop:createDistributable` 与 `:desktop:packageMsi` 时均可自动打包内置资源。
- `desktop/packaging/msix/Assets/` 已生成 `AppxManifest.xml` 所需的全部 5 张标准尺寸 PNG 图标（`StoreLogo.png`、`Square44x44Logo.png`、`Square71x71Logo.png`、`Square150x150Logo.png`、`Wide310x150Logo.png`）。
- 建议在 Windows 本地同步对 `native-android/scripts/package-windows.ps1` 应用以下 4 项加固改动：
  1. **官方 ZIP 直链 + SHA-256 校验**：将 LibVLC 归档切换为 VideoLAN 官方归档目录直链的 `vlc-3.0.21-win64.zip` 并校验同目录 `.sha256` 哈希后使用系统内置解压命令展开（避免镜像跳转页返回 HTML）。
  2. **构建前预置 `app-resources`**：将 `libvlc.dll`、`libvlccore.dll`、`plugins/` 预置到 `desktop/build/app-resources/windows-x64/libvlc/`，将 `THIRD-PARTY-LICENSES.txt` 预置到 `desktop/build/app-resources/common/`，确保 MSI 与 Portable 均内置完整运行库与许可证。
  3. **防目录嵌套与临时文件清理**：复制 `plugins/` 前先移除已有目标目录以防嵌套，并在 `finally` 中清理临时目录。
  4. **MSIX 图标同步**：打包 MSIX 时将 `desktop/packaging/msix/Assets/` 复制到暂存目录的 `Assets/` 并校验 5 张图标齐全后再运行 `makeappx.exe`。

## 4. Microsoft Store 免费上架步骤

1. **注册开发者账号并保留应用名**：登录 Microsoft Partner Center 注册个人开发者账号（个人开发者支持零注册费入驻，按指引完成实名认证），在 **Apps and games -> New product -> MSIX or PWA app** 中保留应用名 `Open Filmly`（若重名可选 `Open Filmly Media Player`）。
2. **回填商店身份标识**：在 Partner Center 的 **Product management -> Product Identity** 复制分配的 `Name` 与 `Publisher`，更新至 `native-android/desktop/packaging/msix/AppxManifest.xml` 的 `<Identity>` 节点（保持 `Version="1.1.0.0"`、`ProcessorArchitecture="x64"`）。
3. **打包并上传 MSIX**：在 Windows 环境生成 `OpenFilmly-Windows-x64.msix`（提交至商店无需购买商业代码签名证书，审核通过后由 Microsoft Store 自动签名；仅本地侧载测试需自签名证书）。
4. **完善提交信息并提审**：
   - **Pricing and availability**：定价选择 **Free（免费）**，市场选择 **All markets**，可见性设为 **Public**。
   - **Properties**：分类选择 **Photo & video -> Video players & editors**，并填写隐私政策页面 URL。
   - **Age ratings**：完成 IARC 年龄分级问卷（本地媒体播放器无内置暴力、成人或赌博内容，通常获评 3+ / Everyone）。
   - **Packages**：上传 `OpenFilmly-Windows-x64.msix`，确认平台勾选 **Windows 10/11 Desktop (x64)**。
   - **Store listings**：添加 **简体中文（zh-CN）** 与 **English (United States)（en-US）** 两个语言页面，上传 1280×800 桌面端截图。
   - **Submission options -> Notes for certification**：粘贴第 5.3 节审核备注并点击 **Submit to the Store**（通常 1–3 个工作日完成审核）。

## 5. Microsoft Store 提审文案

### 5.1 简体中文（zh-CN）

- **应用名称**：Open Filmly
- **简短描述**：面向本地与局域网影音收藏的现代化免费桌面播放器，支持海报墙整理、SMB/WebDAV/Emby 直连与可选 AI 影视助手。
- **详细描述**：
  Open Filmly 是一款专为本地与局域网个人影音库打造的免费 Windows 桌面媒体播放器与影视管理应用。
  - **本地与局域网多源接入**：支持添加本地磁盘目录、SMB 共享、WebDAV 网盘以及 Emby / Jellyfin 服务器，统一整理电影与剧集。
  - **清爽海报墙与智能标题清洗**：自动识别常见影视命名规范（分辨率、编码、季/集号），展示干净片名、剧集列表、收藏夹与继续观看进度。
  - **多格式原生级播放**：通过 JNA 动态加载官方 LGPLv2.1+ LibVLC 播放内核，支持 MKV、MP4、AVI、MOV、TS、WebM 等常见格式，提供音轨切换、外挂字幕加载、倍速调节与断点续播。
  - **可选隐私优先 AI 助手**：支持连接本地 Ollama 或用户自定义云端大模型；启用云端模型前会明确弹窗征求隐私同意，所有个人片库数据仅存储在本地 SQLite 数据库。
  - **暗色与浅色双主题**：适配桌面高分屏布局，支持全局快速检索与快捷键面板。
  说明：Open Filmly 仅为本地与个人局域网媒体播放管理工具，不提供、不内置任何受版权保护的影视内容。
- **更新日志（1.1.0）**：首个 Windows x64 正式桌面版，支持本地目录管理、SMB/WebDAV/Emby/Jellyfin 多源接入、收藏与续播进度本地持久化、暗色/浅色双主题、快速检索及云端 AI 隐私同意流。
- **搜索关键词**：`本地播放器`, `局域网播放器`, `海报墙`, `SMB`, `WebDAV`, `Emby`, `Jellyfin`

### 5.2 English (en-US)

- **App Name**: Open Filmly
- **Short Description**: A free, modern Windows desktop media player and library organizer for local drives, SMB, WebDAV, and Emby/Jellyfin with optional AI companion.
- **Description**:
  Open Filmly is a free Windows desktop media player and personal library manager built for local storage and home LAN collections.
  - **Local & LAN Sources**: Scan local folders or connect to SMB shares, WebDAV servers, and Emby / Jellyfin instances from one unified library.
  - **Clean Poster Library & Title Parsing**: Automatically cleans release tags and extracts season/episode metadata for movies and TV series, with Favorites and Continue Watching persisted locally.
  - **Multi-Format Playback**: Dynamically loads official LGPLv2.1+ LibVLC runtime for MKV, MP4, AVI, MOV, TS, and WebM playback with audio track switching, external subtitles, playback speed control, and resume progress.
  - **Optional Privacy-First AI Companion**: Works with local Ollama or user-supplied cloud LLM endpoints. Explicit privacy consent is required before sending any query to a cloud provider, and all library metadata stays in a local SQLite database.
  - **Light & Dark Themes**: Clean desktop layout with instant library quick search and keyboard-friendly navigation.
  Note: Open Filmly is strictly a personal media player and organizer. It does not host, bundle, or provide any copyrighted video content.
- **What's New (1.1.0)**: Initial Windows x64 desktop release with local folder scanning, SMB / WebDAV / Emby / Jellyfin source management, persistent favorites and resume progress, dark/light themes, instant search, and cloud AI privacy consent flow.
- **Search Terms**: `media player`, `video player`, `SMB`, `WebDAV`, `Emby`, `Jellyfin`, `local library`

### 5.3 微软审核团队备注（Notes for Certification）

1. **Full-Trust Capability Justification**: Open Filmly is a Desktop Bridge (MSIX) local and LAN media player. Full-trust access is required to read user-selected local video folders, run a loopback HTTP range proxy for LAN streaming (SMB/WebDAV), and dynamically load the bundled official LGPLv2.1+ LibVLC shared libraries (`libvlc.dll`, `libvlccore.dll`, `plugins/`) via JNA.
2. **No Bundled Copyrighted Content**: Open Filmly does not include, host, or link to any copyrighted movies or TV shows. Reviewers can test playback by adding any local `.mp4` or `.mkv` folder in Settings -> Local Folders.
3. **Optional AI Features & Privacy**: AI features are optional and disabled by default until the user configures a local Ollama server or their own API key. Cloud AI requests require explicit user consent stored locally.
4. **Open-Source Compliance**: Third-party license notices (including LGPLv2.1+ notices for dynamically linked LibVLC) are bundled inside the package as `THIRD-PARTY-LICENSES.txt` and published at `https://filmly.doctoroyy.net/licenses`.


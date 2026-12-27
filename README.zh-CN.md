# Open Filmly

[English](README.md) · [简体中文](README.zh-CN.md)

<p align="left">
  <a href="https://apps.apple.com/us/app/open-filmly/id6836397538"><img src="docs/badges/open-filmly-app-icon.png" alt="Open Filmly 应用图标" height="40" /></a>
  <a href="https://apps.apple.com/us/app/open-filmly/id6836397538"><img src="docs/badges/download-on-the-app-store-zh-cn.svg" alt="在 App Store 下载" height="40" /></a>
</p>

<p align="left">
  <strong>官方网站：</strong><a href="https://filmly.doctoroyy.net">https://filmly.doctoroyy.net</a> ·
  <strong>App Store：</strong><a href="https://apps.apple.com/us/app/open-filmly/id6836397538">在 App Store 下载 Open Filmly</a> ·
  <strong>桌面端与 Android 下载：</strong><a href="https://github.com/doctoroyy/open-filmly/releases">GitHub Releases</a>
</p>

Open Filmly 是一个本地优先、自托管的开源 **AI-native Personal Media OS（AI 原生个人媒体操作系统）**。它连接你本地、SMB、WebDAV、Emby 与 Jellyfin 中的私人影视库，提供 TMDB 元数据刮削、持久化观看记忆、原生硬件加速播放以及内置的 **Filmly Agent**。

> **Open Filmly：覆盖 Apple、Android 与 Windows 桌面的纯原生 AI 私人影视操作系统。**

### 桌面端（macOS）

![Open Filmly macOS 首页](docs/screenshots/home.png)

![Open Filmly macOS 电视剧详情](docs/screenshots/tv-detail.png)

### 移动端（iOS）

<p align="center">
  <img src="docs/screenshots/ios-home.png" alt="Open Filmly iOS 首页" width="30%" />
  <img src="docs/screenshots/ios-tv-detail.png" alt="Open Filmly iOS 剧集详情" width="30%" />
  <img src="docs/screenshots/ios-agent.png" alt="Open Filmly iOS Agent" width="30%" />
</p>

## 架构与纯原生多端实现

Open Filmly 全面采用 **纯原生跨端核心 + 原生 UI 栈** 构建：

| 平台 | 技术栈 | 目录 | 核心特性 |
| --- | --- | --- | --- |
| **iOS & macOS** | 纯原生 **SwiftUI**（`OpenFilmlyCore` + `OpenFilmlyApp`） | [`native/`](native/) | 暖亚麻浅色 / 深邃影院双主题设计系统、Liquid Glass 交互、VLCKit / MobileVLCKit 播放、SMB2 流式播放、旧版 SQLite 自动迁移、支持 TestFlight / App Store 分发 |
| **Android** | 纯原生 **Kotlin + Jetpack Compose** | [`native-android/app/`](native-android/app/) | 与 Apple 端 1:1 视觉与交互对齐、ExoPlayer 优先 + LibVLC 自动回退双引擎、SMB2 / WebDAV / Emby 播放 |
| **Windows 桌面端** | **Kotlin Compose Multiplatform + LibVLC** | [`native-android/desktop/`](native-android/desktop/) | 复用 `native-android/core/` 核心层、JNA 动态加载 LGPL LibVLC、支持 Portable ZIP / MSI / MSIX 打包分发 |

## 核心能力

### 媒体库与详情体验
- **多维度货架与分类**：最近播放续播、收藏、电影、电视剧、动漫、综艺、演唱会、纪录片等独立货架。
- **剧集分季与剧照缓存**：按季 Tab 切换与 16:9 分集剧照卡片，支持整季批量拉取与 30 天 SQLite 持久化缓存，剧照缺失时自动逐级回退剧集背景图/封面。
- **TMDB 元数据与演员栏**：30 天持久化「相关演员」横向头像栏、同题材「相关推荐」、可选自定义 TMDB API / 图片镜像基址；Apple 端全链路走原生 `NSURLSession`（自动继承系统 Wi-Fi HTTP/SOCKS 代理与 VPN）。
- **多协议媒体源**：支持本地目录、SMB / SMB2、WebDAV、Emby 与 Jellyfin，并支持跨设备数据库导入/导出与升级保数据。

### Filmly Agent（v2）
借鉴 **pi agent** 与 **opencode** 的核心交互范式，将分散的 AI 能力收敛为唯一、克制、高效的 **Filmly Agent** 工作台：
- **统一 ReAct 循环与 `AgentEvent` 流式协议**：在线多模型 Provider（Gemini / OpenAI / Anthropic 兼容接口）与本地离线规则引擎共用同一套 `thinking` / `tool_call_start` / `tool_call_result` / `plan_proposal` / `text_delta` / `turn_complete` 事件流。
- **正交原子工具集**：只读工具（`search_library`、`get_media_detail`、`library_overview`、`get_watch_memory`、`recommend_media`、`search_dialogue`、`list_collections`）自动执行并展示紧凑可折叠工具轨迹与内联可点击海报条。
- **可控的 Action Plan 审批流**：涉及命名整理或元数据修改的写操作（`propose_naming_plan`、`propose_fix_metadata`、`propose_smart_collection`）统一生成变更预览审批卡，必须经用户点击「批准执行」后才生效。
- **斜杠快捷指令**：输入框键入 `/` 自动弹出 `/find`、`/audit`、`/recommend`、`/rename`、`/memory`、`/clear` 快捷命令面板。
- **无剧透 AI 伴看**：结合当前播放进度提供剧情与人物问答，严格限定在已观看时间轴内。

### 原生播放体验
- macOS / iOS 使用 **VLCKit / MobileVLCKit**，Android 使用 **ExoPlayer → LibVLC** 双引擎，Windows 桌面端使用 **LibVLC**。
- 支持硬件解码、音轨与字幕轨道切换、外挂字幕、内置中文字体（`Noto Sans CJK SC`，根治 iOS 字幕豆腐块乱码）、倍速、上下集连播与移动端手势（三区双击、左右 Seek、左侧亮度、右侧音量、锁屏防误触）。

## 开发与构建

### Apple 原生端（iOS & macOS）

```bash
./native/scripts/fetch_vlckit.sh
cd native
xcodegen generate
open OpenFilmly.xcodeproj

# 运行 Swift Core 单元测试
swift test --package-path native
```

### Android 原生端

```bash
cd native-android
./gradlew :core:test :app:testDebugUnitTest :app:assembleDebug
```

### Windows 桌面端

```bash
cd native-android
./gradlew :core:test :desktop:test :desktop:run
```

---

Open Filmly 的终点不是“再做一个 Plex、Jellyfin 或播放器”，而是成为覆盖你所拥有媒体的 AI 原生个人媒体操作系统：让私人影视库真正变得可理解、可询问、可记忆、可行动。

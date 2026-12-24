# Open Filmly — App Store Connect 提审交付清单（iOS & macOS）

> **适用版本**：v2.0.0（Build 9）  
> **App Store Connect Apple ID**：`6836397538`（IAP `Filmly AI Pro`：`6849837241`）  
> **当前提审状态**：iOS `2.0.0 (9)`、macOS `2.0.0 (9)` 与 IAP `Filmly AI Pro` 均已提交审核（`正在等待审核`，首发 174 个国家/地区，暂不含中国大陆）  
> **Bundle ID**：`com.openfilmly.openFilmly`  
> **Team ID**：`JM3HNWA799`  
> **应用分类**：主分类「娱乐（Entertainment）」（App Store Connect 分类下拉无「Video」项）；macOS `LSApplicationCategoryType` 为 `public.app-category.video`  
> **隐私政策 URL**：`https://filmly.doctoroyy.net/privacy`  
> **使用条款 / EULA URL**：`https://filmly.doctoroyy.net/terms`  
> **技术支持 URL**：`https://filmly.doctoroyy.net/support`  
> **开源许可 URL**：`https://filmly.doctoroyy.net/licenses`  

> 所有面向商店的文案均已规避 Guideline 2.3.7（「免费 / Free」、价格承诺、未上线功能占位）及 Guideline 2.3.10（竞品平台名称）敏感词，可直接复制填入 App Store Connect。

---

## 一、商店元数据（可直接复制填表）

### 1. 简体中文（zh-Hans）

| 字段 | 字符上限 | 可直接复制内容 |
| :--- | :---: | :--- |
| **App 名称** | 30 | `Open Filmly` |
| **副标题（Subtitle）** | 30 | `私人影院播放器与智能片库`（12 字） |
| **推广文本（Promotional Text）** | 170 | `连接你的 NAS、WebDAV 与 Emby/Jellyfin 媒体库，自动刮削高清海报墙，畅享 4K HDR 流畅播放与防剧透 AI 字幕伴看。`（66 字） |
| **关键词（Keywords）** | 100 | `影院,播放器,NAS,SMB,WebDAV,Emby,Jellyfin,海报墙,MKV,4K,HDR,字幕,私有云,家庭影院,媒体库`（65 字符） |

#### 中文简介（Description）

```text
Open Filmly 是一款专为私人影音收藏打造的原生影院播放器与智能媒体库，为你的 iPhone、iPad 与 Mac 带来纯粹、克制、沉浸的观影体验。

【统一管理多源私人片库】
• 原生直连局域网 SMB / NAS、WebDAV、Emby / Jellyfin 媒体服务器以及设备本地影视目录。
• 自动清理发布组杂乱文件名，通过 TMDB 补全高清海报、剧照、评分、演职员表与分集简介。
• 互斥分类货架（电影、电视剧、动漫、纪录片、综艺、演唱会）与同剧集多来源智能去重。

【专业级原生播放引擎】
• 集成 VLCKit / LibVLC 专业解码核心，流畅播放 MKV、MP4、MOV、TS、M2TS、WebM 等主流影音容器与高码率 4K HDR 片源。
• 内置高精度 CJK 字幕排版引擎，支持内嵌与外挂 SRT/ASS 字幕切换、音轨选择、倍速播放、画面比例调节与断点续播。
• 支持全键盘快捷键（macOS / iPadOS 外接键盘：⌘F 全局搜索、⌘K 命令面板、空格播放/暂停、方向键精准快进快退）。

【双主题美学与隐私优先设计】
• 精心打磨「暗夜影院（Cinema Dark）」与「暖纸浅色（Editorial Light）」双主题，适应夜间观影与日间整理。
• 零广告、零账号强制登录、零云端中转追踪，你的媒体索引与观影记录完全保留在本地设备。

【Filmly AI Pro（一次性买断，无订阅）】
• Filmly Agent 工作台：用自然语言找片、执行片库健康体检、识别重复文件与缺失元数据，所有整理方案均先预览审批并支持一键回滚。
• AI 字幕防剧透伴看：观影过程中随时提问剧情脉络或台词背景，仅基于当前进度之前的字幕上下文回答，杜绝剧透。
• 自带密钥（BYOK）与本地模型自由切换：支持直连 Gemini、OpenAI、Anthropic、DeepSeek、通义千问或本地 Ollama 服务，API Key 仅保存在本机。

隐私政策：https://filmly.doctoroyy.net/privacy
使用条款与 EULA：https://filmly.doctoroyy.net/terms
技术支持：https://filmly.doctoroyy.net/support
```

#### 中文更新日志（What's New in This Version）

```text
Open Filmly 2.0 全面焕新，采用原生 SwiftUI 架构打造：
• 全新「暗夜影院」与「暖纸浅色」双主题界面，支持 iPhone、iPad 与 Mac 跨端自适应布局。
• 升级原生 SMB / WebDAV / Emby 浏览与一键入库流程，支持 macOS 沙盒安全作用域目录书签与旧版 SQLite 片库无损迁移。
• 全新 Filmly Agent 工作台与防剧透 AI 字幕伴看，支持多模型 BYOK 直连与本地 Ollama。
• 优化 VLCKit 解码与内置思源黑体 CJK 字幕渲染，显著提升高码率片源起播与拖动响应。
```

---

### 2. English (en-US)

| Field | Limit | Ready-to-Paste Content |
| :--- | :---: | :--- |
| **App Name** | 30 | `Open Filmly` |
| **Subtitle** | 30 | `Private Cinema & Smart Library` (30 chars) |
| **Promotional Text** | 170 | `Connect your NAS, WebDAV, and Emby/Jellyfin libraries with automatic poster walls, 4K HDR playback, and spoiler-safe AI subtitle companion.` (137 chars) |
| **Keywords** | 100 | `cinema,player,NAS,SMB,WebDAV,Emby,Jellyfin,MKV,4K,HDR,subtitles,media,library,streaming,home theater` (100 chars) |

#### English Description

```text
Open Filmly is a native private cinema player and smart media library crafted for iPhone, iPad, and Mac. Organize your personal movie and TV collections with a calm, distraction-free theater aesthetic.

[UNIFIED PRIVATE MEDIA LIBRARY]
• Stream directly from local folders, SMB / NAS shares, WebDAV servers, and Emby / Jellyfin media servers.
• Automatic filename cleanup and TMDB metadata enrichment for crisp posters, backdrops, ratings, and episode guides.
• Clean category shelves (Movies, TV Shows, Anime, Documentaries, Variety, Concerts) with multi-source deduplication.

[PRO-GRADE NATIVE PLAYBACK]
• Powered by VLCKit / LibVLC for smooth playback of MKV, MP4, MOV, TS, M2TS, and high-bitrate 4K HDR media.
• Embedded CJK font rendering for crisp subtitles, supporting embedded and external SRT/ASS tracks, multi-audio switching, playback speed, aspect ratios, and resume progress.
• Full keyboard navigation on Mac and iPad (⌘F Global Search, ⌘K Command Palette, Space to play/pause, arrow keys to seek).

[DUAL THEMES & PRIVACY FIRST]
• Switch seamlessly between Cinema Dark and Editorial Light themes tailored for night viewing and daytime browsing.
• No ads, no mandatory account sign-in, and no proprietary tracking servers. Your library index and watch history stay on your device.

[FILMLY AI PRO — ONE-TIME PURCHASE]
• Filmly Agent Workbench: Search your collection with natural language, run library health audits, spot duplicates or missing artwork, and approve every library change with one-click rollback.
• Spoiler-Safe AI Subtitle Companion: Ask questions about characters, plot threads, or dialogue while watching—strictly limited to subtitles before your current timestamp.
• Bring Your Own Key (BYOK) & Local Models: Connect directly to Gemini, OpenAI, Anthropic, DeepSeek, Qwen, or local Ollama with keys stored strictly on-device.

Privacy Policy: https://filmly.doctoroyy.net/privacy
Terms of Use (EULA): https://filmly.doctoroyy.net/terms
Support: https://filmly.doctoroyy.net/support
```

#### English What's New

```text
Open Filmly 2.0 arrives with a ground-up native SwiftUI experience:
• Refined Cinema Dark and Editorial Light themes across iPhone, iPad, and Mac.
• Streamlined SMB, WebDAV, Emby/Jellyfin, and local folder importing with macOS App Sandbox security-scoped bookmarks and lossless SQLite database migration.
• New Filmly Agent Workbench and spoiler-safe AI Subtitle Companion with BYOK cloud providers and local Ollama support.
• Improved VLCKit playback responsiveness and crisp embedded CJK subtitle rendering.
```

---

## 二、App Privacy（隐私营养标签）逐项勾选对照

在 App Store Connect → **App 隐私（App Privacy）** 中：

1. **隐私政策链接**：`https://filmly.doctoroyy.net/privacy`
2. **「您或您的第三方合作伙伴是否从此 App 收集数据？」（与 `PrivacyInfo.xcprivacy` 保持一致）**：
   - **代码与清单核对**：iOS 与 macOS 的 `PrivacyInfo.xcprivacy` 均声明了 `NSPrivacyCollectedDataTypeCrashData`（崩溃数据）与 `NSPrivacyCollectedDataTypePerformanceData`（性能数据），且均为 `Linked = false`、`Tracking = false`、`Purpose = AppFunctionality`。
   - **实际数据流**：`FilmlyMetricKitReporter` 仅将系统诊断载荷保存在设备本地 `Diagnostics/MetricKit/`；`FilmlySentryClient` 内置开发者的默认 Sentry DSN（Open Filmly 官方 Sentry 项目），用于匿名崩溃、错误与卡顿摘要上报，上报前自动脱敏 URL 凭据、token、密码等敏感信息，且不关联用户身份、不用于追踪。DSN 优先级为：用户在设置中填写的自有 DSN → 环境变量 `FILMLY_SENTRY_DSN` / `SENTRY_DSN` → `Info.plist` 的 `FilmlySentryDSN` → 内置默认 DSN。用户可随时在「设置 → 诊断与错误上报」关闭「自动上报崩溃与卡顿 (Sentry)」，关闭后不会发送任何诊断数据。
   - **后台勾选建议**：正式包内置默认 Sentry DSN 并默认开启匿名诊断上报（用户可在设置中关闭）；为避免 App Store 审核核对 `PrivacyInfo.xcprivacy` 时产生问卷冲突，请在 **App 隐私** 中勾选「崩溃数据」与「性能数据」（用途：App 功能；不与用户身份关联；不用于追踪），并保持「不进行追踪」。
3. **合规依据与 `PrivacyInfo.xcprivacy` 核对**：
   - `NSPrivacyTracking` = `false`（无任何广告归因、跨 App 追踪或 IDFA 使用）。
   - `NSPrivacyCollectedDataTypes` = `NSPrivacyCollectedDataTypeCrashData`、`NSPrivacyCollectedDataTypePerformanceData`（均 `Linked = false`、`Tracking = false`、`AppFunctionality`，对应可选自托管 Sentry 诊断能力与 MetricKit 本地诊断载荷；开发者不运营后端账号、遥测统计或 AI 代理中转服务器；媒体库 SQLite 数据库、SMB/WebDAV/Emby 凭据及 BYOK API Key 均仅保存在用户本机）。
   - **第三方 AI 服务披露（Guideline 5.1.2(i)）**：应用通过 `LlmContentAccess` 统一门控所有可能发送用户内容的 AI 调用（Filmly Agent 对话、后台会话标题生成、播放器 AI 字幕伴看、问 Filmly 与自动/手动元数据补全）。在向非本机模型发送内容前，弹出原生知情同意弹窗（`AiPrivacyConsentModal`），明确披露接收方（服务商名称与域名）与可能发送的数据范围。授权以「服务商 + 接口地址」的 SHA-256 哈希绑定保存在 `filmly.ai_third_party_consent.v2`（不保存完整 URL 与 API Key），更换服务商或地址后必须重新确认；仅内置 `embedded://` 或指向 `localhost` / `127.0.0.1` / `::1` 的本机 Ollama / llama.cpp 免弹窗，远程或局域网地址同样需要授权。连接测试仅发送固定探测文本，不会发送片库内容，也不会授予后续内容访问权限。
   - **`NSPrivacyAccessedAPITypes`（已写入 iOS & macOS `PrivacyInfo.xcprivacy`）**：
     - `NSPrivacyAccessedAPICategoryUserDefaults` — `CA92.1`（保存应用偏好、AI 同意标记与离线内购缓存）
     - `NSPrivacyAccessedAPICategoryFileTimestamp` — `C617.1`、`0A2A.1`（扫描本地/用户授权媒体目录文件修改时间以实现增量刷新）
     - `NSPrivacyAccessedAPICategoryDiskSpace` — `E174.1`（海报缓存与数据库备份前检查可用磁盘空间）
     - `NSPrivacyAccessedAPICategorySystemBootTime` — `35F9.1`（播放器帧时钟、缓冲与手势防抖计时）
4. **出口合规（Export Compliance）**：
   - `ITSAppUsesNonExemptEncryption` 已在 iOS 与 macOS `Info.plist` 中设为 `false`（仅使用系统标准 HTTPS/TLS 通信及 SMB NTLMv2 认证，无自定义非豁免加密算法）。

---

## 三、App Review Notes（审核备注 — 英文 + 中文对照）

> 建议在 App Store Connect 的 **App Review Information → Notes** 中直接粘贴下方英文版（可附上中文版供双语审核参考）。

### English Version (Paste directly into App Review Notes)

```text
Hello App Review Team,

Thank you for reviewing Open Filmly. Below are technical notes to help expedite the review:

1. No Login Required & Immediate Local Testing:
Open Filmly does not require account registration or login. Reviewers can test core playback and library features immediately by:
- Going to Sources -> Local Storage -> Import Video (iOS) or Add Folder (macOS) to add any sample MP4/MKV video file, OR
- Connecting to any local/LAN SMB (NAS), WebDAV, or Emby/Jellyfin server.

2. App Transport Security (ATS - NSAllowsArbitraryLoads & NSAllowsLocalNetworking):
Open Filmly is a private media player designed to connect to user-configured, self-hosted media servers (such as home NAS devices, LAN WebDAV servers, Emby/Jellyfin servers, and local Ollama instances) that frequently run on private IP addresses (e.g., 192.168.x.x) or plain HTTP endpoints without public CA-signed HTTPS certificates. Arbitrary/local loads are strictly required to support these user-entered private media sources. All built-in links (Privacy Policy, Terms, Support, TMDB API) use HTTPS.

3. macOS App Sandbox Entitlements (com.apple.security.network.server):
On macOS, Open Filmly uses a strictly local loopback HTTP Range proxy (LocalHttpRangeProxyServer, bound exclusively to 127.0.0.1 on an ephemeral port) solely to bridge authenticated SMB2/3 byte streams to the embedded playback engine (VLCKit/AVPlayer) for smooth seeking and buffering. No external network ports are exposed, and no remote devices can connect to this local proxy.
All other sandbox entitlements are minimal and strictly necessary:
- com.apple.security.app-sandbox: Required for Mac App Store.
- com.apple.security.network.client: Connecting to user-configured NAS/WebDAV/Emby/TMDB/BYOK AI endpoints.
- com.apple.security.files.user-selected.read-write & files.bookmarks.app-scope: User-selected local video folders, external subtitles, and lossless SQLite library import/export via system Open/Save panels.

4. Filmly AI Pro (One-Time Non-Consumable IAP) & BYOK Privacy (Guideline 5.1.2(i)):
- Product ID: com.openfilmly.openFilmly.ai_pro (Non-Consumable, one-time unlock).
- Users can unlock Filmly Agent Workbench and AI Subtitle Companion via standard StoreKit 2 purchase or Restore Purchases.
- AI features use a Bring-Your-Own-Key (BYOK) architecture or on-device models (embedded llama.cpp or loopback Ollama). All content-bearing LLM calls (Agent chat, background conversation title generation, AI subtitle companion, Ask Filmly, and metadata enrichment) are gated by `LlmContentAccess`. Before sending user content to any non-loopback endpoint—including remote/LAN Ollama or llama.cpp endpoints—the app presents an explicit in-app consent dialog identifying the recipient provider/host and the data categories sent. Consent is stored as a SHA-256 hash scoped to the selected provider ID and endpoint URL (without persisting the URL or API key), so switching provider or endpoint requires fresh consent. Connection tests use a fixed probe only and never grant content access. Open Filmly operates no intermediary AI server and collects no user chat or media data.
- Core media library management and local/SMB/WebDAV/Emby playback work completely without purchasing Filmly AI Pro or enabling cloud AI.

5. Diagnostics Privacy Manifest:
Open Filmly declares unlinked, non-tracking Crash Data and Performance Data (App Functionality) in `PrivacyInfo.xcprivacy` to cover Sentry crash/error diagnostics and local MetricKit diagnostic payloads. Open Filmly bundles a default Sentry DSN for the developer's own Sentry project, so anonymous crash, error, and hang summaries are sent to Sentry for diagnostics by default. Credentials and sensitive query parameters are redacted before upload, and the data is not linked to the user's identity and is not used for tracking. Users can turn this off at any time in Settings -> Diagnostics & Error Reporting ("自动上报崩溃与卡顿 (Sentry)"), or enter their own Sentry DSN.

6. Open Source Licenses:
Open Filmly embeds MobileVLCKit (iOS) / VLCKit (macOS) as dynamic frameworks under LGPL v2.1+. Full license disclosures and source links are accessible in-app under Settings -> Open Source Licenses and at https://filmly.doctoroyy.net/licenses.

Please feel free to reach out via https://filmly.doctoroyy.net/support if any additional information is needed.
```

### 中文对照说明

1. **无登录即可测试**：应用不强制注册或登录。审核员可直接在「资源库 → 本地存储」导入任意本地 MP4/MKV 视频，或连接局域网 SMB / WebDAV / Emby / Jellyfin 私有源进行完整播放与片库管理测试。
2. **ATS 例外原因（`NSAllowsArbitraryLoads` / `NSAllowsLocalNetworking`）**：应用面向用户自建的家庭 NAS、局域网 WebDAV、Emby/Jellyfin 媒体服务器及本地 Ollama 服务，此类私有源普遍使用内网 IP（如 `192.168.x.x`）与自建 HTTP 端口，无法要求公网 CA 证书；应用内置的隐私政策、条款、支持页与默认 TMDB 请求均使用 HTTPS。
3. **macOS 沙盒 `com.apple.security.network.server` 权限原因**：仅用于在本地回环地址 `127.0.0.1` 的随机端口启动 `LocalHttpRangeProxyServer`，将 SMB2/3 认证字节流桥接为支持 HTTP Range 拖拽的本地流供 VLCKit/AVPlayer 流畅播放，绝不监听外部网卡或对外暴露端口。其余 4 项权限（`app-sandbox`、`network.client`、`files.user-selected.read-write`、`files.bookmarks.app-scope`）均为最小必需权限。
4. **BYOK AI 隐私机制与 5.1.2(i) 合规**：采用自带 API Key 直连或本机模型（内置 `embedded://` / 本机 loopback Ollama），无开发者中转服务器；所有携带用户内容的调用（Agent 对话、后台标题生成、字幕伴看、问 Filmly、元数据补全）统一经 `LlmContentAccess` 门控，按「服务商 + 端点地址」SHA-256 哈希绑定授权，切换服务商或地址（含远程/局域网 Ollama）均需重新确认；连接测试仅用固定探测文本且不授予内容权限。
5. **诊断隐私清单说明**：`PrivacyInfo.xcprivacy` 已声明非关联、非追踪、仅用于应用功能的崩溃数据与性能数据，对应本地 MetricKit 诊断落盘与 Sentry 诊断上报；应用内置默认 Sentry DSN，默认上报匿名崩溃、错误与卡顿摘要，用户可在设置中关闭。
6. **开源许可**：以动态库形式集成 `MobileVLCKit` / `VLCKit`（LGPL v2.1+），应用内「设置 → 开源组件许可」及官网 `/licenses` 均提供完整声明与源码链接。

---

## 四、内购商品 `com.openfilmly.openFilmly.ai_pro` 审核说明与测试清单

### 1. App Store Connect 内购配置核对

| 字段 | 配置值 |
| :--- | :--- |
| **参考名称（Reference Name）** | `Filmly AI Pro` |
| **产品 ID（Product ID）** | `com.openfilmly.openFilmly.ai_pro` |
| **类型（Type）** | **非消耗型项目（Non-Consumable）**（一次性买断，永久有效） |
| **定价（Pricing）** | 以中国区 `¥18.00` 为基准价（自动对应美区 `$2.99`；首发销售范围 174 个国家/地区，暂不含中国大陆） |
| **本地化显示名称（zh-Hans）** | `Filmly AI Pro` |
| **本地化描述（zh-Hans）** | `一次性买断解锁 Filmly Agent、多模型自由切换、库体检安全整理与 AI 字幕伴看。`（46/55） |
| **本地化显示名称（en-US）** | `Filmly AI Pro` |
| **本地化描述（en-US）** | `Unlock Filmly Agent, BYOK AI & subtitle companion.`（50/55；后台描述上限为 55 字符） |
| **审核截图（Review Screenshot）** | 截取付费墙页面（需清晰展示商品名称、价格「¥18 / $2.99」、「立即解锁（一次性买断）」按钮与「恢复购买」按钮） |

### 2. 审核员 / 上架前自测清单（StoreKit 2）

- [ ] **未购买态门控**：在 Release 包（不带 `FILMLY_DEV_UNLOCK`）中首次进入「Filmly Agent」或点击播放器「AI 伴看」，正确展示 `AiProGateView` / `AiProPaywallCard`，价格与 StoreKit 2 返回的本地化价格一致。
- [ ] **隐私与条款入口**：付费墙底部「隐私政策」「使用条款 (EULA)」「技术支持」三个链接均能正常打开对应 HTTPS 页面（HTTP 200）。
- [ ] **沙盒购买流程**：使用 App Store Connect Sandbox Apple ID 完成 `com.openfilmly.openFilmly.ai_pro` 购买，验证状态由 `purchasing` → `unlocked`，重启应用后保持已解锁（含离线启动缓存恢复）。
- [ ] **取消与异常态**：在系统支付弹窗点击「取消」，状态平滑回到 `locked` 且无崩溃或错误红条；断网点击购买给出清晰中文提示与「重试」按钮。
- [ ] **恢复购买（Restore Purchases）**：卸载重装或换同 Apple ID 设备，点击「恢复购买」调用 `AppStore.sync()` 并成功恢复 `Filmly AI Pro` 权益。
- [ ] **与主版本捆绑提审**：首次提审时，务必在 App Store Connect 版本页面的「App 内购买项目和订阅」区块中勾选关联 `com.openfilmly.openFilmly.ai_pro`，随二进制包一同提交审核。

---

## 五、GitHub Actions 自动归档与上传（零 `.p12` 证书，Xcode Cloud Signing）

工作流文件：`.github/workflows/app-store-release.yml`（复用 `native/scripts/ci_app_store.sh`）。

### 1. 原理与优势
- 归档阶段不依赖本机或 CI 的任何 Apple 证书（iOS 使用无签名 Release Archive，macOS 使用 ad-hoc 签名以保留 `macOS-Release.entitlements` 全部 5 项沙盒权限）。
- 导出上传阶段通过 `xcodebuild -exportArchive -allowProvisioningUpdates` 配合 App Store Connect API Key，由 Apple Cloud Signing 自动使用团队云托管分发证书（`Apple Distribution` 与 `3rd Party Mac Developer Installer`）与自动管理的 Provisioning Profile 重签并上传，无需导出、保管或轮换 `.p12` 证书文件。

### 2. 需配置的 GitHub Repository Secrets（仅 3 项）
在 [App Store Connect → 用户和访问 → 集成 → App Store Connect API](https://appstoreconnect.apple.com/access/integrations/api) 生成一个 **团队密钥（Team Key，角色选 `Admin`）**，下载 `AuthKey_XXXXXXXXXX.p8` 后配置到 GitHub 仓库 `Settings -> Secrets and variables -> Actions -> Repository secrets`：

| Secret 名称 | 说明 |
| :--- | :--- |
| `APP_STORE_CONNECT_API_KEY_ID` | 10 位 Key ID（即文件名中的 `XXXXXXXXXX`） |
| `APP_STORE_CONNECT_API_ISSUER_ID` | 页面顶部的 Issuer ID（UUID 格式） |
| `APP_STORE_CONNECT_API_PRIVATE_KEY` | `.p8` 文件内容（支持直接粘贴原文 PEM，或 `base64 -i AuthKey_*.p8 \| tr -d '\n'` 后的单行 Base64） |

可选仓库变量（`Repository variables`）：`APPLE_TEAM_ID`（默认 `JM3HNWA799`）。

### 3. 触发方式
1. **手动触发（推荐）**：在 GitHub → Actions → `App Store Release (iOS & macOS)` → `Run workflow`：
   - `platform`：`all` / `iOS` / `macOS`
   - `destination`：`upload`（直传 App Store Connect）或 `export`（云端签名试跑，不上传，产出 artifact 供核验）
   - `build_number` / `marketing_version`：留空则沿用 `native/project.yml` 当前值
2. **Tag 触发**：推送 `appstore-v*` 标签（如 `git tag appstore-v2.0.2 && git push origin appstore-v2.0.2`）自动并行归档并上传双端。


# Open Filmly Android — Google Play 上架声明草稿

> 适用包名：`com.openfilmly.open_filmly`｜版本：`2.0.0` (`versionCode = 5`)｜`minSdk = 26` / `targetSdk = 35`
> 隐私政策：<https://filmly.doctoroyy.net/privacy>｜使用条款：<https://filmly.doctoroyy.net/terms>｜技术支持：<https://filmly.doctoroyy.net/support>｜开源许可：<https://filmly.doctoroyy.net/licenses>

---

## 1. Google Play Data Safety（数据安全）表单草稿

### 1.1 总览判断

| Play Console 问题 | 推荐填报 | 说明（与当前实现对齐） |
| :--- | :--- | :--- |
| 您的应用是否会收集或共享任何必需的用户数据类型？ | **否（No）**（若按最严格口径计入 Play Billing 交易记录，见下方说明） | Open Filmly 为**本地优先**离线/局域网影音库，不设开发者后端服务器，无账号系统、无广告 SDK、无第三方崩溃/埋点分析 SDK。 |
| 用户在应用中产生的所有数据是否在传输过程中加密？ | **是（Yes）** | 外部公共接口（TMDB、第三方 AI 服务商、Google Play Billing）均通过 HTTPS/TLS 传输。（注：用户主动添加的局域网私有 NAS/SMB/HTTP 片源属于用户自建内网直连。） |
| 是否提供让用户请求删除数据的途径？ | **不适用 / 本地即时删除** | 无开发者云端账号与服务端存储；用户在应用内清除缓存、移除文件源、重置或卸载应用即可彻底删除本地 SQLite 媒体库与 `AndroidSecretStore`（AES-256-GCM Keystore）数据。 |

> **关于「开发者收集 vs. 用户自配直连（BYOK）与 Play Billing」的合规口径备注**：
> 1. **Google Play Billing（`com.android.billingclient:billing-ktx:7.1.1`）**：仅用于一次性买断 Pro 功能，交易与票据由 Google Play 商店处理，Open Filmly 自身不上传或存储用户支付信息。若审核员要求对应用内购买记录申报，可在「财务信息 → 购买记录」勾选「收集：是 / 共享：否 / 用途：应用功能（App functionality）/ 不可选（购买时必需）」。
> 2. **用户自配 AI 服务（BYOK）**：仅在用户解锁 Pro、自行填写 API Key 并在首次使用弹窗（`AndroidAiPrivacyConsent`）点击「同意并继续」后，由客户端直接向用户选定的服务商（OpenAI、Anthropic、Gemini、DeepSeek、OpenRouter、DashScope、Moonshot、智谱、SiliconFlow 或本地 Ollama）发送当前提问及回答所需的片名、简介或当前进度前字幕摘录；Open Filmly 不设中转服务器，不收集也不留存任何对话内容。
> 3. **用户自配 TMDB 元数据刮削**：仅在用户主动填写 TMDB API Key 后，客户端直连 `https://api.themoviedb.org/3`（或用户自填镜像）查询片名与海报元数据，不附带用户个人身份信息。
> 4. **本地密钥与备份隔离**：API Key 与 SMB/WebDAV/Emby 凭据经 `AndroidSecretStore`（Android Keystore AES-256-GCM）加密存储于 `filmly_secure_vault.xml`，并已通过 `backup_rules.xml` 与 `data_extraction_rules.xml` 显式排除在云端备份（`cloud-backup`）和设备迁移（`device-transfer`）之外。

### 1.2 逐项数据类型核对表

| 数据类别 | 收集 | 共享 | 备注 |
| :--- | :---: | :---: | :--- |
| 位置信息（Location） | 否 | 否 | 不申请定位权限，不采集位置 |
| 个人信息（Personal info） | 否 | 否 | 无登录/注册系统 |
| 财务信息（Financial info — 购买记录） | 否* | 否 | 仅通过 Google Play Billing 校验一次性买断权益（*如需保守申报，可仅勾选「购买记录 → 应用功能」） |
| 照片和视频（Photos and videos） | 否 | 否 | 仅在设备本地读取用户选择的视频文件进行播放与片库索引，绝不上传视频文件 |
| 文件和文档（Files and docs） | 否 | 否 | 仅用于用户主动触发的数据库导入/导出（SAF）及外挂字幕加载，全程本地处理 |
| 应用活动 / 崩溃日志 / 设备标识符 | 否 | 否 | 未集成 Firebase Analytics、Crashlytics、广告 ID 或任何第三方遥测 SDK |

---

## 2. `READ_MEDIA_VIDEO` 权限声明与审核说明草稿

### 2.1 Google Play Console 权限声明填报建议

- **声明权限**：`android.permission.READ_MEDIA_VIDEO`（及针对 Android 12 及以下设备的 `android.permission.READ_EXTERNAL_STORAGE`，`maxSdkVersion="32"`）
- **核心功能类别**：媒体播放器与本地个人影音库管理（Media player & personal local video library management）
- **为何系统 Photo Picker 无法完全替代**：
  - Open Filmly 是一款面向个人私有影库的专业本地/局域网视频播放器（支持 Media3 与 LibVLC 双引擎），其核心体验包括对用户长期维护的本地电影/剧集目录进行批量索引、按季/集结构解析、关联同目录外挂字幕文件（`.srt` / `.ass` / `.ssa` / `.vtt`）以及持续记录播放进度与跨集连播。
  - 系统 Photo Picker 面向单次临时选取媒体片段，无法持续访问目录结构、发现同目录外挂字幕或对既有本地影视库执行增量扫描与失效文件清理。

### 2.2 可直接粘贴的英文审核说明（Play Console Justification）

> **Core Functionality Justification (`READ_MEDIA_VIDEO`):**
> Open Filmly is a dedicated local and LAN personal video library manager and dual-engine media player (AndroidX Media3 + LibVLC). Accessing video files on the device is a core feature of the app: users index local movie and TV series collections, parse multi-episode structures, match local external subtitle files (SRT/ASS/VTT), resume playback progress across sessions, and re-scan local video folders to detect newly added or removed titles.
>
> The Android Photo Picker is designed for one-time media selection and does not support persistent local library indexing, folder-level incremental scanning, or companion subtitle file discovery required by a full-featured video library player.
>
> All video files remain strictly on the user's device; Open Filmly never uploads video files to any developer or third-party server.

### 2.3 可直接粘贴的中文审核说明（备用 / 申诉说明）

> **核心功能说明（`READ_MEDIA_VIDEO`）：**
> Open Filmly 是一款专注于个人本地与局域网影视库管理及双引擎播放（AndroidX Media3 + LibVLC）的视频播放器应用。访问设备本地视频文件属于应用的核心功能，用于对用户的本地电影与剧集进行长期片库索引、剧集结构识别、外挂字幕匹配（SRT/ASS/VTT）、断点续播记录以及增量扫描更新。
>
> 系统 Photo Picker 仅适用于单次临时挑选媒体，无法满足本地影视库持久化管理、目录增量扫描与同目录字幕加载等核心播放器需求。所有本地视频文件均仅在设备端本地播放与解析，绝不上传至任何服务器。

### 2.4 上架前工程自查提醒（重要）

- 当前 `SourcesLocalFoldersScreen.kt` 在移动端导入本地视频时使用的是系统 SAF 文件选择器（`ActivityResultContracts.OpenMultipleDocuments()`），`AndroidManifest.xml` 中声明了 `READ_MEDIA_VIDEO` 但未在运行时主动弹窗申请。
- **审核策略建议**：Google Play 对 Android 13+ 的「照片和视频权限政策（Photo and Video Permissions）」审核较严格。若首轮提审时 Google Play 审核团队判定「仅通过 SAF 导入文件即可满足本地播放，无需宽泛的 `READ_MEDIA_VIDEO` 权限」，可采取以下两种方案之一：
  1. **推荐（最快过审）**：从 `AndroidManifest.xml` 移除 `READ_MEDIA_VIDEO`（保留 `OpenMultipleDocuments` / `OpenDocumentTree` SAF 持久化 URI 授权），彻底免除 Photo & Video Permissions 审核；
  2. **保留权限**：若后续需支持自动扫描系统相册/Movies/Download 公共视频目录，则需在应用内补齐运行时权限申请与用途引导弹窗，并录制展示该流程的审核演示视频上传至 Play Console。

---

## 3. 上架前合规与构建核对清单

- [x] `app/build.gradle.kts` 的 `release` 构建已启用 `isMinifyEnabled = true` 与 `isShrinkResources = true`
- [x] `app/proguard-rules.pro` 已补全 Kotlin Serialization、Media3、LibVLC JNI 与 Google Play Billing v7 保留规则
- [x] 敏感凭据存储 `filmly_secure_vault.xml` 已在 `backup_rules.xml` 与 `data_extraction_rules.xml` 中排除云备份与设备迁移
- [x] 设置页与「我的」页已内置隐私政策、使用条款、技术支持链接及 LibVLC (`LGPLv2.1+`) 开源许可声明弹窗
- [x] 第三方云端 AI 服务已接入首次知情同意弹窗（`AndroidAiPrivacyConsent`）
- [ ] 在 Google Play Console 填写 Data Safety 表单并绑定隐私政策网址 `https://filmly.doctoroyy.net/privacy`
- [ ] 上传签名后的 Release AAB（`app/build/outputs/bundle/release/app-release.aab`）至内部测试轨道验证 ProGuard 混淆后 Media3、LibVLC 与 Play Billing 实机运行

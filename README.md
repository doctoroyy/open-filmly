# Open Filmly

[English](README.md) · [简体中文](README.zh-CN.md)

<p align="left">
  <a href="https://apps.apple.com/us/app/open-filmly/id6836397538"><img src="docs/badges/open-filmly-app-icon.png" alt="Open Filmly app icon" height="40" /></a>
  <a href="https://apps.apple.com/us/app/open-filmly/id6836397538"><img src="docs/badges/download-on-the-app-store-en.svg" alt="Download on the App Store" height="40" /></a>
</p>

<p align="left">
  <strong>Official website:</strong> <a href="https://filmly.doctoroyy.net">https://filmly.doctoroyy.net</a> ·
  <strong>App Store:</strong> <a href="https://apps.apple.com/us/app/open-filmly/id6836397538">Open Filmly on the App Store</a> ·
  <strong>Desktop &amp; Android downloads:</strong> <a href="https://github.com/doctoroyy/open-filmly/releases">GitHub Releases</a>
</p>

Open Filmly is a local-first, self-hosted, open-source **AI-native personal media OS**. It connects your private media files across local storage, SMB, WebDAV, Emby, and Jellyfin with TMDB metadata, persistent viewing memory, native hardware-accelerated playback, and an integrated **Filmly Agent**.

> **Open Filmly: a private, AI-native personal media OS across Apple, Android, and Windows desktop.**

### Desktop (macOS)

![Open Filmly macOS home](docs/screenshots/home.png)

![Open Filmly macOS TV detail](docs/screenshots/tv-detail.png)

### Mobile (iOS)

<p align="center">
  <img src="docs/screenshots/ios-home.png" alt="Open Filmly iOS home" width="30%" />
  <img src="docs/screenshots/ios-tv-detail.png" alt="Open Filmly iOS TV detail" width="30%" />
  <img src="docs/screenshots/ios-agent.png" alt="Open Filmly iOS Filmly Agent" width="30%" />
</p>

## Architecture & Native Platform Apps

Open Filmly is built completely with **pure native platform stacks** and shared platform-agnostic cores:

| Platform | Implementation | Directory | Highlights |
| --- | --- | --- | --- |
| **iOS & macOS** | Pure Native **SwiftUI** (`OpenFilmlyCore` + `OpenFilmlyApp`) | [`native/`](native/) | Liquid Glass & warm-linen / deep-cinema dual themes, VLCKit / MobileVLCKit playback, SMB2 streaming, legacy SQLite auto-migration, App Store & TestFlight ready |
| **Android** | Pure Native **Kotlin + Jetpack Compose** | [`native-android/app/`](native-android/app/) | Material / Filmly design system parity, ExoPlayer with automatic LibVLC fallback, SMB2 / WebDAV / Emby playback |
| **Windows Desktop** | **Kotlin Compose Multiplatform + LibVLC** | [`native-android/desktop/`](native-android/desktop/) | Shared Kotlin core (`native-android/core/`), JNA LGPL LibVLC video rendering, Portable ZIP / MSI / MSIX packaging |

## Key Capabilities

### Media Library & Discovery
- **Shelves & Smart Classification**: Dedicated shelves for Continue Watching, Favorites, Movies, TV Shows, Anime, Variety, Concerts, and Documentaries.
- **TV Season & Episode Experience**: Season-tabbed detail view with 16:9 episode still cards, batch season metadata caching (30-day TTL), multi-level still-to-backdrop fallback, and episode detail sheets.
- **TMDB Metadata & Cast**: Persistent 30-day cached cast row (`相关演员`), smart same-genre recommendations (`相关推荐`), optional custom TMDB API & image mirror URLs, and native `NSURLSession` networking on Apple platforms (honoring system Wi-Fi HTTP/SOCKS proxies).
- **Multi-Source Management**: Local folders, SMB/SMB2 shares, WebDAV, Emby, and Jellyfin with distinct source management and cross-device SQLite import/export.

### Filmly Agent (v2)
Inspired by **pi agent** and **opencode**, Filmly Agent consolidates all AI capabilities into one clean, distraction-free workspace:
- **Unified ReAct Loop & `AgentEvent` Protocol**: Streams `thinking`, `tool_call_start`, `tool_call_result`, `plan_proposal`, `text_delta`, and `turn_complete` across both online multi-provider LLMs and the offline local rule engine.
- **Orthogonal Media Toolset**: Read-only tools (`search_library`, `get_media_detail`, `library_overview`, `get_watch_memory`, `recommend_media`, `search_dialogue`, `list_collections`) auto-run with compact collapsible traces and inline clickable poster strips.
- **Human-in-the-Loop Action Plans**: File-mutating or metadata-writing actions (`propose_naming_plan`, `propose_fix_metadata`, `propose_smart_collection`) always emit a previewable Action Plan card requiring explicit approval before execution.
- **Slash Commands**: Built-in `/find`, `/audit`, `/recommend`, `/rename`, `/memory`, and `/clear` autocomplete menu in the composer.
- **Spoiler-Safe AI Companion**: Contextual playback Q&A grounded in the viewer's current playback timestamp.

### Native Playback
- Hardware-accelerated playback via **VLCKit / MobileVLCKit** (iOS/macOS), **ExoPlayer → LibVLC** (Android), and **LibVLC** (Windows Desktop).
- Audio & subtitle track switching, external subtitles, bundled CJK subtitle font (`Noto Sans CJK SC`) eliminating iOS tofu/mojibake, speed control, next/previous episode, and autoplay.
- Mobile gesture system (triple-zone double-tap, horizontal seek, left-edge brightness, right-edge volume, screen lock) and landscape frosted control drawer.

## Development

### Native Apple (iOS & macOS)

```bash
./native/scripts/fetch_vlckit.sh
cd native
xcodegen generate
open OpenFilmly.xcodeproj

# Run Swift Core unit tests
swift test --package-path native
```

### Native Android

```bash
cd native-android
./gradlew :core:test :app:testDebugUnitTest :app:assembleDebug
```

### Windows Desktop

```bash
cd native-android
./gradlew :core:test :desktop:test :desktop:run
```

---

Open Filmly is not trying to be another Plex, Jellyfin, or media player. It is building an AI-native personal media OS: a private layer of understanding, memory, and agency across the media you own.

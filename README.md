# Open Filmly

[English](README.md) · [简体中文](README.zh-CN.md)

Open Filmly is a local-first, self-hosted, open-source **AI-native personal media OS**. It connects your private media files across local storage, SMB, WebDAV, Emby, and Jellyfin with TMDB metadata, persistent viewing memory, native hardware-accelerated playback, and an integrated **Filmly Agent**.

> **Open Filmly 1.0: a private, AI-native personal media OS across Apple, Android, and desktop.**

### Desktop (macOS)

![Open Filmly macOS home](docs/screenshots/home.png)

![Open Filmly macOS TV detail](docs/screenshots/tv-detail.png)

### Mobile (iOS)

<p align="center">
  <img src="docs/screenshots/ios-home.png" alt="Open Filmly iOS home" width="30%" />
  <img src="docs/screenshots/ios-tv-detail.png" alt="Open Filmly iOS TV detail" width="30%" />
  <img src="docs/screenshots/ios-agent.png" alt="Open Filmly iOS Filmly Agent" width="30%" />
</p>

## Architecture & Platform Apps

Open Filmly now ships both **pure native platform apps** and a **cross-platform Flutter app**:

| Platform | Implementation | Directory | Highlights |
| --- | --- | --- | --- |
| **iOS & macOS** | Pure Native **SwiftUI** | [`native/`](native/) | Native Liquid Glass & warm-linen / deep-cinema dual theme, VLCKit / MobileVLCKit playback, SMB2 streaming, legacy Flutter SQLite auto-migration, App Store & TestFlight ready |
| **Android** | Pure Native **Kotlin + Jetpack Compose** | [`native-android/`](native-android/) | Material / Filmly design system parity, ExoPlayer with automatic LibVLC fallback, SMB2 / WebDAV / Emby playback |
| **Windows & Cross-platform** | **Flutter** | [`lib/`](lib/) | Shared reference implementation, Windows desktop libVLC playback, full Dart/Flutter test suite |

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
- Hardware-accelerated playback via **VLCKit / MobileVLCKit** (iOS/macOS) and **ExoPlayer → LibVLC** (Android) / **libVLC** (Windows).
- Audio & subtitle track switching, external subtitles, bundled CJK subtitle font (`Noto Sans CJK SC`) eliminating iOS tofu/mojibake, speed control, next/previous episode, and autoplay.
- Mobile gesture system (triple-zone double-tap, horizontal seek, left-edge brightness, right-edge volume, screen lock) and landscape frosted control drawer.

## Development

### Native Apple (iOS & macOS)

```bash
cd native
xcodegen generate
open OpenFilmly.xcodeproj
```

### Native Android

```bash
cd native-android
./gradlew assembleDebug testDebugUnitTest
```

### Flutter (Cross-platform / Windows)

```bash
flutter pub get
flutter run -d macos      # or windows / ios / android
flutter analyze lib test
flutter test $(find test -name '*_test.dart' ! -name 'integration_smb_real_test.dart' | sort)
```

---

Open Filmly is not trying to be another Plex, Jellyfin, or media player. It is building an AI-native personal media OS: a private layer of understanding, memory, and agency across the media you own.

# Technical Plan: A Practical Media Agent

**Status:** Active implementation  
**Date:** 2026-07-25  
**Product rule:** The Agent must change a verifiable media outcome, or make the
next useful action one click away. A chat response alone is not a completed
job.

## 1. Product position

Open Filmly should not compete as another general media chatbot. Its practical
role is a local-first **library doctor and playback operator**:

```text
observe the real library
  → identify a concrete problem or destination
  → show evidence and affected items
  → navigate immediately, or propose a reviewable repair
  → execute only after confirmation
  → verify the outcome
```

The strongest recurring jobs found across Jellyfin/Plex/Emby documentation and
issue trackers, verified Linux.do discussions, and mature media automation
projects are:

1. Why was this title matched incorrectly?
2. Which episodes, subtitles, posters, or metadata are missing?
3. Are these files duplicates or different-quality versions?
4. Why will this file or subtitle not play correctly?
5. What was I watching, and can I continue immediately?
6. Can this batch be repaired safely without losing files or data?

Dialogue and visual scene search remain differentiating capabilities, but they
do not replace these day-to-day library jobs.

NodeSeek was included in the research target, but no independently verifiable
thread evidence was available during this pass. It is not used to support the
priorities below.

## 2. Interaction contract

### Read actions

Read actions run immediately and must return grounded records:

- media search;
- continue watching;
- recently added;
- metadata health;
- missing subtitles;
- duplicate and low-quality candidates;
- intelligence/index status;
- dialogue and scene matches.

Every record is rendered as an action row below the answer:

```text
title
evidence / issue / timestamp
                                      View or Play 31:08
```

The visible answer summarises the result. It does not duplicate a long list in
prose.

### Write actions

Any operation that changes metadata, subtitles, collections, paths, or files
uses:

```text
request
  → plan
  → affected-item preview
  → explicit confirmation
  → execute
  → result receipt
  → verify
  → undo when technically possible
```

Delete, move, and rename stay disabled until recoverable file operations and a
tested rollback journal exist.

## 3. Durable result model

Conversation messages persist a compact `resultsJson` list in the independent
Intelligence database. Each result stores only:

- action: `openMedia` or `playAt`;
- stable core-library `mediaId`;
- display title and evidence text;
- optional start/end timestamp.

It must not store playback URLs, HTTP headers, credentials, local tool payloads,
or hidden prompts. On click, Open Filmly resolves the current media record and
playback source again. This keeps old conversations usable after a WebDAV URL,
SMB mount, or access token changes.

## 4. Tool architecture

```text
LLM or local intent router
          │
          ▼
Agent tool allowlist
          │
          ├── grounded read payload
          │       └── result mapper → durable action rows
          │
          └── mutation request
                  └── MediaAgentPlan → confirm → execute → verify
```

The local intent router must cover common jobs without a cloud Provider. The
Provider improves language understanding and follow-up reasoning; it is not a
requirement for library statistics, health checks, navigation, or safe plans.

## 5. Implementation phases

### P0-A — Results become actions

- [x] Persist privacy-safe result items on conversation messages.
- [x] Render media and timestamp rows in conversation history.
- [x] Re-resolve playback sources before playing.
- [x] Add local/Provider tools for continue watching and recently added.
- [x] Preserve result rows across application restart.
- [x] Strip media IDs, paths, URLs, headers, tokens, hashes, and artifacts
  before a local tool response is returned to a cloud Provider.
- [x] Attribute local planning/runtime failures to the local operation instead
  of falsely reporting that the configured Provider is unavailable; raw
  exception text is not persisted in the conversation.
- [x] Add result-set expansion when more than 12 records match.
- [x] Add per-result retry/error state when a media source is offline.

### P0-B — Library Doctor

The read-only `inspect_library_health` orchestration tool now combines:

- [x] metadata identity and coverage;
- [x] local subtitle-sidecar coverage;
- [x] exact duplicate hashes;
- [x] probable duplicate metadata IDs;
- [x] low-resolution filename candidates;
- [x] inaccessible local paths and explicitly unavailable remote checks;
- [x] intelligence/index coverage.

The output must distinguish:

- [x] **confirmed issue** — direct evidence, such as the same content hash;
- [x] **candidate** — heuristic evidence requiring review;
- [x] **unavailable check** — source offline or probe data absent.

Acceptance is complete: asking “检查一下我的媒体库” returns summary counts
plus clickable affected titles without a Provider and without modifying data.
The live macOS gate ran against 2,277 real records.

The first live pass exposed an important classification problem: ordinary
course videos were being counted as broken movie metadata. The current rule
therefore reports three separate populations:

- matched film/TV identities whose known metadata is incomplete;
- likely film/TV records with a plausible year but no metadata identity;
- unclassified ordinary video, which is reported but is not counted as a
  metadata fault.

Likewise, a missing sidecar is only a candidate because an embedded subtitle
may still exist, and a filename containing `720p` remains a candidate until
`ffprobe` verifies the actual stream.

### P0-C — Safe repair plans

Current plan lifecycle:

- [x] read-only duplicate and quality checks return findings immediately; they
  no longer ask for confirmation to execute a no-op report;
- [x] subtitle plans contain only currently accessible local videos that lack
  a preferred-language searchable text track after sidecar and embedded-track
  checks;
- [x] new plan previews persist stable media IDs and evidence, not source
  paths;
- [x] execution re-checks media existence, source availability, and current
  subtitle coverage before doing work;
- [x] execution stores a verified receipt with planned, eligible, processed,
  already-satisfied, unavailable, failed, and artifact counts;
- [x] smart collections are read back after creation and are the only current
  operation advertised as undoable;
- [x] subtitle generation no longer offers a misleading Undo action, because
  deleting output files alone would leave transcript/index state behind;
- [x] AI index repair plans include only missing or incomplete local indexes,
  process at most 50 items per batch, re-check every target before work, and
  verify transcript, scene, and embedding state afterward;
- [x] metadata re-match requires an explicit title, accepts only an
  unambiguous TMDB candidate, previews the old and proposed identities, stops
  when metadata changed after preview, and verifies the persisted TMDB id;
- [x] planned or confirmed work can be cancelled explicitly; cancellation
  persists a receipt, performs no operation, and blocks later execution.

Each plan stores a stable input snapshot. Before execution, targets are
re-checked against the current core library. After execution, the affected
subsystem is read back and the UI shows the persisted receipt. A partial
outcome is separate from both success and failure.

### P1 — Playback diagnosis

The `ffprobe`-backed technical profile is now cached in the independent
Intelligence database:

- [x] container, video/audio codecs, width/height, HDR and bit depth;
- [x] codec profile/level, bitrate, frame rate, color primaries and color
  space;
- [x] audio/subtitle languages and subtitle formats;
- [x] MKV attachment metadata and an explicit embedded-font count;
- [x] duration, source identity, and probe timestamp;
- [x] Finder-launched macOS apps search common Homebrew ffprobe locations;
- [x] Agent title-specific technical inspection returns clickable, grounded
  records without requiring a cloud Provider;
- [x] Library Doctor replaces filename guesses with cached stream evidence and
  distinguishes sidecar-free files that do or do not contain embedded tracks;
- [x] playback advisories distinguish HDR output-chain risk, high decode load,
  surround/downmix risk, ASS/SSA font dependencies, PGS/VobSub OCR needs,
  incomplete language tags, and missing preferred-language evidence;
- [x] symptom-aware replies cover stutter, washed-out HDR, missing audio, and
  subtitle-rendering problems without claiming that a VLC-decodable file is
  categorically unsupported.

Open Filmly uses VLC/VLCKit rather than a server-side transcoder, so diagnostics
do not copy Plex/Jellyfin's binary "direct play vs transcode" model. They report
the media fact separately from the device-dependent outcome. For example, a
4K Main 10 file can be marked as a high-load candidate while still remaining
playable through software decoding.

Probing is queued and throttled. A failed probe never blocks library scanning
or playback. Intelligence schema v7 adds the richer probe columns
additively. Existing v6 rows remain intact with `probeVersion = 1` and are
re-probed on demand before font-attachment claims are made.

### P1 — Searchable subtitle readiness

Playback subtitle coverage and Media Intelligence readiness are now separate
facts:

- [x] tagged SRT/VTT/ASS/SSA tracks in the preferred language are ready for
  playback, full-text search, translation, and timeline indexing;
- [x] untagged text subtitles remain searchable but are reported as
  language-unverified instead of being assumed to be Chinese;
- [x] forced-only text tracks are reported separately and do not satisfy full
  dialogue/search coverage; they remain available for playback while the plan
  proposes a complete text subtitle;
- [x] PGS/VobSub and other image subtitles are reported as playable but not
  searchable until OCR runs;
- [x] a missing preferred-language text subtitle is confirmed only after a
  complete v2 ffprobe profile and same-directory sidecar check;
- [x] absent or stale technical profiles are reported as unavailable, not as
  confirmed missing subtitles;
- [x] title-scoped checks avoid an expensive full-library probe and never
  modify subtitle files.
- [x] generation requests are routed to the write-plan lifecycle rather than
  being mistaken for a read-only subtitle inspection;
- [x] PGS/VobSub-only and confirmed-missing records enter a reviewable text
  subtitle plan instead of being treated as satisfied by any embedded track;
- [x] plan scope can match the displayed title or the original source filename,
  so an English release name such as `WALL-E` can target a library item whose
  displayed title is Chinese;
- [x] execution re-probes each confirmed target and skips it when a
  preferred-language searchable text subtitle appeared after preview;
- [x] generated artifacts go to the application cache and are verified before
  the receipt is marked successful; original media files are not rewritten.

The real macOS library check for *The Shawshank Redemption* found one cached
technical profile with nine embedded subtitle tracks and correctly classified
the Chinese text subtitle as search-ready. No cloud Provider, OCR, subtitle
generation, or file write was used.

A second real-library pass used the English source alias `WALL-E`. It matched
three mounted local files displayed as *机器人总动员*: one main feature with
Chinese PGS tracks and two related shorts without searchable text tracks. The
Agent produced a three-item reviewable `zh-CN` subtitle plan. The plan was
confirmed only to validate the explicit second execution gate, then cancelled
through the Agent UI. It was not executed, no AI job was queued, and no media
or subtitle file changed.

### P1 — Better duplicate reasoning

Duplicate findings now classify separately:

- [x] exact duplicate: same content hash;
- [x] same edition, different encoding: same metadata identity and duration;
- [x] alternate edition: same title identity but materially different runtime;
- [x] episodic duplicate: same show/season/episode identity parsed from names;
- [x] source alias: the same library root imported through SMB and a mounted
  local volume;
- [x] scraper mismatch: a numbered episode or conflicting sequel part inherited
  an unrelated TMDB identity;
- [x] related extra: a short, bonus, or featurette inherited the parent movie
  identity;
- [x] conversation results collapse every duplicate group into one row and
  show the number of related files instead of repeating the same title;
- [x] every classified group includes a safe next action, and scraper/extra
  diagnoses are explicitly blocked from deletion plans.

The real-library deep pass changed the outcome materially: seven apparent
duplicate groups were split into four scraper mismatches, one confirmed
SMB/mounted-volume double entry, one extras/shorts inheritance problem, and one
group that still needs source access or technical profiles. Six of seven groups
were therefore explained without pretending that a TMDB-id collision proves
two files are duplicates.

The first release reports only. File deletion remains unavailable.

### P2 — Naming and intake dry-run

Research now puts naming/matching immediately behind subtitles. The safe first
release is diagnostic and review-only:

- [x] compare movie folders/files with `Title (Year)` and episode files with
  `Show - SxxEyy`, while preserving release/quality information as evidence;
- [x] group each video with its subtitle, NFO, artwork, and checksum sidecars
  so a future rename never breaks their association;
- [x] show current name → proposed name, rule ID, confidence, collision risk,
  and the metadata identity used to make the proposal;
- [x] let users exclude individual rows before confirmation;
- [x] bind the plan to a current-state fingerprint and require re-observation
  when any source name, size, or modification time changes;
- [x] add a per-item execution journal and staged rename/rollback algorithm
  before enabling any write.

The first release exposes:

1. `inspect_naming_issues` — immediate read-only tool check.
2. `MediaAgentOperation.namingDryRun` — reviewable plan with per-row exclude,
   fingerprint re-observation on confirm, and a staged journal on execute.

Weak identity always blocks a proposal instead of inventing a filename.
Execute still sets `writeEnabled: false` and never renames files; the journal
records `wouldRename` / `stale` / `blocked` stages only. Real rename remains
off until mounted-volume collision handling and rollback tests land.

Until the journal, collision handling, mounted-volume behavior, and rollback
tests exist, rename/move remains a dry-run only. A wrong scrape identity must
block a naming plan rather than propagate the wrong title into filenames.

### P2 — Connectors

Prefer adapters over rebuilding mature ecosystems:

- Jellyfin/Emby/Plex status and refresh;
- Bazarr/Subgen subtitle tasks;
- Seerr/MoviePilot request handoff;
- Tdarr/FileFlows technical processing.

Every connector has a narrow allowlist and displays the external side effect
before confirmation.

## 6. Four-to-eight-week delivery

| Week | Deliverable |
| --- | --- |
| 1 | Durable action rows, continue watching, recently added, regression tests |
| 2 | Library Doctor aggregator, severity/evidence model, actionable report UI |
| 3 | Subtitle/index/metadata repair plans with preflight and post-run verify |
| 4 | Real macOS library smoke test, offline-source handling, release build |
| 5–6 | ffprobe profile and playback diagnosis |
| 7–8 | duplicate classification and one external connector |

## 7. Safety invariants

1. Core media IDs and the core database schema are not changed by Agent work.
2. Read tools never write files, metadata, or playback progress.
3. Stable IDs and timestamps may be persisted; credentials and temporary URLs
   may not.
4. The model cannot directly invoke shell commands or arbitrary filesystem
   paths.
5. A write tool cannot bypass preview and confirmation.
6. File deletion is unavailable; future deletion must use quarantine/trash and
   a second confirmation.
7. A successful tool call is not enough: write operations need a verification
   result from the affected subsystem.

## 8. Verification

Required automated coverage:

- schema v4 → v7 preserves all existing conversation rows and creates the
  technical-profile cache independently of the core media database;
- result JSON round-trip and malformed-data tolerance;
- local intent routing for continue watching and Library Doctor;
- conversation reload restores the same actions;
- a timestamp result resolves the current source rather than a stored URL;
- Provider absence leaves all local tools operational;
- all write plans reject execution before confirmation;
- no Agent failure affects scanning, playback, or core progress.

Required real macOS acceptance:

1. [x] Use the existing non-mocked media database.
2. [x] Ask for unfinished media and play one at its saved position.
3. [x] Run Library Doctor and open one real affected title.
4. [x] Create, review, execute, verify, and undo one non-destructive plan.
5. [x] Restart the app and prove that messages, results, and plan state remain.
6. [x] Capture screenshots without exposing credentials or API keys.

The 2026-07-25 macOS pass used the existing 2,277-record library. It verified
Spotlight search and Enter-to-open against a real title, read a real local MKV
as 1920×1080 HEVC with five audio tracks and nine embedded subtitle tracks,
collapsed 15 duplicate-member findings into seven reviewable groups, diagnosed
six groups by root cause, and created a one-item metadata re-match preview
without executing it. Static analysis passed and the full suite finished with
242 passing tests and seven explicitly skipped environment-gated tests before
the additional duplicate-root-cause and playback-diagnosis coverage was added.
The same real MKV was then re-probed through schema v7 as HEVC Main 10 level
120, 23.976 fps, about 11.1 Mbps, with five audio tracks, nine subtitle tracks,
and no embedded font attachment. A stutter question correctly avoided blaming
the 1080p encode and instead recommended comparing local and network playback.
The same profile then passed a preferred-language text-subtitle readiness
check. A PGS-only real title subsequently produced a scoped, reviewable
three-item text-subtitle plan without executing it. A separate temporary
`1999` smart collection was previewed against five real titles, explicitly
confirmed, created, verified, and undone through the macOS UI. The collection
row was absent afterward, its run receipt was `undone`, and the core database
still contained 2,277 media rows and 843 episode rows. Static analysis is
clean, and the current full suite finishes with 263 passing tests and seven
explicitly skipped environment-gated tests.

## 9. Research references

- [Jellyfin MCP practical media tools](https://github.com/mudler/MCPs)
- [MoviePilot](https://github.com/jxxghp/MoviePilot)
- [Bazarr](https://www.bazarr.media/)
- [Subgen](https://github.com/McCloudS/subgen)
- [Maintainerr rules](https://docs.maintainerr.info/2.19.0/Rules/)
- [Tdarr library analytics and processing](https://github.com/HaveAGitGat/Tdarr)
- [Kometa collections and metadata automation](https://github.com/Kometa-Team/Kometa)
- [Linux.do: large-library scanning resource pressure](https://linux.do/t/topic/430759)
- [Linux.do: local bilingual subtitles](https://linux.do/t/topic/181311)
- [Linux.do: SubForge subtitle pipeline](https://linux.do/t/topic/2279238)
- [Linux.do: scrape and naming reliability discussion](https://linux.do/t/topic/251024)
- [Linux.do: rename video/subtitle/NFO files as one batch](https://linux.do/t/topic/1352361)
- [Linux.do: automatic scrape fails while manual lookup succeeds](https://linux.do/t/topic/1534369)
- [Scenelet local video scene search](https://scenelet.monosma.com/)
- [Edit Mind local-first video knowledge base](https://github.com/IliasHad/edit-mind)
- [Media Server MCP for Radarr/Sonarr actions](https://github.com/wyattjoh/media-server-mcp)
- [FFmpeg ffprobe documentation](https://ffmpeg.org/ffprobe.html)
- [Jellyfin codec and subtitle support model](https://jellyfin.org/docs/general/clients/codec-support/)
- [Apple HDR playback guidance](https://support.apple.com/en-us/102205)
- [Android Media3 supported formats](https://developer.android.com/media/media3/exoplayer/supported-formats)
- [Infuse formats and Apple playback positioning](https://firecore.com/infuse)

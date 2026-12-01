# Media Agent competitor brief

**Purpose:** Ground Open Filmly’s Media Agent in jobs users already want from the self-host media ecosystem (GitHub + Chinese forums), not generic chatbot UX.

**Sources:** Public project repositories and documentation (SuggestArr,
Maintainerr, Janitorr, Jellyfin MCP, Bazarr, Tdarr, Kometa, Subgen) plus
independently accessible Linux.do threads. NodeSeek was a research target, but
no citable thread evidence could be independently verified in this pass, so it
is not used to support product claims below.

## 2026-07-25 research update

An independent Grok research pass and a separate source-by-source review
converged on the same conclusion:

> The useful product is a library doctor and playback operator with a safe
> action loop. A generic media chat surface is not the product.

Recurring evidence:

| Signal | What it means for Filmly |
| --- | --- |
| [Jellyfin naming/scraping reliability discussion](https://linux.do/t/topic/251024) | Matching evidence and manual correction matter more than fluent prose. |
| [NAS rename pipeline for Infuse/VidHub/Jellyfin](https://linux.do/t/topic/1352361) | A useful rename plan must keep video, subtitle, and NFO names associated and show the entire batch before any file change. |
| [2026 Jellyfin automatic scraping failure](https://linux.do/t/topic/1534369) | “Manual search finds it, automatic matching does not” is still a current failure mode; the Agent should separate naming, network/provider, and identity causes. |
| [40k-video scan resource pressure](https://linux.do/t/topic/430759) | Diagnosis/index work needs throttling, checkpoints, and visible task state. |
| [Local bilingual subtitle demand](https://linux.do/t/topic/181311) and [SubForge](https://linux.do/t/topic/2279238) | Subtitle coverage, quality scoring, and selective retry are practical jobs. |
| [Subgen](https://github.com/McCloudS/subgen) | Queueing, audio-language policy, offset handling, and cleanup are the useful ASR details. |
| [Jellyfin MCP](https://github.com/mudler/MCPs) | Search, next-up/latest, playback, favorite, and played-state actions are more useful than open-ended chat. |
| [Media Server MCP](https://github.com/wyattjoh/media-server-mcp) | Current “media agents” mostly expose Radarr/Sonarr request tools; local file evidence, repair receipts, and playback-aware verification remain open space. |
| [Maintainerr](https://docs.maintainerr.info/rules/) (current rules docs; cited at 2.19.0), [Tdarr](https://github.com/HaveAGitGat/Tdarr), and [Kometa](https://github.com/Kometa-Team/Kometa) | Rules, health evidence, collections, and processing already have mature precedents; Filmly should orchestrate safely rather than reimplement everything. |
| [Scenelet](https://scenelet.monosma.com/) and [Edit Mind](https://github.com/IliasHad/edit-mind) | Local semantic scene search is feasible and differentiating, but it is not the first operational need. |

Revised priority:

1. grounded result rows with one-click navigation/playback;
2. unified read-only Library Doctor;
3. preview/confirm/cancel-or-execute/verify repair plans;
4. playback and subtitle diagnosis;
5. external connectors;
6. deeper multimodal search after the operational loop is reliable.

The implementation sequence is maintained in
[`plan-practical-media-agent.md`](plan-practical-media-agent.md).

---

## Peer matrix

| Peer / source class | Defining media-agent jobs | How it runs | What it is not |
| --- | --- | --- | --- |
| **SuggestArr** ([GitHub](https://github.com/giuseppe99barchetta/SuggestArr)) | Watch history → similar titles → request downloads (Seerr/Overseerr); optional LLM ranking | Server-side automation against Plex/Jellyfin/Emby APIs | Local-file hygiene; dialogue search; safe confirm for destructive ops |
| **Maintainerr / Janitorr** | Library maintenance rules: age, watch state, disk pressure → tag/delete schedules | Rule engines on server libraries + *arr stack | In-player NL Q&A; private local-first agent without a media *server* |
| **Jellyfin MCP / multi-agent routers** (e.g. LobeHub Jellyfin MCP writeups) | NL “play / find 1999 movies / server status” routed to specialist agents | MCP tools over Jellyfin HTTP API | Understands *inside* files (dialogue timeline) only if server plugins exist |
| **Chinese NAS automation discussions** ([scrape/naming](https://linux.do/t/topic/251024), [large-library scans](https://linux.do/t/topic/430759)) | Rename and scrape reliability, large-library resource pressure, refresh pipelines | Self-host media centers and scripts | A local client Agent with grounded evidence, checkpoints, and reviewable changes |
| **Community subtitle pipelines** ([local bilingual subtitles](https://linux.do/t/topic/181311), [SubForge](https://linux.do/t/topic/2279238)) | Subtitle generation/acquisition, translation, quality review, retry | Local tools and scripted pipelines | Durable plan/receipt UI connected to playback and semantic search |

---

## Jobs users actually ask for (synthesized)

This is a qualitative ranking by recurrence, pain, and safe automation value;
it is not presented as a statistically sampled survey.

1. **Subtitle gap closure** — detect missing or incomplete tracks, download or
   generate a sidecar, align it, and verify it in playback.
2. **Naming dry-run** — turn dirty release names and directory layouts into a
   Jellyfin/Infuse-friendly proposal while keeping video, subtitle, and NFO
   names associated.
3. **Metadata identity repair** — explain why automatic matching failed, show
   candidates and confidence, then apply only the chosen identity.
4. **Episode intake organisation** — season folders, `SxxEyy`, related
   sidecars, and refresh handoff.
5. **Duplicate reasoning** — distinguish exact copies, source aliases,
   alternate editions, extras, and scraper mistakes before suggesting action.
6. **Subtitle quality audit** — distinguish full text, forced-only, image-only,
   wrong-language, and untagged tracks. A forced track is not complete
   dialogue coverage.
7. **Unwatched/storage candidates** — produce a review list and grace period;
   never delete silently.
8. **Technical health** — damaged media, incompatible tracks, HDR/audio/subtitle
   playback risks, and unusually large files.
9. **Smart collection drafts** — theme, year, genre, duration, and watch-state
   rules that remain editable and undoable.
10. **Transcoding** — useful, but better delegated to Tdarr/FileFlows; Filmly
    should diagnose and hand off rather than become a distributed encoder.

---

## Open Filmly gaps to own (product differentiation)

| Job | Peers | Open Filmly Media Agent should own |
| --- | --- | --- |
| Dialogue/scene search in *local* files | Rare without plugins | Index sidecars + FTS/semantic; honest empty when unindexed |
| Safe plan lifecycle on client library | Server tools often auto-act | Preview → confirm → execute → undo; never silent delete/move |
| Durable conversation + plan cards | Chatbots forget; *arr UIs are dashboards | Intelligence DB conversations with linked plan ids |
| Offline-first tool answers | Many need always-on server + LLM key | Local rule engine for common Chinese/English library tasks without Gemini |
| Personal media OS (player + library + agent in one app) | Split across Jellyfin + Seerr + Maintainerr + scripts | Single app, local DB, agent next to playback |

**Non-goals (do not copy blindly):** unsupervised Arr download bots, multi-user server admin, silent disk cleanup.

---

## Tool allowlist implied by research

Must stay grounded on real library data:

- `get_library_stats`, `inspect_metadata_health`, `inspect_media_issues` (duplicates / lowQuality / **missingSubtitles**)
- `search_media`, `search_dialogue_scenes` (when indexed)
- `get_intelligence_status` (diagnostic)
- Plan-generating: smart collections, batch subtitles, unwatched/duplicate/low-quality **reports**

---

## Implementation priority from this brief

1. Complete missing issue inspections and richer stats/health samples.  
2. Offline NL → tool/plan path so the agent is useful without a cloud key.  
3. Intelligence status + dialogue search diagnostics.  
4. Keep durability + plan safety tests as the quality bar for “真正实用”.

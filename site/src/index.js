var __defProp = Object.defineProperty;
var __name = (target, value) => __defProp(target, "name", { value, configurable: true });

// src/index.js
var PAGES = {
  "/": {
    titleZh: "Open Filmly \u2014 \u4E2A\u4EBA\u672C\u5730\u4E0E NAS \u5F71\u9662",
    titleEn: "Open Filmly \u2014 Personal Local & NAS Cinema",
    badge: "OPEN FILMLY",
    h1Zh: "\u5B89\u9759\u7EAF\u7CB9\u7684\u4E2A\u4EBA\u5F71\u9662",
    h1En: "Your Quiet Personal Cinema",
    leadZh: "\u9762\u5411 iOS\u3001macOS\u3001Android \u4E0E Windows \u7684\u672C\u5730\u4F18\u5148\u591A\u7AEF\u5A92\u4F53\u4E2D\u5FC3\uFF0C\u539F\u751F\u76F4\u8FDE\u672C\u5730\u76EE\u5F55\u3001SMB/NAS\u3001WebDAV\u3001Emby \u4E0E Jellyfin\u3002",
    leadEn: "A local-first cinema player across iOS, macOS, Android, and Windows with direct SMB/NAS, WebDAV, Emby, Jellyfin, and local folder playback.",
    bodyHtml: `
      <section class="showcase" aria-label="海报墙示例">
        <div class="hero">
          <img class="hero-bg" src="/posters/hero-dune2-backdrop.jpg" width="1280" height="720" alt="沙丘 2 剧照" />
          <div class="hero-text">
            <div class="hero-kicker">海报墙 · Poster Wall</div>
            <div class="hero-title">沙丘 2</div>
            <div class="hero-sub">自动匹配 TMDB 海报、剧照、评分与剧集信息</div>
          </div>
        </div>
        <div class="poster-row">
        <figure class="poster">
          <img src="/posters/movie-693134-poster.jpg" width="500" height="750" loading="lazy" alt="沙丘 2 海报" />
          <figcaption><span class="poster-title">沙丘 2</span><span class="poster-meta">2024 · 电影 · ★ 8.1</span></figcaption>
        </figure>
        <figure class="poster">
          <img src="/posters/movie-872585-poster.jpg" width="500" height="750" loading="lazy" alt="奥本海默 海报" />
          <figcaption><span class="poster-title">奥本海默</span><span class="poster-meta">2023 · 电影 · ★ 8.0</span></figcaption>
        </figure>
        <figure class="poster">
          <img src="/posters/tv-95396-poster.jpg" width="500" height="750" loading="lazy" alt="人生切割术 海报" />
          <figcaption><span class="poster-title">人生切割术</span><span class="poster-meta">2022 · 剧集 · ★ 8.4</span></figcaption>
        </figure>
        <figure class="poster">
          <img src="/posters/tv-209867-poster.jpg" width="500" height="750" loading="lazy" alt="葬送的芙莉莲 海报" />
          <figcaption><span class="poster-title">葬送的芙莉莲</span><span class="poster-meta">2023 · 剧集 · ★ 8.8</span></figcaption>
        </figure>
        <figure class="poster">
          <img src="/posters/tv-116156-poster.jpg" width="500" height="750" loading="lazy" alt="地球脉动 3 海报" />
          <figcaption><span class="poster-title">地球脉动 3</span><span class="poster-meta">2023 · 剧集 · ★ 8.6</span></figcaption>
        </figure>
        <figure class="poster">
          <img src="/posters/movie-1160164-poster.jpg" width="500" height="750" loading="lazy" alt="泰勒·斯威夫特：时代巡回演唱会 海报" />
          <figcaption><span class="poster-title">泰勒·斯威夫特：时代巡回演唱会</span><span class="poster-meta">2023 · 电影 · ★ 8.2</span></figcaption>
        </figure>
        <figure class="poster">
          <img src="/posters/movie-157336-poster.jpg" width="500" height="750" loading="lazy" alt="星际穿越 海报" />
          <figcaption><span class="poster-title">星际穿越</span><span class="poster-meta">2014 · 电影 · ★ 8.5</span></figcaption>
        </figure>
        </div>
        <p class="tmdb-note">示例海报与剧照来自 TMDB。本产品使用 TMDB API，但未经 TMDB 认可或认证。This product uses the TMDB API but is not endorsed or certified by TMDB.</p>
      </section>

      <div class="grid">
        <a class="card link-card" href="/privacy">
          <div class="card-title">\u9690\u79C1\u653F\u7B56 \xB7 Privacy Policy</div>
          <p class="muted">\u672C\u5730\u4F18\u5148\u96F6\u6536\u96C6\u67B6\u6784\uFF0C\u8BE6\u7EC6\u8BF4\u660E\u5A92\u4F53\u5143\u6570\u636E\u3001BYOK AI \u63A5\u53E3\u4E0E\u8D2D\u4E70\u8BB0\u5F55\u7684\u9690\u79C1\u8FB9\u754C\u3002</p>
        </a>
        <a class="card link-card" href="/terms">
          <div class="card-title">\u4F7F\u7528\u6761\u6B3E \xB7 Terms of Use (EULA)</div>
          <p class="muted">\u4E2A\u4EBA\u5408\u6CD5\u5F71\u97F3\u64AD\u653E\u8BB8\u53EF\u6761\u6B3E\u3001Filmly AI Pro \u4E00\u6B21\u6027\u4E70\u65AD\u6388\u6743\u4E0E\u8D23\u4EFB\u8FB9\u754C\u3002</p>
        </a>
        <a class="card link-card" href="/support">
          <div class="card-title">\u6280\u672F\u652F\u6301 \xB7 Support</div>
          <p class="muted">SMB / WebDAV / Emby \u63A5\u5165\u6307\u5F15\u3001macOS \u6C99\u76D2\u65E7\u5E93\u8FC1\u79FB\u8BF4\u660E\u4E0E\u5F00\u53D1\u8005\u8054\u7CFB\u6E20\u9053\u3002</p>
        </a>
        <a class="card link-card" href="/licenses">
          <div class="card-title">\u5F00\u6E90\u8BB8\u53EF \xB7 Open Source Licenses</div>
          <p class="muted">VLCKit / LibVLC / FFmpeg (LGPL v2.1+)\u3001Noto Sans SC\u3001SQLite \u4E0E\u7B2C\u4E09\u65B9\u7EC4\u4EF6\u58F0\u660E\u3002</p>
        </a>
      </div>
      <section class="card">
        <h2>\u8BBE\u8BA1\u539F\u5219 \xB7 Core Principles</h2>
        <ul>
          <li><strong>100% \u672C\u5730\u6570\u636E\u5E93\uFF1A</strong>\u5F71\u97F3\u7D22\u5F15\u3001\u89C2\u770B\u5386\u53F2\u3001\u6536\u85CF\u72B6\u6001\u4E0E SMB/API \u5BC6\u94A5\u4EC5\u4FDD\u5B58\u5728\u60A8\u8BBE\u5907\u7684\u52A0\u5BC6\u5BB9\u5668\u6216\u7CFB\u7EDF\u94A5\u5319\u4E32\u4E2D\uFF0C\u5F00\u53D1\u8005\u4E0D\u8BBE\u540E\u53F0\u8D26\u53F7\u4E0E\u4E91\u7AEF\u5E93\u3002</li>
          <li><strong>\u81EA\u7531\u76F4\u8FDE\u81EA\u6709\u8D44\u6E90\uFF1A</strong>\u4E0D\u5185\u7F6E\u4EFB\u4F55\u7B2C\u4E09\u65B9\u5F71\u89C6\u5185\u5BB9\u6E90\uFF0C\u4EC5\u64AD\u653E\u60A8\u672C\u4EBA\u8BBE\u5907\u6216\u79C1\u6709\u670D\u52A1\u5668\u4E2D\u7684\u5A92\u4F53\u6587\u4EF6\u3002</li>
          <li><strong>\u53EF\u9009 AI \u4F34\u770B\u4E0E\u6574\u7406\uFF08BYOK\uFF09\uFF1A</strong>Filmly Agent \u4E0E\u5B57\u5E55\u4F34\u770B\u5B8C\u5168\u53EF\u9009\uFF1B\u542F\u7528\u540E\u8BF7\u6C42\u76F4\u63A5\u7531\u5BA2\u6237\u7AEF\u4F7F\u7528\u60A8\u586B\u5199\u7684 API Key \u53D1\u5F80\u60A8\u9009\u5B9A\u7684\u670D\u52A1\u5546\u3002</li>
        </ul>
      </section>
    `
  },
  "/privacy": {
    titleZh: "\u9690\u79C1\u653F\u7B56 \u2014 Open Filmly",
    titleEn: "Privacy Policy \u2014 Open Filmly",
    badge: "PRIVACY POLICY",
    h1Zh: "\u9690\u79C1\u653F\u7B56 \xB7 Privacy Policy",
    h1En: "Privacy Policy",
    leadZh: "\u751F\u6548\u65E5\u671F\uFF1A2026 \u5E74 11 \u6708 28 \u65E5 \xB7 \u6700\u540E\u66F4\u65B0\uFF1A2026 \u5E74 11 \u6708 28 \u65E5",
    leadEn: "Effective Date: November 28, 2026 \xB7 Contact: doctor.oyy@gmail.com",
    bodyHtml: `
      <section class="card">
        <h2>1. \u6838\u5FC3\u627F\u8BFA\uFF1A\u4E0D\u6536\u96C6\u3001\u4E0D\u8FFD\u8E2A\u3001\u4E0D\u4E0A\u4F20\u4E2A\u4EBA\u7247\u5E93</h2>
        <p>Open Filmly\uFF08\u4EE5\u4E0B\u7B80\u79F0\u300C\u672C\u5E94\u7528\u300D\uFF09\u91C7\u7528\u7EAF\u672C\u5730\u4F18\u5148\u67B6\u6784\u3002<strong>\u6211\u4EEC\u4E0D\u6536\u96C6\u3001\u4E0D\u5B58\u50A8\u3001\u4E0D\u51FA\u552E\u3001\u4E0D\u5411\u4EFB\u4F55\u5E7F\u544A\u6216\u6570\u636E\u7ECF\u7EAA\u5546\u4F20\u8F93\u60A8\u7684\u4E2A\u4EBA\u8EAB\u4EFD\u4FE1\u606F\u3001\u5A92\u4F53\u6587\u4EF6\u540D\u3001\u89C2\u770B\u8BB0\u5F55\u3001\u672C\u5730\u6587\u4EF6\u8DEF\u5F84\u6216\u79C1\u6709\u670D\u52A1\u5668\u51ED\u8BC1\u3002</strong>\u672C\u5E94\u7528\u5185\u4E0D\u5305\u542B\u4EFB\u4F55\u7B2C\u4E09\u65B9\u7EDF\u8BA1\u5206\u6790\u6216\u5E7F\u544A\u8DDF\u8E2A SDK\u3002</p>
        <p class="en">Open Filmly is designed with a strict local-first architecture. We do not collect, store, sell, or share your personal data, media library contents, watch history, or credentials with any developer servers or third-party analytics/advertising SDKs.</p>
      </section>
      <section class="card">
        <h2>2. \u672C\u5730\u5B58\u50A8\u7684\u6570\u636E\u7C7B\u578B\u4E0E\u5B89\u5168\u4FDD\u62A4</h2>
        <ul>
          <li><strong>\u5A92\u4F53\u7D22\u5F15\u4E0E\u64AD\u653E\u72B6\u6001\uFF1A</strong>\u5F71\u7247\u5143\u4FE1\u606F\u3001\u64AD\u653E\u8FDB\u5EA6\u3001\u6536\u85CF\u5217\u8868\u3001\u76EE\u5F55\u914D\u7F6E\u5747\u4FDD\u5B58\u5728\u60A8\u672C\u5730\u8BBE\u5907\u7684\u5E94\u7528\u6C99\u76D2 SQLite \u6570\u636E\u5E93\uFF08<code>open_filmly.db</code>\uFF09\u5185\u3002</li>
          <li><strong>\u654F\u611F\u51ED\u636E\uFF08\u5BC6\u7801\u4E0E API Keys\uFF09\uFF1A</strong>SMB/WebDAV/Emby \u767B\u5F55\u5BC6\u7801\u3001TMDB API Key \u53CA\u7B2C\u4E09\u65B9 AI \u670D\u52A1\u5BC6\u94A5\uFF0C\u5728 Apple \u8BBE\u5907\u4E0A\u5B58\u50A8\u4E8E\u7CFB\u7EDF\u5B89\u5168\u533A\u57DF\uFF0C\u5728 Android \u4E0A\u901A\u8FC7 Android Keystore\uFF08AES-256-GCM\uFF09\u52A0\u5BC6\u5B58\u50A8\uFF0C\u5728 Windows \u4E0A\u4F7F\u7528 Windows DPAPI \u52A0\u5BC6\u4FDD\u62A4\u3002</li>
          <li><strong>\u672C\u5730\u6587\u4EF6\u5939\u6388\u6743\u4E66\u7B7E\uFF1A</strong>\u5728 macOS \u4E0E\u79FB\u52A8\u7AEF\u901A\u8FC7\u7CFB\u7EDF\u9009\u62E9\u5668\u6388\u6743\u7684\u672C\u5730\u76EE\u5F55\u4EC5\u4EE5 Security-Scoped Bookmark \u6216\u7CFB\u7EDF URI \u6743\u9650\u5F62\u5F0F\u4FDD\u5B58\u5728\u672C\u673A\u3002</li>
        </ul>
      </section>
      <section class="card">
        <h2>3. \u7531\u7528\u6237\u4E3B\u52A8\u53D1\u8D77\u7684\u7B2C\u4E09\u65B9\u7F51\u7EDC\u901A\u4FE1</h2>
        <p>\u4EC5\u5728\u60A8\u663E\u5F0F\u914D\u7F6E\u5E76\u89E6\u53D1\u76F8\u5E94\u529F\u80FD\u65F6\uFF0C\u5BA2\u6237\u7AEF\u624D\u4F1A\u76F4\u63A5\u5411\u76EE\u6807\u670D\u52A1\u5668\u53D1\u8D77\u7F51\u7EDC\u8BF7\u6C42\uFF1A</p>
        <ul>
          <li><strong>\u60A8\u81EA\u5DF1\u7684\u5A92\u4F53\u5B58\u50A8\u6E90\uFF1A</strong>\u672C\u5730\u76EE\u5F55\u3001\u5C40\u57DF\u7F51/\u516C\u7F51 SMB\u3001WebDAV\u3001Emby \u6216 Jellyfin \u670D\u52A1\u5668\uFF08\u5B8C\u5168\u7531\u60A8\u586B\u5199\u5730\u5740\u4E0E\u51ED\u8BC1\uFF0C\u652F\u6301 HTTP/HTTPS \u79C1\u6709\u90E8\u7F72\uFF09\u3002</li>
          <li><strong>TMDB \u5143\u6570\u636E\u4E0E\u6D77\u62A5\u522E\u524A\uFF08\u53EF\u9009\uFF09\uFF1A</strong>\u5F53\u60A8\u586B\u5199\u81EA\u5DF1\u7684 TMDB API Key \u5E76\u6267\u884C\u522E\u524A\u65F6\uFF0C\u672C\u5E94\u7528\u4EC5\u5411 <code>api.themoviedb.org</code>\uFF08\u6216\u60A8\u6307\u5B9A\u7684\u81EA\u5B9A\u4E49\u955C\u50CF\u5730\u5740\uFF09\u53D1\u9001\u5F71\u7247\u6807\u9898/\u5E74\u4EFD\u4EE5\u68C0\u7D22\u516C\u5F00\u6D77\u62A5\u4E0E\u6F14\u804C\u5458\u8D44\u6599\u3002</li>
          <li><strong>\u7B2C\u4E09\u65B9 AI \u670D\u52A1 / BYOK\uFF08\u53EF\u9009\uFF09\uFF1A</strong>\u4F7F\u7528 Filmly Agent \u6216\u64AD\u653E\u5668 AI \u5B57\u5E55\u4F34\u770B\u529F\u80FD\u524D\uFF0C\u672C\u5E94\u7528\u4F1A\u5F39\u51FA\u660E\u786E\u7684\u77E5\u60C5\u6388\u6743\u786E\u8BA4\u3002\u83B7\u5F97\u60A8\u540C\u610F\u540E\uFF0C\u60A8\u7684\u63D0\u95EE\u6587\u672C\u4E0E\u76F8\u5173\u573A\u666F\u6240\u9700\u7684\u7247\u5E93/\u5B57\u5E55\u6458\u5F55\u4F1A\u4F7F\u7528\u60A8\u81EA\u5E26\u7684 API Key \u76F4\u63A5\u53D1\u9001\u7ED9\u60A8\u81EA\u884C\u9009\u62E9\u7684\u670D\u52A1\u5546\uFF08\u5982 Google Gemini\u3001OpenAI\u3001Anthropic\u3001DeepSeek\u3001Ollama \u672C\u5730\u6A21\u578B\u7B49\uFF09\uFF0C\u76F8\u5173\u9690\u79C1\u53D7\u5BF9\u5E94\u670D\u52A1\u5546\u9690\u79C1\u6761\u6B3E\u7EA6\u675F\u3002</li>
        </ul>
      </section>
      <section class="card">
        <h2>4. \u5E94\u7528\u5185\u8D2D\u4E70\u4E0E\u5546\u5E97\u4EA4\u6613</h2>
        <p>\u5728 iOS App Store\u3001macOS App Store \u4E0E Google Play \u5185\u8D2D\u4E70 <em>Filmly AI Pro</em> \u65F6\uFF0C\u6240\u6709\u4ED8\u6B3E\u6D41\u7A0B\u4E0E\u7968\u636E\u6821\u9A8C\u5747\u7531 Apple StoreKit 2 \u6216 Google Play Billing \u72EC\u7ACB\u5904\u7406\u3002\u5F00\u53D1\u8005\u65E0\u6CD5\u8BBF\u95EE\u60A8\u7684\u94F6\u884C\u5361\u3001\u8D26\u5355\u5730\u5740\u6216\u4ED8\u6B3E\u8D26\u53F7\u3002</p>
      </section>
      <section class="card">
        <h2>5. \u6570\u636E\u7BA1\u7406\u3001\u5BFC\u51FA\u4E0E\u5F7B\u5E95\u5220\u9664</h2>
        <ul>
          <li>\u60A8\u53EF\u968F\u65F6\u5728\u300C\u8BBE\u7F6E \u2192 \u6570\u636E\u8FC1\u79FB\u300D\u4E2D\u5BFC\u51FA\u5B8C\u6574\u672C\u5730\u6570\u636E\u5E93\u5907\u4EFD\uFF08<code>.sqlite</code>\uFF09\u3002</li>
          <li>\u60A8\u53EF\u5728\u300C\u6587\u4EF6\u6E90\u300D\u300C\u8BBE\u7F6E\u300D\u300CAI \u670D\u52A1\u300D\u4E2D\u968F\u65F6\u6E05\u9664\u5168\u90E8\u672C\u5730\u5E93\u7F13\u5B58\u3001\u51ED\u636E\u6216\u4F1A\u8BDD\u8BB0\u5F55\uFF1B\u5378\u8F7D\u5E94\u7528\uFF08\u5E76\u5728 macOS \u5220\u9664\u5E94\u7528\u5BB9\u5668/\u652F\u6301\u76EE\u5F55\uFF09\u5373\u53EF\u4ECE\u8BBE\u5907\u5F7B\u5E95\u79FB\u9664\u6240\u6709\u672C\u5730\u6570\u636E\u3002</li>
        </ul>
      </section>
      <section class="card">
        <h2>6. \u513F\u7AE5\u9690\u79C1\u4E0E\u8054\u7CFB\u65B9\u5F0F</h2>
        <p>\u672C\u5E94\u7528\u4E0D\u9762\u5411 13 \u5468\u5C81\u4EE5\u4E0B\u513F\u7AE5\u5B9A\u5411\u6536\u96C6\u4E2A\u4EBA\u4FE1\u606F\u3002\u5982\u60A8\u5BF9\u672C\u9690\u79C1\u653F\u7B56\u6709\u4EFB\u4F55\u7591\u95EE\uFF0C\u8BF7\u901A\u8FC7\u90AE\u4EF6\u8054\u7CFB\u6211\u4EEC\uFF1A<a href="mailto:doctor.oyy@gmail.com">doctor.oyy@gmail.com</a>\u3002</p>
      </section>
    `
  },
  "/terms": {
    titleZh: "\u4F7F\u7528\u6761\u6B3E\u4E0E EULA \u2014 Open Filmly",
    titleEn: "Terms of Use & EULA \u2014 Open Filmly",
    badge: "TERMS OF USE / EULA",
    h1Zh: "\u4F7F\u7528\u6761\u6B3E \xB7 Terms of Use (EULA)",
    h1En: "Terms of Use & End-User License",
    leadZh: "\u9002\u7528\u4E8E Open Filmly iOS / macOS / Android / Windows \u5BA2\u6237\u7AEF",
    leadEn: "Applies to Open Filmly across iOS, macOS, Android, and Windows",
    bodyHtml: `
      <section class="card">
        <h2>1. \u8BB8\u53EF\u8303\u56F4\u4E0E\u5408\u6CD5\u4F7F\u7528</h2>
        <p>Open Filmly \u662F\u4E00\u6B3E\u672C\u5730\u4E0E\u79C1\u6709\u7F51\u7EDC\u591A\u5A92\u4F53\u64AD\u653E\u4E0E\u7BA1\u7406\u5DE5\u5177\u3002\u60A8\u88AB\u6388\u4E88\u4E2A\u4EBA\u7684\u3001\u4E0D\u53EF\u8F6C\u8BA9\u3001\u975E\u72EC\u5360\u7684\u4F7F\u7528\u8BB8\u53EF\u3002<strong>\u672C\u5E94\u7528\u4E0D\u63D0\u4F9B\u3001\u4E0D\u5185\u7F6E\u3001\u4E5F\u4E0D\u63A8\u5E7F\u4EFB\u4F55\u7B2C\u4E09\u65B9\u53D7\u7248\u6743\u4FDD\u62A4\u7684\u5F71\u89C6\u8D44\u6E90\u3002</strong>\u60A8\u5FC5\u987B\u786E\u4FDD\u6240\u6DFB\u52A0\u4E0E\u64AD\u653E\u7684\u89C6\u9891\u3001\u97F3\u9891\u4E0E\u5B57\u5E55\u6587\u4EF6\u5747\u62E5\u6709\u5408\u6CD5\u8BBF\u95EE\u4E0E\u89C2\u770B\u6743\u9650\u3002</p>
      </section>
      <section class="card">
        <h2>2. Filmly AI Pro \u4E00\u6B21\u6027\u4E70\u65AD\u4E0E\u6062\u590D\u8D2D\u4E70</h2>
        <ul>
          <li>\u6838\u5FC3\u672C\u5730\u64AD\u653E\u5668\u3001SMB/WebDAV/Emby/Jellyfin \u63A5\u5165\u4E0E\u57FA\u7840\u5A92\u4F53\u5E93\u7BA1\u7406\u529F\u80FD\u514D\u8D39\u53EF\u7528\uFF08Windows \u514D\u8D39\u9884\u89C8\u671F\u5F00\u653E\u5B8C\u6574\u4F53\u9A8C\uFF09\u3002</li>
          <li>Apple iOS/macOS \u53CA Google Play \u7248\u672C\u7684\u300CFilmly AI Pro\u300D\u4E3A<strong>\u4E00\u6B21\u6027\u4E70\u65AD\uFF08Non-Consumable\uFF09</strong>\u9879\u76EE\uFF0C\u4E0D\u5305\u542B\u81EA\u52A8\u7EED\u8D39\u8BA2\u9605\u3002</li>
          <li>\u540C\u4E00 Apple ID \u6216 Google \u8D26\u53F7\u4E0B\u7684\u5BF9\u5E94\u5E73\u53F0\u8BBE\u5907\u53EF\u901A\u8FC7\u5E94\u7528\u5185\u300C\u6062\u590D\u8D2D\u4E70\u300D\u6309\u94AE\u514D\u8D39\u91CD\u65B0\u6FC0\u6D3B\u5DF2\u8D2D\u6743\u76CA\uFF0C\u9000\u6B3E\u4E8B\u5B9C\u9075\u5FAA Apple App Store \u6216 Google Play \u5B98\u65B9\u653F\u7B56\u3002</li>
        </ul>
      </section>
      <section class="card">
        <h2>3. \u81EA\u5E26 API Key\uFF08BYOK\uFF09\u4E0E\u7B2C\u4E09\u65B9\u670D\u52A1\u514D\u8D23</h2>
        <p>AI \u5BF9\u8BDD\u3001\u5B57\u5E55\u4F34\u770B\u53CA TMDB \u5143\u6570\u636E\u522E\u524A\u5747\u9700\u4F7F\u7528\u60A8\u81EA\u884C\u83B7\u53D6\u7684\u5408\u6CD5 API Key \u6216\u672C\u5730\u90E8\u7F72\u6A21\u578B\uFF08\u5982 Ollama\uFF09\u3002\u7B2C\u4E09\u65B9 API \u7684\u914D\u989D\u6D88\u8017\u3001\u53EF\u7528\u6027\u3001\u54CD\u5E94\u5185\u5BB9\u51C6\u786E\u6027\u53CA\u5408\u89C4\u6027\u5747\u7531\u76F8\u5E94\u670D\u52A1\u5546\u53CA\u914D\u7F6E\u65B9\u8D1F\u8D23\uFF1B\u672C\u5E94\u7528\u4EA6\u4E0D\u5EFA\u8BAE\u6216\u4FDD\u8BC1\u4EFB\u4F55 AI \u56DE\u590D\u6784\u6210\u4E13\u4E1A\u610F\u89C1\u3002</p>
      </section>
      <section class="card">
        <h2>4. \u514D\u8D23\u58F0\u660E\u4E0E\u5F00\u6E90\u7EC4\u4EF6</h2>
        <p>\u5728\u9002\u7528\u6CD5\u5F8B\u5141\u8BB8\u7684\u6700\u5927\u8303\u56F4\u5185\uFF0C\u672C\u5E94\u7528\u6309\u300C\u73B0\u72B6\u300D\u63D0\u4F9B\u3002\u6709\u5173\u6240\u96C6\u6210\u7684 LGPL / MIT / Apache \u5F00\u6E90\u5A92\u4F53\u89E3\u7801\u4E0E\u754C\u9762\u5E93\u8BB8\u53EF\u8BE6\u60C5\uFF0C\u8BF7\u53C2\u9605 <a href="/licenses">\u5F00\u6E90\u8BB8\u53EF\u9875</a>\u3002</p>
        <p>\u652F\u6301\u4E0E\u6CD5\u5F8B\u8054\u7CFB\u90AE\u7BB1\uFF1A<a href="mailto:doctor.oyy@gmail.com">doctor.oyy@gmail.com</a>\u3002</p>
      </section>
    `
  },
  "/support": {
    titleZh: "\u6280\u672F\u652F\u6301 \u2014 Open Filmly",
    titleEn: "Support \u2014 Open Filmly",
    badge: "SUPPORT",
    h1Zh: "\u6280\u672F\u652F\u6301 \xB7 Support",
    h1En: "Support & FAQ",
    leadZh: "\u4F7F\u7528\u6307\u5357\u3001\u6545\u969C\u6392\u67E5\u4E0E\u8054\u7CFB\u6211\u4EEC",
    leadEn: "Help Center, Troubleshooting & Contact",
    bodyHtml: `
      <section class="card">
        <h2>\u5E38\u89C1\u95EE\u9898 \xB7 Frequently Asked Questions</h2>
        <ul>
          <li><strong>Q: \u5982\u4F55\u4ECE\u65E7\u7248\u672C\uFF08\u975E\u6C99\u76D2 macOS \u7248\uFF09\u8FC1\u79FB\u7247\u5E93\u5230 Mac App Store \u6C99\u76D2\u7248\uFF1F</strong><br>\u5148\u5728\u65E7\u7248\u300C\u8BBE\u7F6E \u2192 \u5BFC\u51FA\u6570\u636E\u5E93\u300D\u4FDD\u5B58 <code>.sqlite</code> \u6587\u4EF6\uFF1B\u6253\u5F00\u65B0\u7248\u5546\u5E97\u5E94\u7528\u540E\uFF0C\u8FDB\u5165\u300C\u8BBE\u7F6E \u2192 \u5BFC\u5165\u6570\u636E\u5E93\u300D\uFF08\u6216\u7A7A\u5E93\u9996\u5C4F\u8FC1\u79FB\u5F15\u5BFC\uFF09\uFF0C\u9009\u4E2D\u521A\u624D\u5BFC\u51FA\u7684\u6587\u4EF6\u5373\u53EF 100% \u4FDD\u7559\u64AD\u653E\u8BB0\u5F55\u4E0E\u6536\u85CF\u72B6\u6001\u3002\u5F53\u5730\u672C\u5730\u76EE\u5F55\u9700\u91CD\u65B0\u6388\u6743\u4E00\u6B21\u6587\u4EF6\u5939\u8BBF\u95EE\u3002</li>
          <li><strong>Q: \u5C40\u57DF\u7F51\u65E0\u6CD5\u8FDE\u63A5 SMB / NAS \u6216\u63D0\u793A\u6743\u9650\u4E0D\u8DB3\uFF1F</strong><br>\u5728 iOS \u4E0A\u8BF7\u786E\u4FDD\u300C\u7CFB\u7EDF\u8BBE\u7F6E \u2192 \u9690\u79C1\u4E0E\u5B89\u5168\u6027 \u2192 \u672C\u5730\u7F51\u7EDC\u300D\u4E2D\u5DF2\u5F00\u542F Open Filmly \u6743\u9650\uFF1B\u8FDE\u63A5\u4E3B\u673A\u5730\u5740\u652F\u6301\u586B\u5199 IP\uFF08\u5982 <code>192.168.1.10</code>\uFF09\u6216 <code>.local</code> \u57DF\u540D\u53CA\u5171\u4EAB\u8DEF\u5F84\u3002</li>
          <li><strong>Q: \u5C40\u57DF\u7F51/\u516C\u7F51\u81EA\u5EFA HTTP Emby \u6216 WebDAV \u65E0\u6CD5\u8FDE\u63A5\uFF1F</strong><br>WebDAV \u8868\u5355\u652F\u6301\u663E\u5F0F\u5207\u6362 <code>HTTP</code> \u4E0E <code>HTTPS</code> \u534F\u8BAE\uFF1BEmby \u7701\u7565\u534F\u8BAE\u65F6\u652F\u6301\u6309\u5E38\u89C1\u79C1\u6709\u7AEF\u53E3\u81EA\u52A8\u8865\u5168\u5E76\u5141\u8BB8\u81EA\u5EFA HTTP \u670D\u52A1\u8FDE\u901A\u3002</li>
          <li><strong>Q: \u5982\u4F55\u8D2D\u4E70\u6216\u6062\u590D Filmly AI Pro\uFF1F</strong><br>\u70B9\u51FB\u8BBE\u7F6E\u6216\u667A\u80FD\u529F\u80FD\u5F39\u7A97\u4E2D\u7684\u300C\u89E3\u9501 Filmly AI Pro\u300D\uFF0C\u8D2D\u4E70\u5B8C\u6210\u540E\u82E5\u6362\u673A\u6216\u91CD\u88C5\uFF0C\u70B9\u51FB\u300C\u6062\u590D\u8D2D\u4E70\u300D\u5373\u53EF\u3002</li>
        </ul>
      </section>
      <section class="card">
        <h2>\u8054\u7CFB\u652F\u6301 \xB7 Contact Us</h2>
        <p>\u5982\u9047\u64AD\u653E\u517C\u5BB9\u3001\u95EA\u9000\u6216\u5408\u89C4\u54A8\u8BE2\u95EE\u9898\uFF0C\u8BF7\u9644\u5E26\u8BBE\u5907\u578B\u53F7\u3001\u7CFB\u7EDF\u7248\u672C\u4E0E\u95EE\u9898\u73B0\u8C61\u53D1\u9001\u90AE\u4EF6\u81F3\uFF1A</p>
        <p><a class="cta" href="mailto:doctor.oyy@gmail.com">doctor.oyy@gmail.com</a></p>
      </section>
    `
  },
  "/licenses": {
    titleZh: "\u5F00\u6E90\u8BB8\u53EF \u2014 Open Filmly",
    titleEn: "Open Source Licenses \u2014 Open Filmly",
    badge: "OPEN SOURCE LICENSES",
    h1Zh: "\u5F00\u6E90\u7EC4\u4EF6\u58F0\u660E \xB7 Open Source Licenses",
    h1En: "Open Source Licenses",
    leadZh: "\u81F4\u8C22\u4F18\u79C0\u7684\u5F00\u6E90\u5A92\u4F53\u4E0E\u57FA\u7840\u8F6F\u4EF6\u793E\u533A",
    leadEn: "Open Filmly uses the following third-party open-source components.",
    bodyHtml: `
      <section class="card">
        <h2>MobileVLCKit / VLCKit / LibVLC / FFmpeg (LGPL v2.1+)</h2>
        <p>Open Filmly \u5728 Apple iOS / macOS \u5E73\u53F0\u901A\u8FC7\u52A8\u6001\u94FE\u63A5\u5E93\u65B9\u5F0F\u96C6\u6210 <code>MobileVLCKit.xcframework</code> \u4E0E <code>VLCKit.xcframework</code>\uFF0C\u5728 Android \u5E73\u53F0\u52A8\u6001\u96C6\u6210 <code>org.videolan.android:libvlc-all</code>\uFF0C\u5728 Windows \u684C\u9762\u7AEF\u901A\u8FC7\u52A8\u6001\u94FE\u63A5\u8C03\u7528 <code>libvlc.dll</code> / <code>libvlccore.dll</code>\u3002\u4F9D\u636E GNU Lesser General Public License v2.1 or later (LGPL v2.1+) \u534F\u8BAE\u6761\u6B3E\uFF0C\u60A8\u53EF\u4ECE VideoLAN \u5B98\u65B9\u4ED3\u5E93\u83B7\u53D6\u4E0A\u8FF0\u5A92\u4F53\u5F15\u64CE\u7684\u5B8C\u6574\u5BF9\u5E94\u6E90\u7801\u4E0E\u6784\u5EFA\u8BF4\u660E\uFF1A</p>
        <ul>
          <li>VLCKit / MobileVLCKit: <a href="https://code.videolan.org/videolan/VLCKit" target="_blank" rel="noopener">https://code.videolan.org/videolan/VLCKit</a></li>
          <li>VLC / LibVLC Source: <a href="https://download.videolan.org/pub/videolan/vlc/" target="_blank" rel="noopener">https://download.videolan.org/pub/videolan/vlc/</a></li>
          <li>FFmpeg Project: <a href="https://ffmpeg.org/" target="_blank" rel="noopener">https://ffmpeg.org/</a></li>
        </ul>
      </section>
      <section class="card">
        <h2>\u5176\u4ED6\u5F00\u6E90\u7EC4\u4EF6 \xB7 Other Components</h2>
        <ul>
          <li><strong>Noto Sans SC\uFF1A</strong>SIL Open Font License 1.1\uFF08\u5D4C\u5165\u5F0F CJK \u5B57\u5E55\u5B57\u4F53\u6E32\u67D3\u652F\u6301\uFF09</li>
          <li><strong>SQLite &amp; sqlite-jdbc\uFF1A</strong>Public Domain / Apache License 2.0</li>
          <li><strong>Kotlin, Kotlinx Coroutines, Kotlinx Serialization, Jetpack Compose / Compose Multiplatform\uFF1A</strong>Apache License 2.0</li>
          <li><strong>JNA (Java Native Access)\uFF1A</strong>LGPL v2.1+ / Apache License 2.0</li>
        </ul>
      </section>
    `
  }
};
function renderPage(path) {
  const page = PAGES[path] || PAGES["/"];
  const isActive = /* @__PURE__ */ __name((p) => p === path ? 'aria-current="page" class="active"' : "", "isActive");
  return `<!doctype html>
<html lang="zh-Hans">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1" />
  <title>${page.titleZh}</title>
  <meta name="description" content="${page.leadZh}" />
  <style>
    :root {
      color-scheme: dark;
      --bg: #0A0B0E;
      --surface: #13151B;
      --surface-2: #1B1E26;
      --border: rgba(255, 255, 255, 0.11);
      --text: #F3EFE8;
      --muted: #A09C94;
      --accent: #E89B3C;
      --accent-soft: rgba(232, 155, 60, 0.16);
    }
    * { box-sizing: border-box; }
    body {
      margin: 0;
      font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "PingFang SC", "Segoe UI", system-ui, sans-serif;
      background: radial-gradient(circle at 20% 0%, rgba(232,155,60,0.08), transparent 45%), var(--bg);
      color: var(--text);
      line-height: 1.65;
      -webkit-font-smoothing: antialiased;
    }
    .wrap { max-width: 880px; margin: 0 auto; padding: 28px 20px 64px; }
    header {
      display: flex; flex-wrap: wrap; align-items: center; justify-content: space-between; gap: 14px;
      padding-bottom: 18px; border-bottom: 1px solid var(--border); margin-bottom: 32px;
    }
    .brand { display: inline-flex; align-items: center; gap: 10px; font-weight: 700; font-size: 16px; color: var(--text); text-decoration: none; }
    .dot { width: 10px; height: 10px; border-radius: 99px; background: var(--accent); box-shadow: 0 0 12px var(--accent); }
    nav { display: flex; flex-wrap: wrap; gap: 8px; }
    nav a {
      color: var(--muted); text-decoration: none; font-size: 13.5px; padding: 6px 12px;
      border-radius: 99px; border: 1px solid transparent; transition: all .15s ease;
    }
    nav a:hover { color: var(--text); background: var(--surface-2); }
    nav a.active { color: var(--accent); background: var(--accent-soft); border-color: rgba(232,155,60,0.3); font-weight: 600; }
    .badge {
      display: inline-block; font-size: 11px; letter-spacing: 0.08em; font-weight: 700;
      color: var(--accent); background: var(--accent-soft); padding: 4px 10px; border-radius: 99px;
      border: 1px solid rgba(232,155,60,0.28);
    }
    h1 { font-size: clamp(26px, 4vw, 34px); line-height: 1.25; margin: 14px 0 8px; letter-spacing: -0.02em; }
    .lead { color: var(--muted); font-size: 15px; margin: 0 0 28px; }
    h2 { font-size: 17px; margin: 0 0 10px; color: var(--text); }
    p, li { color: #DDD8CF; font-size: 14.5px; }
    .en { color: var(--muted); font-size: 13.5px; margin-top: 8px; }
    .card {
      background: var(--surface); border: 1px solid var(--border); border-radius: 16px;
      padding: 20px 22px; margin-bottom: 16px;
    }
    .grid { display: grid; grid-template-columns: repeat(auto-fit, minmax(260px, 1fr)); gap: 14px; margin-bottom: 18px; }
    .link-card { text-decoration: none; display: block; transition: border-color .15s, transform .15s; }
    .link-card:hover { border-color: rgba(232,155,60,0.45); transform: translateY(-1px); }
    .card-title { font-size: 15.5px; font-weight: 650; color: var(--accent); margin-bottom: 6px; }
    .muted { color: var(--muted); font-size: 13.5px; margin: 0; }
    code { background: var(--surface-2); padding: 2px 6px; border-radius: 6px; font-size: 13px; color: #F0A84B; }
    a { color: var(--accent); }
    .cta {
      display: inline-block; margin-top: 6px; padding: 9px 18px; border-radius: 10px;
      background: var(--accent); color: #140E06; text-decoration: none; font-weight: 700; font-size: 14px;
    }
    .showcase { margin: 0 0 22px; }
    .hero { position: relative; border-radius: 18px; overflow: hidden; border: 1px solid var(--border); aspect-ratio: 16 / 7; background: var(--surface); }
    .hero-bg { position: absolute; inset: 0; width: 100%; height: 100%; object-fit: cover; display: block; }
    .hero::after { content: ""; position: absolute; inset: 0; background: linear-gradient(180deg, rgba(10,11,14,0) 35%, rgba(10,11,14,0.88) 100%); }
    .hero-text { position: absolute; left: 20px; right: 20px; bottom: 16px; z-index: 1; }
    .hero-kicker { font-size: 12px; letter-spacing: 0.08em; color: var(--accent); font-weight: 700; }
    .hero-title { font-size: clamp(22px, 4vw, 32px); font-weight: 750; line-height: 1.2; }
    .hero-sub { color: #DDD8CF; font-size: 13.5px; }
    .poster-row { display: grid; grid-template-columns: repeat(7, minmax(0, 1fr)); gap: 10px; margin-top: 14px; }
    @media (max-width: 720px) { .poster-row { display: flex; overflow-x: auto; scroll-snap-type: x mandatory; padding-bottom: 6px; } .poster { flex: 0 0 30%; scroll-snap-align: start; } }
    .poster { margin: 0; }
    .poster img { width: 100%; height: auto; aspect-ratio: 2 / 3; object-fit: cover; display: block; border-radius: 10px; border: 1px solid var(--border); background: var(--surface-2); }
    .poster figcaption { margin-top: 6px; display: flex; flex-direction: column; line-height: 1.35; }
    .poster-title { font-size: 12.5px; font-weight: 600; color: var(--text); white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
    .poster-meta { font-size: 11px; color: var(--muted); }
    .tmdb-note { color: var(--muted); font-size: 11.5px; margin: 10px 0 0; }
    footer { margin-top: 40px; padding-top: 18px; border-top: 1px solid var(--border); color: var(--muted); font-size: 12.5px; display: flex; justify-content: space-between; flex-wrap: wrap; gap: 10px; }
  </style>
</head>
<body>
  <div class="wrap">
    <header>
      <a class="brand" href="/"><span class="dot"></span>Open Filmly</a>
      <nav>
        <a href="/" ${isActive("/")}>\u9996\u9875</a>
        <a href="/privacy" ${isActive("/privacy")}>\u9690\u79C1\u653F\u7B56</a>
        <a href="/terms" ${isActive("/terms")}>\u4F7F\u7528\u6761\u6B3E</a>
        <a href="/support" ${isActive("/support")}>\u6280\u672F\u652F\u6301</a>
        <a href="/licenses" ${isActive("/licenses")}>\u5F00\u6E90\u8BB8\u53EF</a>
      </nav>
    </header>
    <span class="badge">${page.badge}</span>
    <h1>${page.h1Zh}</h1>
    <p class="lead">${page.leadZh}</p>
    ${page.bodyHtml}
    <footer>
      <span>\xA9 2026 Open Filmly \xB7 Local-First Media Player</span>
      <span>Support: <a href="mailto:doctor.oyy@gmail.com">doctor.oyy@gmail.com</a></span>
    </footer>
  </div>
</body>
</html>`;
}
__name(renderPage, "renderPage");
// 真实 TMDB 海报：由本站从 TMDB 图片 CDN 拉取并在 Cloudflare 边缘缓存，访客无需直连 image.tmdb.org。
const POSTER_SOURCES = {
  "movie-693134-poster.jpg": "w500/aYKyogZGZmrdn5QdEzPvViBkkVZ.jpg",
  "movie-872585-poster.jpg": "w500/rsIPinYsOSzTMQgy1cRZwzuMUzs.jpg",
  "tv-95396-poster.jpg": "w500/s69hd1WlHYuE4XmAlIm7iAIhuTo.jpg",
  "tv-209867-poster.jpg": "w500/1TtrtRIwXz5BB0gXEl8zgBypl9c.jpg",
  "tv-116156-poster.jpg": "w500/rv4vHRZEsGDDOFo56kTgAb387ux.jpg",
  "movie-1160164-poster.jpg": "w500/rnlaiN3nL1guH1RdsdUFUE6CRZt.jpg",
  "movie-157336-poster.jpg": "w500/spQm5r317XPNHK1941ChWmqzkZs.jpg",
  "hero-dune2-backdrop.jpg": "w1280/24Ov8wnusgnzXwjV1eDm0Lzo5da.jpg"
};

async function posterResponse(name, request) {
  const source = POSTER_SOURCES[name];
  if (!source) return null;
  const cache = caches.default;
  const cacheKey = new Request(new URL(request.url).origin + "/posters/" + name, { method: "GET" });
  const hit = await cache.match(cacheKey);
  if (hit) return hit;
  const upstream = await fetch("https://image.tmdb.org/t/p/" + source, { cf: { cacheEverything: true, cacheTtl: 604800 } });
  if (!upstream.ok) return new Response("Poster unavailable", { status: 502 });
  const response = new Response(upstream.body, {
    status: 200,
    headers: {
      "content-type": upstream.headers.get("content-type") || "image/jpeg",
      "cache-control": "public, max-age=604800",
      "x-content-type-options": "nosniff"
    }
  });
  await cache.put(cacheKey, response.clone());
  return response;
}


// Cinema homepage based on the user's attached HTML.
const HOME_HTML = `<!doctype html>
<html lang="zh-Hans">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>Open Filmly — 本地与 NAS 影音播放器</title>
  <meta name="description" content="一款开源的私人影院播放器。连接本地文件夹、SMB、WebDAV、Emby 和 Jellyfin，整理电影和剧集，按海报选片，接着上次的进度看。">
  <meta name="theme-color" content="#060609">
  <link rel="icon" href="/media/icon.png">
  <link rel="preload" as="image" href="/media/scene-interstellar.jpg">
  <style>
:root {
  --bg: #060609;
  --ink: #f5f5f7;
  --muted: #a1a1a6;
  --muted-2: #86868b;
  --rule: rgba(255,255,255,.10);
  --hairline: rgba(255,255,255,.16);
  --glass: rgba(255,255,255,.08);
  --ease: cubic-bezier(.22, 1, .36, 1);
  color-scheme: dark;
  background: var(--bg);
  color: var(--ink);
  font: 17px/1.5 -apple-system, BlinkMacSystemFont, "SF Pro Display", "SF Pro Text", "PingFang SC", "Helvetica Neue", "Microsoft YaHei", Arial, sans-serif;
  scroll-behavior: smooth;
  -webkit-font-smoothing: antialiased;
  -moz-osx-font-smoothing: grayscale;
}
* { box-sizing: border-box }
body, h1, h2, h3, figure, p { margin: 0 }
button, a { color: inherit; -webkit-tap-highlight-color: transparent }
button { cursor: pointer; border: none; background: none; font: inherit; padding: 0 }
a { text-decoration: none }
img { display: block; max-width: 100%; height: auto }
svg { width: 1.2em; height: 1.2em; flex: none }
:focus-visible { outline: 3px solid rgba(255,255,255,.7); outline-offset: 3px; border-radius: 6px }
.wrap { margin-inline: auto; width: min(88%, 1280px) }

/* Header — thin, translucent, Apple-style */
.topbar {
  position: fixed; inset: 0 0 auto; z-index: 20;
  transition: background .4s var(--ease), border-color .4s var(--ease), backdrop-filter .4s;
  border-bottom: 1px solid transparent;
}
.topbar.scrolled {
  background: rgba(10,10,13,.72);
  -webkit-backdrop-filter: blur(20px) saturate(180%);
  backdrop-filter: blur(20px) saturate(180%);
  border-bottom-color: var(--rule);
}
header { display: flex; align-items: center; justify-content: space-between; height: 52px; color: #fff }
.brand { display: flex; align-items: center; gap: 9px; font-size: 17px; font-weight: 600; letter-spacing: -.02em }
.brand img { width: 26px; height: 26px; border-radius: 23% }
nav { display: flex; align-items: center; gap: clamp(18px, 2.6vw, 36px); font-size: 13px; font-weight: 400; color: rgba(255,255,255,.82) }
nav a { transition: color .2s }
nav a:hover { color: #fff }
.github { display: flex; align-items: center; gap: 6px }
.github svg { width: 17px; height: 17px }

/* Hero */
.hero {
  position: relative; isolation: isolate;
  min-height: clamp(720px, 100svh, 1080px);
  display: flex; flex-direction: column; justify-content: center;
  padding: 96px 0 250px;
  touch-action: pan-y pinch-zoom;
}
.stage { position: absolute; z-index: -1; inset: 0 calc(50% - 50vw); overflow: hidden; background: var(--bg) }
.scene { width: 100%; height: 100%; position: absolute; inset: 0; object-fit: cover; opacity: 0; transform: scale(1.05); transition: opacity 1s var(--ease), transform 1.6s var(--ease) }
.scene.selected { opacity: 1; transform: scale(1) }
.scene:nth-child(2), .scene:nth-child(4) { left: 13%; -webkit-mask-image: linear-gradient(90deg, transparent, #000 32%); mask-image: linear-gradient(90deg, transparent, #000 32%) }
.stage:after { content: ""; position: absolute; inset: 0; background: linear-gradient(90deg, rgba(4,4,7,.92), rgba(5,5,8,.62) 31%, transparent 69%), linear-gradient(180deg, rgba(3,3,5,.6), transparent 30%, transparent 50%, var(--bg) 100%) }
.intro h1 {
  font-size: clamp(64px, 7.9vw, 124px); letter-spacing: -.06em; line-height: 1.04; font-weight: 700;
  margin-left: -.045em; width: fit-content; padding-right: .06em;
  background: linear-gradient(175deg, #fff 38%, #e3e2e6 65%, #aaa9b2); -webkit-background-clip: text; background-clip: text; color: transparent;
}
.intro p:first-of-type { margin-top: 22px; font-size: clamp(19px, 1.6vw, 27px); color: #f3f3f5; line-height: 1.5; letter-spacing: .005em; font-weight: 400 }
.actions { display: flex; align-items: center; gap: 14px; margin: 34px 0 20px }
.pill {
  display: inline-flex; align-items: center; justify-content: center; gap: 8px;
  border-radius: 980px; padding: 13px 24px; font-size: 16px; font-weight: 500; line-height: 1.3;
  transition: background .25s var(--ease), transform .25s var(--ease), box-shadow .25s var(--ease);
}
.pill svg { width: 17px; height: 17px }
.pill-primary { background: #fff; color: #1d1d1f }
.pill-primary:hover { background: #e8e8ed }
.pill-glass {
  color: #fff; background: rgba(255,255,255,.10);
  -webkit-backdrop-filter: blur(20px) saturate(180%); backdrop-filter: blur(20px) saturate(180%);
  box-shadow: inset 0 0 0 1px rgba(255,255,255,.22);
}
.pill-glass:hover { background: rgba(255,255,255,.18) }
.pill:active { transform: scale(.97) }
.systems { display: flex; align-items: center; gap: 10px; font-size: 13px; color: rgba(255,255,255,.72); letter-spacing: .01em }
.systems i { width: 3px; height: 3px; border-radius: 50%; background: rgba(255,255,255,.45) }

/* Poster shelf — the posters themselves are the switcher */
.shelf {
  position: absolute; left: 0; right: 0; bottom: 5.5%;
  display: flex; flex-direction: column; align-items: center; gap: 18px;
}
.shelf-caption { display: flex; align-items: baseline; gap: 10px; min-height: 1.4em; transition: opacity .35s var(--ease) }
.shelf-caption b { font-size: 17px; font-weight: 600; letter-spacing: .01em }
.shelf-caption small { font-size: 14px; color: rgba(255,255,255,.62); letter-spacing: .04em; font-variant-numeric: tabular-nums }
.deck { display: flex; align-items: flex-end; justify-content: center; gap: clamp(12px, 1.4vw, 22px) }
.poster {
  position: relative; width: clamp(64px, 5.6vw, 88px); aspect-ratio: 2/3;
  border-radius: 10px; overflow: visible;
  opacity: .55; transform: translateY(0) scale(1);
  transition: transform .5s var(--ease), opacity .4s var(--ease), box-shadow .5s var(--ease);
  box-shadow: 0 8px 24px rgba(0,0,0,.45);
  border-radius: 10px;
}
.poster img { border-radius: 10px; object-fit: cover; width: 100%; height: 100%; aspect-ratio: 2/3 }
.poster:hover { opacity: .9; transform: translateY(-4px) }
.poster[aria-pressed=true] {
  opacity: 1; transform: translateY(-8px) scale(1.12);
  box-shadow: 0 0 0 2px #fff, 0 0 0 5px rgba(255,255,255,.18), 0 18px 36px rgba(0,0,0,.55);
}
.poster:focus-visible { outline-offset: 6px }

/* Preview chapters — everything visible, nothing hidden behind tabs */
.tour { padding: 128px 0 40px }
.tour-head { text-align: center; max-width: 820px; margin: 0 auto 20px }
.eyebrow { font-size: 19px; font-weight: 600; color: #f5f5f7; letter-spacing: .01em; margin-bottom: 10px }
.tour-head h2, .chapter h3, #download h2 { letter-spacing: -.045em; font-weight: 700; line-height: 1.08 }
.tour-head h2 { font-size: clamp(40px, 5.4vw, 76px) }
.chapter { padding: 84px 0 40px; text-align: center }
.chapter h3 { font-size: clamp(32px, 3.8vw, 56px) }
.chapter .sub { margin: 16px auto 0; max-width: 640px; font-size: clamp(17px, 1.5vw, 21px); color: var(--muted); line-height: 1.5 }
.devices { position: relative; padding-bottom: 3%; margin: 56px auto 0; text-align: left }
.devices button { cursor: zoom-in; box-shadow: 0 20px 45px rgba(0,0,0,.6), 0 0 0 1px rgba(255,255,255,.18); transition: transform .5s var(--ease), box-shadow .5s var(--ease) }
.devices button:hover { transform: translateY(-3px) }
.mac { width: 88%; position: relative; display: block; border-radius: 1.6% / 2.56%; overflow: hidden; border: 5px solid #202023 }
.mac:after, .phone:after { content: ""; position: absolute; inset: 0; border-radius: inherit; border: 1px solid rgba(255,255,255,.18); pointer-events: none }
.mac:after { border-color: rgba(68,48,21,.14) }
.traffic { display: flex; position: absolute; top: 1.7%; left: 1.4%; gap: .55%; width: 100% }
.traffic i { background: #ff605b; width: 1.02%; aspect-ratio: 1; border-radius: 50% }
.traffic i:nth-child(2) { background: #ffbd44 }
.traffic i:nth-child(3) { background: #00ca4e }
#sources .mac, .phone { background: #0a0b0e }
.expand {
  position: absolute; top: 12px; right: 12px; display: grid; place-items: center;
  width: 34px; height: 34px; border-radius: 50%; color: #fff;
  background: rgba(30,30,34,.55); -webkit-backdrop-filter: blur(20px) saturate(180%); backdrop-filter: blur(20px) saturate(180%);
  box-shadow: inset 0 0 0 1px rgba(255,255,255,.18);
  opacity: 0; transition: opacity .3s var(--ease);
}
.mac:is(:hover,:focus-visible) .expand { opacity: 1 }
.phone {
  position: absolute; bottom: 0; right: 1%; width: 23%;
  border-radius: 16% / 7.65%; overflow: hidden; padding: .54%;
  border: 2px solid #575651;
}
.phone img { border-radius: 14.5% / 6.7% }
.phone:before { content: ""; position: absolute; background: #000; width: 27%; height: 3.4%; left: 36.5%; top: 2.5%; border-radius: 30px }

dialog { padding: 0; border: none; max-width: 96vw; max-height: 96dvh; background: none; cursor: zoom-out }
dialog::backdrop { background: rgba(0,0,0,.88); -webkit-backdrop-filter: blur(12px); backdrop-filter: blur(12px) }
dialog img { max-height: 93dvh; border-radius: 14px; object-fit: contain }
dialog button {
  position: fixed; right: 2vw; top: 2vh; display: grid; place-items: center;
  width: 40px; height: 40px; border-radius: 50%; color: #fff;
  background: rgba(60,60,66,.6); -webkit-backdrop-filter: blur(20px) saturate(180%); backdrop-filter: blur(20px) saturate(180%);
  box-shadow: inset 0 0 0 1px rgba(255,255,255,.18);
}
html:has(dialog[open]) { overflow: hidden }

/* Download */
#download { display: grid; grid-template-columns: 43% 57%; padding: 120px 0 110px; margin-top: 60px; border-top: 1px solid var(--rule) }
#download h2 { font-size: clamp(36px, 4.4vw, 64px) }
#download p { margin: 20px 0; color: var(--muted); font-size: 18px }
.link-more { display: inline-flex; align-items: center; gap: 4px; font-size: 16px; color: #2997ff; transition: color .2s }
.link-more:hover { text-decoration: underline; text-underline-offset: 3px }
.link-more svg { width: 14px; height: 14px }
.downloads a { display: flex; align-items: center; justify-content: space-between; padding: 22px 0; border-bottom: 1px solid var(--rule); gap: 15px; transition: color .2s }
.downloads a:first-child { padding-top: 0 }
.downloads a:last-child { border-bottom: none }
.downloads b { font-size: 20px; font-weight: 600; letter-spacing: -.01em }
.downloads small { display: block; color: var(--muted); margin-top: 3px; font-size: 14px }
.dl-cta {
  display: inline-flex; align-items: center; gap: 6px; flex-shrink: 0;
  padding: 8px 16px; border-radius: 980px; font-size: 14px; font-weight: 500;
  color: #fff; background: rgba(255,255,255,.08); box-shadow: inset 0 0 0 1px rgba(255,255,255,.16);
  transition: background .25s var(--ease);
}
.downloads a:hover .dl-cta { background: #fff; color: #1d1d1f }
.dl-cta svg { width: 13px; height: 13px }

footer { display: flex; align-items: center; justify-content: space-between; padding: 28px 0 40px; font-size: 12px; color: var(--muted-2); border-top: 1px solid var(--rule) }
footer nav { font-size: 12px; color: var(--muted); gap: 26px }

@media (max-width: 1050px) { .wrap { width: 90% } #download { grid-template-columns: 45% 55% } }
@media (max-width: 800px) {
  .devices { padding-bottom: 8% }
  .mac { width: 92% }
  .phone { right: 0; width: 24%; border-width: 1px }
  #download { display: block; padding: 80px 0 70px }
  #download p { margin: 14px 0 }
  .downloads { margin-top: 36px }
  footer { flex-direction: column-reverse; gap: 14px }
}
@media (max-width: 740px) {
  header { height: 48px }
  .hero { min-height: clamp(720px, 100svh, 950px); padding: 0 0 236px; justify-content: flex-end }
  .intro { text-align: center }
  .scene { height: 64%; object-position: 85% center }
  .scene:nth-child(n+2) { left: 0; object-position: 52% center; -webkit-mask-image: none; mask-image: none }
  .scene:nth-child(3) { object-position: 71% center }
  .scene:nth-child(6) { object-position: 80% center }
  .stage:after { background: linear-gradient(rgba(6,6,9,.66), transparent 18%, transparent 28%, rgba(6,6,9,.67) 45%, var(--bg) 62%) }
  .intro h1 { font-size: min(16vw, 82px); margin: auto }
  .intro p:first-of-type { font-size: 17px; margin-top: 14px }
  .actions, .systems { justify-content: center }
  .actions { margin: 22px 0 15px; gap: 10px }
  .pill { padding: 12px 18px; font-size: 15px }
  .systems { font-size: 12px; gap: 8px }
  .shelf { bottom: max(22px, env(safe-area-inset-bottom)); gap: 14px }
  .deck { width: 100%; justify-content: space-between; max-width: 420px; gap: 0; padding: 0 4px }
  .poster { width: 13.4%; border-radius: 7px }
  .poster img { border-radius: 7px }
  .poster[aria-pressed=true] { transform: translateY(-5px) scale(1.1); box-shadow: 0 0 0 2px #fff, 0 0 0 4px rgba(255,255,255,.18), 0 12px 26px rgba(0,0,0,.55) }
  .shelf-caption b { font-size: 15px }
  .shelf-caption small { font-size: 13px }
  .tour { padding-top: 76px }
  .chapter { padding: 52px 0 24px }
  .devices { margin-top: 32px; padding: 0; display: flex; flex-direction: column-reverse; align-items: center; gap: 24px }
  .mac { width: 100%; border-width: 3px }
  .phone { position: relative; width: min(72%, 250px); padding: 4px; border-width: 2px }
  .downloads b { font-size: 17px }
  .downloads small { font-size: 12px }
  .dl-cta { padding: 7px 12px; font-size: 13px }
  nav { gap: 18px }
}
@media (max-width: 420px) {
  header nav a:first-child { display: none }
}
@media (prefers-reduced-motion: reduce) {
  :root { scroll-behavior: auto }
  *, *::before, *::after { transition: none !important; animation: none !important }
  .scene, .poster { transform: none !important }
}
@supports (animation-timeline: view()) {
  @media (prefers-reduced-motion: no-preference) {
    .devices { animation: reveal both linear; animation-timeline: view(); animation-range: entry 0% entry 70% }
    @keyframes reveal { from { transform: translateY(42px) scale(.95); opacity: .55 } to { transform: none; opacity: 1 } }
  }
}
body { overflow-x: clip }
  </style>
</head>
<body>
  <div class="topbar" id="topbar">
    <header class="wrap">
      <a class="brand" href="#"><img src="/media/icon.png" width="26" height="26" alt="">Open Filmly</a>
      <nav aria-label="主导航">
        <a href="#preview">界面预览</a>
        <a href="#download">下载</a>
        <a href="/support">技术支持</a>
        <a class="github" href="https://github.com/doctoroyy/open-filmly" aria-label="GitHub 仓库"><svg aria-hidden="true" viewBox="0 0 24 24"><path fill="currentColor" d="M12 .6a11.7 11.7 0 0 0-3.7 22.8c.58.11.8-.25.8-.56v-2.18c-3.26.71-3.95-1.38-3.95-1.38-.53-1.35-1.3-1.71-1.3-1.71-1.06-.73.08-.71.08-.71 1.18.08 1.8 1.21 1.8 1.21 1.04 1.79 2.74 1.27 3.41.97.11-.76.41-1.27.75-1.56-2.61-.3-5.35-1.3-5.35-5.79 0-1.28.46-2.33 1.21-3.15-.12-.3-.52-1.49.12-3.11 0 0 .99-.32 3.22 1.2a11.2 11.2 0 0 1 5.86 0c2.23-1.52 3.21-1.2 3.21-1.2.64 1.62.24 2.81.12 3.11.75.82 1.21 1.87 1.21 3.15 0 4.5-2.74 5.49-5.36 5.78.42.37.8 1.09.8 2.19v3.18c0 .31.21.68.81.56A11.7 11.7 0 0 0 12 .6Z"/></svg><span>GitHub</span></a>
      </nav>
    </header>
  </div>

  <main class="wrap">
    <section class="hero">
      <div class="stage" aria-hidden="true">
        <img class="scene selected" src="/media/scene-interstellar.jpg" fetchpriority="high" alt="">
        <img class="scene" src="/media/scene-dune2.jpg" fetchpriority="low" alt="">
        <img class="scene" src="/media/scene-mood.jpg" fetchpriority="low" alt="">
        <img class="scene" src="/media/scene-severance.jpg" fetchpriority="low" alt="">
        <img class="scene" src="/media/scene-spirited.jpg" fetchpriority="low" alt="">
        <img class="scene" src="/media/scene-breakingbad.jpg" fetchpriority="low" alt="">
      </div>
      <div class="intro">
        <h1>Open Filmly</h1>
        <p>你的私人影院。<br>本地与 NAS 片库，打开就能接着看。</p>
        <div class="actions">
          <a class="pill pill-primary" href="https://apps.apple.com/us/app/open-filmly/id6836397538"><svg aria-hidden="true" viewBox="0 0 24 24" fill="currentColor"><path d="M16.37 12.78c-.03-2.6 2.12-3.85 2.22-3.91-1.21-1.77-3.09-2.01-3.76-2.04-1.6-.16-3.12.94-3.93.94-.81 0-2.06-.92-3.39-.89-1.74.03-3.35 1.01-4.25 2.57-1.81 3.14-.46 7.79 1.3 10.34.86 1.25 1.89 2.65 3.24 2.6 1.3-.05 1.79-.84 3.36-.84 1.57 0 2.01.84 3.39.81 1.4-.02 2.29-1.27 3.14-2.53.99-1.45 1.4-2.85 1.42-2.92-.03-.01-2.72-1.04-2.74-4.13ZM13.8 5.2c.72-.87 1.2-2.08 1.07-3.28-1.03.04-2.28.69-3.02 1.55-.66.77-1.24 2-1.09 3.18 1.15.09 2.32-.58 3.04-1.45Z"/></svg>App Store 下载</a>
          <a class="pill pill-glass" href="#download">其他平台</a>
        </div>
        <p class="systems">iOS <i></i> iPadOS <i></i> macOS <i></i> Windows <i></i> Android</p>
      </div>

      <div class="shelf" role="region" aria-roledescription="海报切换" aria-label="示例片库海报，点击海报或左右滑动切换背景">
        <p class="shelf-caption" aria-live="polite" aria-atomic="true"><b>星际穿越</b><small>2014</small></p>
        <div class="deck">
          <button class="poster" aria-pressed="true" data-title="星际穿越" data-year="2014" aria-label="切换至星际穿越"><img src="/media/poster-interstellar.jpg" alt="星际穿越" width="500" height="750" draggable="false"></button>
          <button class="poster" aria-pressed="false" data-title="沙丘2" data-year="2024" aria-label="切换至沙丘2"><img src="/media/poster-dune2.jpg" alt="沙丘2" width="500" height="741" draggable="false"></button>
          <button class="poster" aria-pressed="false" data-title="花样年华" data-year="2000" aria-label="切换至花样年华"><img src="/media/poster-mood.jpg" alt="花样年华" width="500" height="750" draggable="false"></button>
          <button class="poster" aria-pressed="false" data-title="人生切割术" data-year="2022" aria-label="切换至人生切割术"><img src="/media/poster-severance.jpg" alt="人生切割术" width="500" height="750" draggable="false"></button>
          <button class="poster" aria-pressed="false" data-title="千与千寻" data-year="2001" aria-label="切换至千与千寻"><img src="/media/poster-spirited.jpg" alt="千与千寻" width="500" height="750" draggable="false"></button>
          <button class="poster" aria-pressed="false" data-title="绝命毒师" data-year="2008" aria-label="切换至绝命毒师"><img src="/media/poster-breakingbad.jpg" alt="绝命毒师" width="500" height="750" draggable="false"></button>
        </div>
      </div>
    </section>

    <section id="preview" class="tour">
      <div class="tour-head">
        <h2>界面预览</h2>
      </div>

      <figure class="chapter" id="library">
        <h3>媒体库</h3>
        <figcaption class="sub">自动补齐海报和简介，电影、剧集分开排。</figcaption>
        <div class="devices">
          <button class="mac" aria-label="放大 macOS 媒体库截图">
            <img src="/media/shot-library-mac.webp" alt="Open Filmly 的 Mac 媒体库" width="1800" height="1330" loading="lazy">
            <span class="expand"><svg aria-hidden="true" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><path d="M4 10V4h6M14 4h6v6M20 14v6h-6M10 20H4v-6"/></svg></span>
          </button>
          <button class="phone" aria-label="放大 iPhone 媒体库截图">
            <img src="/media/shot-library-iphone.webp" alt="Open Filmly 的 iPhone 媒体库" width="828" height="1800" loading="lazy">
          </button>
        </div>
      </figure>

      <figure class="chapter" id="detail">
        <h3>影片详情</h3>
        <figcaption class="sub">按季选集，开播前可以先翻翻剧情简介和演员表。</figcaption>
        <div class="devices">
          <button class="mac" aria-label="放大 macOS 影片详情截图">
            <img src="/media/shot-detail-mac.webp" alt="Open Filmly 的 Mac 影片详情" width="1800" height="1330" loading="lazy">
            <span class="expand"><svg aria-hidden="true" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><path d="M4 10V4h6M14 4h6v6M20 14v6h-6M10 20H4v-6"/></svg></span>
          </button>
          <button class="phone" aria-label="放大 iPhone 影片详情截图">
            <img src="/media/shot-detail-iphone.webp" alt="Open Filmly 的 iPhone 影片详情" width="828" height="1800" loading="lazy">
          </button>
        </div>
      </figure>

      <figure class="chapter" id="sources">
        <h3>文件源</h3>
        <figcaption class="sub">添加本地文件夹，或直连 NAS（SMB）、WebDAV、Emby 和 Jellyfin。</figcaption>
        <div class="devices">
          <button class="mac" aria-label="放大 macOS 文件源截图">
            <span class="traffic"><i></i><i></i><i></i></span>
            <img src="/media/shot-sources-mac.webp" alt="Open Filmly 的 Mac 文件源" width="1920" height="1200" loading="lazy">
            <span class="expand"><svg aria-hidden="true" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><path d="M4 10V4h6M14 4h6v6M20 14v6h-6M10 20H4v-6"/></svg></span>
          </button>
          <button class="phone" aria-label="放大 iPhone 文件源截图">
            <img src="/media/shot-sources-iphone.webp" alt="Open Filmly 的 iPhone 文件源" width="828" height="1800" loading="lazy">
          </button>
        </div>
      </figure>

      <dialog aria-label="截图大图"><button aria-label="关闭大图"><svg aria-hidden="true" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><path d="m6 6 12 12M18 6 6 18"/></svg></button><img alt=""></dialog>
    </section>

    <section id="download">
      <div>
        <h2>下载 Open Filmly</h2>
        <p>无需注册，自备片源即可播放。<br>播放和片库管理免费，Filmly AI Pro 可选购。</p>
        <a class="link-more" href="https://github.com/doctoroyy/open-filmly/releases">查看历史版本 <svg aria-hidden="true" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="m9 5 7 7-7 7"/></svg></a>
      </div>
      <div class="downloads">
        <a href="https://apps.apple.com/us/app/open-filmly/id6836397538"><span><b>iPhone / iPad</b><small>iOS 17 或 iPadOS 17 起 · 暂未在中国大陆上架</small></span><span class="dl-cta">App Store<svg aria-hidden="true" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M6 18 18 6M6 6h12v12"/></svg></span></a>
        <a href="https://github.com/doctoroyy/open-filmly/releases/download/v1.0.0/Open-Filmly-v1.0.0-macos.dmg"><span><b>macOS</b><small>v1.0.0 · DMG</small></span><span class="dl-cta">下载 Mac 版<svg aria-hidden="true" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M6 18 18 6M6 6h12v12"/></svg></span></a>
        <a href="https://github.com/doctoroyy/open-filmly/releases/download/v1.0.0/Open-Filmly-v1.0.0-windows-x64.zip"><span><b>Windows</b><small>v1.0.0 · x64 · ZIP</small></span><span class="dl-cta">下载 Windows 版<svg aria-hidden="true" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M6 18 18 6M6 6h12v12"/></svg></span></a>
        <a href="https://github.com/doctoroyy/open-filmly#native-android"><span><b>Android</b><small>Android 8.0 及以上 · 需自行构建</small></span><span class="dl-cta">查看构建说明<svg aria-hidden="true" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M6 18 18 6M6 6h12v12"/></svg></span></a>
      </div>
    </section>
  </main>

  <footer class="wrap">
    <span>© 2026 Open Filmly</span>
    <nav aria-label="信息与帮助">
      <a href="/support">技术支持</a>
      <a href="/privacy">隐私政策</a>
      <a href="/terms">使用条款</a>
      <a href="/licenses">开源许可</a>
    </nav>
  </footer>

<script>
(function () {
  const posters = [...document.querySelectorAll(".poster")];
  const scenes = [...document.querySelectorAll(".scene")];
  const caption = document.querySelector(".shelf-caption");
  const reduce = matchMedia("(prefers-reduced-motion: reduce)").matches;
  let active = 0;
  let timer = null;

  function select(index, user) {
    active = (index + posters.length) % posters.length;
    posters.forEach((poster, i) => poster.setAttribute("aria-pressed", String(active === i)));
    scenes.forEach((scene, i) => scene.classList.toggle("selected", active === i));
    const { title, year } = posters[active].dataset;
    caption.querySelector("b").textContent = title;
    caption.querySelector("small").textContent = year;
    if (user) restart();
  }
  posters.forEach((poster, i) => poster.addEventListener("click", () => select(i, true)));

  // Keyboard arrows switch posters while the hero is on screen.
  addEventListener("keydown", (event) => {
    if (event.key !== "ArrowRight" && event.key !== "ArrowLeft") return;
    if (document.querySelector("dialog[open]")) return;
    const hero = document.querySelector(".hero").getBoundingClientRect();
    if (hero.bottom < 80) return;
    event.preventDefault();
    select(active + (event.key === "ArrowRight" ? 1 : -1), true);
  });

  // Swipe on the hero.
  const hero = document.querySelector(".hero");
  let start = null;
  hero.addEventListener("touchstart", (e) => { start = e.touches[0]; }, { passive: true });
  hero.addEventListener("touchend", (e) => {
    if (!start) return;
    const dx = start.clientX - e.changedTouches[0].clientX;
    const dy = start.clientY - e.changedTouches[0].clientY;
    if (Math.abs(dx) > Math.max(40, Math.abs(dy))) select(active + Math.sign(dx), true);
    start = null;
  }, { passive: true });

  // Gentle auto-advance, like Apple product galleries; pauses on hover and when hidden.
  function restart() {
    clearInterval(timer);
    if (reduce) return;
    timer = setInterval(() => { if (!document.hidden) select(active + 1); }, 6000);
  }
  hero.addEventListener("mouseenter", () => clearInterval(timer));
  hero.addEventListener("mouseleave", restart);
  restart();

  const topbar = document.getElementById("topbar");
  const onScroll = () => topbar.classList.toggle("scrolled", scrollY > 12);
  addEventListener("scroll", onScroll, { passive: true });
  onScroll();

  const dialog = document.querySelector("dialog");
  const zoomed = dialog.querySelector("img");
  document.querySelectorAll(".devices button").forEach((screen) => {
    screen.addEventListener("click", () => {
      const image = screen.querySelector("img");
      zoomed.src = image.src;
      zoomed.alt = image.alt;
      dialog.showModal();
    });
  });
  dialog.addEventListener("click", () => dialog.close());
})();
</script>
</body>
</html>
`;
const MEDIA_EMBEDDED = {};
const MEDIA_REMOTE = {
  "icon.png": "https://raw.githubusercontent.com/doctoroyy/open-filmly/main/docs/badges/open-filmly-app-icon.png",
  "shot-library-mac.webp": "https://raw.githubusercontent.com/doctoroyy/open-filmly/main/docs/screenshots/home.png",
  "shot-library-iphone.webp": "https://raw.githubusercontent.com/doctoroyy/open-filmly/main/docs/screenshots/ios-home.png",
  "shot-detail-mac.webp": "https://raw.githubusercontent.com/doctoroyy/open-filmly/main/docs/screenshots/tv-detail.png",
  "shot-detail-iphone.webp": "https://raw.githubusercontent.com/doctoroyy/open-filmly/main/docs/screenshots/ios-tv-detail.png",
  "shot-sources-mac.webp": "https://raw.githubusercontent.com/doctoroyy/open-filmly/main/native/store-assets/screenshots/macos/05_macos_sources.png",
  "shot-sources-iphone.webp": "https://raw.githubusercontent.com/doctoroyy/open-filmly/main/native/store-assets/screenshots/ios-6.3/06_ios_sources.png",
  "scene-interstellar.jpg": "https://image.tmdb.org/t/p/w1920/8sNiAPPYU14PUepFNeSNGUTiHW.jpg",
  "scene-dune2.jpg": "https://image.tmdb.org/t/p/w1920/24Ov8wnusgnzXwjV1eDm0Lzo5da.jpg",
  "scene-mood.jpg": "https://image.tmdb.org/t/p/w1920/ffQFnAUm2Uu4RU0nijpjPRf9TBT.jpg",
  "scene-severance.jpg": "https://image.tmdb.org/t/p/w1920/ixgFmf1X59PUZam2qbAfskx2gQr.jpg",
  "scene-spirited.jpg": "https://image.tmdb.org/t/p/w1920/mSDsSDwaP3E7dEfUPWy4J0djt4O.jpg",
  "scene-breakingbad.jpg": "https://image.tmdb.org/t/p/w1920/tsRy63Mu5cu8etL1X7ZLyf7UP1M.jpg",
  "poster-interstellar.jpg": "https://image.tmdb.org/t/p/w500/yQvGrMoipbRoddT0ZR8tPoR7NfX.jpg",
  "poster-dune2.jpg": "https://image.tmdb.org/t/p/w500/aYKyogZGZmrdn5QdEzPvViBkkVZ.jpg",
  "poster-mood.jpg": "https://image.tmdb.org/t/p/w500/8BgGbbWiLNhPtkMkN0gGTnbtvBv.jpg",
  "poster-breakingbad.jpg": "https://image.tmdb.org/t/p/w500/anFx9aTOOYqgS3v7x3R84Kz67ly.jpg",
  "poster-severance.jpg": "https://image.tmdb.org/t/p/w500/pPHpeI2X1qEd1CS1SeyrdhZ4qnT.jpg",
  "poster-spirited.jpg": "https://image.tmdb.org/t/p/w500/azpS314YSawdlLpGH5pynXJEDor.jpg"
};
function b64ToBytes(b64) {
  const bin = atob(b64);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}
async function mediaResponse(name, request) {
  if (MEDIA_EMBEDDED[name]) {
    const [ct, b64] = MEDIA_EMBEDDED[name];
    return new Response(b64ToBytes(b64), { status: 200, headers: { "content-type": ct, "cache-control": "public, max-age=604800", "x-content-type-options": "nosniff" } });
  }
  const source = MEDIA_REMOTE[name];
  if (!source) return null;
  const cache = caches.default;
  const cacheKey = new Request(new URL(request.url).origin + "/media/" + name, { method: "GET" });
  const hit = await cache.match(cacheKey);
  if (hit) return hit;
  const upstream = await fetch(source, { cf: { cacheEverything: true, cacheTtl: 604800 } });
  if (!upstream.ok) return new Response("Image unavailable", { status: 502 });
  const response = new Response(upstream.body, { status: 200, headers: { "content-type": upstream.headers.get("content-type") || "image/jpeg", "cache-control": "public, max-age=604800", "x-content-type-options": "nosniff" } });
  await cache.put(cacheKey, response.clone());
  return response;
}


// ---- Latest GitHub release downloads (added 2026-12-27) ----
// The download buttons used to be hard-coded to the v1.0.0 assets, and Android
// pointed at the build instructions. They are now resolved from the GitHub
// Releases API on each homepage request (cached for 5 minutes), so a newly
// published release shows up on the site without redeploying.
const RELEASES_API = "https://api.github.com/repos/doctoroyy/open-filmly/releases?per_page=30";
const RELEASES_CACHE_KEY = "https://filmly.doctoroyy.net/__internal/github-releases.json";
const RELEASES_TTL_SECONDS = 300;
const RELEASES_PAGE = "https://github.com/doctoroyy/open-filmly/releases";

const DL_FALLBACK = {
  mac: { href: "https://github.com/doctoroyy/open-filmly/releases/download/v1.0.0/Open-Filmly-v1.0.0-macos.dmg", small: "v1.0.0 · DMG", cta: "下载 Mac 版" },
  win: { href: "https://github.com/doctoroyy/open-filmly/releases/download/v1.0.0/Open-Filmly-v1.0.0-windows-x64.zip", small: "v1.0.0 · x64 · ZIP", cta: "下载 Windows 版" },
  android: { href: "https://github.com/doctoroyy/open-filmly#native-android", small: "Android 8.0 及以上 · 需自行构建", cta: "查看构建说明" }
};

function dlEscape(value) {
  return String(value).replace(/&/g, "&amp;").replace(/"/g, "&quot;").replace(/</g, "&lt;").replace(/>/g, "&gt;");
}
__name(dlEscape, "dlEscape");

function dlFormatSize(bytes) {
  if (!bytes || bytes <= 0) return "";
  const mb = bytes / (1024 * 1024);
  return mb >= 10 ? Math.round(mb) + " MB" : mb.toFixed(1) + " MB";
}
__name(dlFormatSize, "dlFormatSize");

function dlExt(name) {
  const m = /\.([a-z0-9]+)$/i.exec(name);
  return m ? m[1].toUpperCase() : "";
}
__name(dlExt, "dlExt");

// Pick the best asset for a platform across releases, newest release first.
// releases must already be sorted newest-first and exclude drafts.
function dlPick(releases, platform) {
  for (const rel of releases) {
    const assets = (rel.assets || []).filter((a) => a && typeof a.name === "string" && a.browser_download_url);
    let candidates = [];
    if (platform === "mac") {
      candidates = assets.filter((a) => /\.dmg$/i.test(a.name) && !/android|windows|linux/i.test(a.name));
      candidates.sort((a, b) => (/arm64|aarch64|universal/i.test(b.name) ? 1 : 0) - (/arm64|aarch64|universal/i.test(a.name) ? 1 : 0));
    } else if (platform === "win") {
      const win = assets.filter((a) => /win/i.test(a.name) && /\.(zip|exe|msi|msix)$/i.test(a.name));
      const rank = (n) => (/\.zip$/i.test(n) ? 0 : /\.exe$/i.test(n) ? 1 : /\.msi$/i.test(n) ? 2 : 3);
      candidates = win.sort((a, b) => rank(a.name) - rank(b.name));
    } else if (platform === "android") {
      // Direct .apk files win over the CI-produced "*-android-apks.zip" bundle.
      // Priority: signed release .apk > debug .apk (debug-signed, installable)
      // > unsigned release .apk (cannot be installed directly) > android*.zip.
      const apks = assets.filter((a) => /\.apk$/i.test(a.name));
      const apkRank = (n) => (/unsigned/i.test(n) ? 20 : /debug/i.test(n) ? 10 : 0) + (/universal/i.test(n) ? 0 : /arm64|aarch64/i.test(n) ? 1 : /armeabi/i.test(n) ? 3 : /x86/i.test(n) ? 4 : 2);
      apks.sort((a, b) => apkRank(a.name) - apkRank(b.name));
      const zips = assets.filter((a) => /\.zip$/i.test(a.name) && /android/i.test(a.name));
      zips.sort((a, b) => (/debug/i.test(a.name) ? 1 : 0) - (/debug/i.test(b.name) ? 1 : 0));
      candidates = apks.concat(zips);
    }
    if (candidates.length) return { release: rel, asset: candidates[0] };
  }
  return null;
}
__name(dlPick, "dlPick");

async function dlLoadReleases() {
  const cache = caches.default;
  const key = new Request(RELEASES_CACHE_KEY, { method: "GET" });
  try {
    const hit = await cache.match(key);
    if (hit) return await hit.json();
  } catch (e) {}
  const upstream = await fetch(RELEASES_API, {
    headers: { "user-agent": "open-filmly-site", "accept": "application/vnd.github+json" },
    cf: { cacheTtl: RELEASES_TTL_SECONDS, cacheEverything: true }
  });
  if (!upstream.ok) throw new Error("GitHub releases API " + upstream.status);
  const data = await upstream.json();
  if (!Array.isArray(data)) throw new Error("Unexpected releases payload");
  const slim = data.filter((r) => r && !r.draft).map((r) => ({
    tag_name: r.tag_name,
    prerelease: !!r.prerelease,
    published_at: r.published_at || r.created_at,
    assets: (r.assets || []).map((a) => ({ name: a.name, size: a.size, browser_download_url: a.browser_download_url }))
  }));
  try {
    await cache.put(key, new Response(JSON.stringify(slim), { headers: { "content-type": "application/json", "cache-control": "public, max-age=" + RELEASES_TTL_SECONDS } }));
  } catch (e) {}
  return slim;
}
__name(dlLoadReleases, "dlLoadReleases");

function dlDescribe(pick, platform) {
  const name = pick.asset.name;
  const tag = pick.release.tag_name || "";
  const size = dlFormatSize(pick.asset.size);
  const parts = [tag];
  if (platform === "win" && /x64|x86_64|amd64/i.test(name)) parts.push("x64");
  if (platform === "win" && /arm64|aarch64/i.test(name)) parts.push("arm64");
  if (platform === "mac" && /arm64|aarch64/i.test(name)) parts.push("Apple 芯片");
  if (platform === "android" && /\.zip$/i.test(name)) parts.push("APK 压缩包");
  else parts.push(dlExt(name));
  if (size) parts.push(size);
  const cta = platform === "mac" ? "下载 Mac 版" : platform === "win" ? "下载 Windows 版" : "下载 Android 版";
  return { href: pick.asset.browser_download_url, small: parts.filter(Boolean).join(" · "), cta };
}
__name(dlDescribe, "dlDescribe");

async function renderHomeHtml() {
  let releases = null;
  try {
    releases = await dlLoadReleases();
  } catch (e) {
    releases = null;
  }
  if (!releases) return HOME_HTML;
  const sorted = releases.slice().sort((a, b) => {
    // Stable releases before prereleases, then newest first.
    if (!!a.prerelease !== !!b.prerelease) return a.prerelease ? 1 : -1;
    return String(b.published_at || "").localeCompare(String(a.published_at || ""));
  });
  let html = HOME_HTML;
  for (const platform of ["mac", "win", "android"]) {
    const fb = DL_FALLBACK[platform];
    const pick = dlPick(sorted, platform);
    if (!pick) continue;
    const d = dlDescribe(pick, platform);
    const from = '<a href="' + fb.href + '"><span><b>' + (platform === "mac" ? "macOS" : platform === "win" ? "Windows" : "Android") + '</b><small>' + fb.small + '</small></span><span class="dl-cta">' + fb.cta;
    const to = '<a href="' + dlEscape(d.href) + '"><span><b>' + (platform === "mac" ? "macOS" : platform === "win" ? "Windows" : "Android") + '</b><small>' + dlEscape(d.small) + '</small></span><span class="dl-cta">' + d.cta;
    if (html.includes(from)) html = html.replace(from, to);
  }
  return html;
}
__name(renderHomeHtml, "renderHomeHtml");

var index_default = {
  async fetch(request) {
    const url = new URL(request.url);
    const cleanPath = url.pathname.replace(/\/+$/, "") || "/";
    if (cleanPath.startsWith("/media/")) {
      const media = await mediaResponse(cleanPath.slice("/media/".length), request);
      if (media) return media;
      return new Response("Not found", { status: 404 });
    }
    if (cleanPath === "/favicon.ico") {
      return Response.redirect(new URL("/media/icon.png", url).toString(), 302);
    }
    if (cleanPath === "/") {
      return new Response(await renderHomeHtml(), {
        status: 200,
        headers: { "content-type": "text/html; charset=utf-8", "cache-control": "public, max-age=300" }
      });
    }
    if (cleanPath.startsWith("/posters/")) {
      const poster = await posterResponse(cleanPath.slice("/posters/".length), request);
      if (poster) return poster;
      return new Response("Not found", { status: 404 });
    }
    if (cleanPath === "/health") {
      return new Response(JSON.stringify({ ok: true, service: "open-filmly-site" }), {
        status: 200,
        headers: { "content-type": "application/json; charset=utf-8" }
      });
    }
    if (!Object.prototype.hasOwnProperty.call(PAGES, cleanPath) && cleanPath !== "/") {
      return new Response(HOME_HTML, {
        status: 404,
        headers: { "content-type": "text/html; charset=utf-8" }
      });
    }
    return new Response(renderPage(cleanPath), {
      status: 200,
      headers: {
        "content-type": "text/html; charset=utf-8",
        "cache-control": "public, max-age=300"
      }
    });
  }
};
export {
  index_default as default
};

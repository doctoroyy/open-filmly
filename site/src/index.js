// Open Filmly 官方支持、隐私政策、服务条款与开源许可站点（Cloudflare Worker）

const PAGES = {
  "/": {
    titleZh: "Open Filmly — 个人本地与 NAS 影院",
    titleEn: "Open Filmly — Personal Local & NAS Cinema",
    badge: "OPEN FILMLY",
    h1Zh: "安静纯粹的个人影院",
    h1En: "Your Quiet Personal Cinema",
    leadZh: "面向 iOS、macOS、Android 与 Windows 的本地优先多端媒体中心，原生直连本地目录、SMB/NAS、WebDAV、Emby 与 Jellyfin。",
    leadEn: "A local-first cinema player across iOS, macOS, Android, and Windows with direct SMB/NAS, WebDAV, Emby, Jellyfin, and local folder playback.",
    bodyHtml: `
      <div class="grid">
        <a class="card link-card" href="/privacy">
          <div class="card-title">隐私政策 · Privacy Policy</div>
          <p class="muted">本地优先零收集架构，详细说明媒体元数据、BYOK AI 接口与购买记录的隐私边界。</p>
        </a>
        <a class="card link-card" href="/terms">
          <div class="card-title">使用条款 · Terms of Use (EULA)</div>
          <p class="muted">个人合法影音播放许可条款、Filmly AI Pro 一次性买断授权与责任边界。</p>
        </a>
        <a class="card link-card" href="/support">
          <div class="card-title">技术支持 · Support</div>
          <p class="muted">SMB / WebDAV / Emby 接入指引、macOS 沙盒旧库迁移说明与开发者联系渠道。</p>
        </a>
        <a class="card link-card" href="/licenses">
          <div class="card-title">开源许可 · Open Source Licenses</div>
          <p class="muted">VLCKit / LibVLC / FFmpeg (LGPL v2.1+)、Noto Sans SC、SQLite 与第三方组件声明。</p>
        </a>
      </div>
      <section class="card">
        <h2>设计原则 · Core Principles</h2>
        <ul>
          <li><strong>100% 本地数据库：</strong>影音索引、观看历史、收藏状态与 SMB/API 密钥仅保存在您设备的加密容器或系统钥匙串中，开发者不设后台账号与云端库。</li>
          <li><strong>自由直连自有资源：</strong>不内置任何第三方影视内容源，仅播放您本人设备或私有服务器中的媒体文件。</li>
          <li><strong>可选 AI 伴看与整理（BYOK）：</strong>Filmly Agent 与字幕伴看完全可选；启用后请求直接由客户端使用您填写的 API Key 发往您选定的服务商。</li>
        </ul>
      </section>
    `
  },
  "/privacy": {
    titleZh: "隐私政策 — Open Filmly",
    titleEn: "Privacy Policy — Open Filmly",
    badge: "PRIVACY POLICY",
    h1Zh: "隐私政策 · Privacy Policy",
    h1En: "Privacy Policy",
    leadZh: "生效日期：2026 年 11 月 28 日 · 最后更新：2026 年 11 月 28 日",
    leadEn: "Effective Date: November 28, 2026 · Contact: doctor.oyy@gmail.com",
    bodyHtml: `
      <section class="card">
        <h2>1. 核心承诺：不收集、不追踪、不上传个人片库</h2>
        <p>Open Filmly（以下简称「本应用」）采用纯本地优先架构。<strong>我们不收集、不存储、不出售、不向任何广告或数据经纪商传输您的个人身份信息、媒体文件名、观看记录、本地文件路径或私有服务器凭证。</strong>本应用内不包含任何第三方统计分析或广告跟踪 SDK。</p>
        <p class="en">Open Filmly is designed with a strict local-first architecture. We do not collect, store, sell, or share your personal data, media library contents, watch history, or credentials with any developer servers or third-party analytics/advertising SDKs.</p>
      </section>
      <section class="card">
        <h2>2. 本地存储的数据类型与安全保护</h2>
        <ul>
          <li><strong>媒体索引与播放状态：</strong>影片元信息、播放进度、收藏列表、目录配置均保存在您本地设备的应用沙盒 SQLite 数据库（<code>open_filmly.db</code>）内。</li>
          <li><strong>敏感凭据（密码与 API Keys）：</strong>SMB/WebDAV/Emby 登录密码、TMDB API Key 及第三方 AI 服务密钥，在 Apple 设备上存储于系统安全区域，在 Android 上通过 Android Keystore（AES-256-GCM）加密存储，在 Windows 上使用 Windows DPAPI 加密保护。</li>
          <li><strong>本地文件夹授权书签：</strong>在 macOS 与移动端通过系统选择器授权的本地目录仅以 Security-Scoped Bookmark 或系统 URI 权限形式保存在本机。</li>
        </ul>
      </section>
      <section class="card">
        <h2>3. 由用户主动发起的第三方网络通信</h2>
        <p>仅在您显式配置并触发相应功能时，客户端才会直接向目标服务器发起网络请求：</p>
        <ul>
          <li><strong>您自己的媒体存储源：</strong>本地目录、局域网/公网 SMB、WebDAV、Emby 或 Jellyfin 服务器（完全由您填写地址与凭证，支持 HTTP/HTTPS 私有部署）。</li>
          <li><strong>TMDB 元数据与海报刮削（可选）：</strong>当您填写自己的 TMDB API Key 并执行刮削时，本应用仅向 <code>api.themoviedb.org</code>（或您指定的自定义镜像地址）发送影片标题/年份以检索公开海报与演职员资料。</li>
          <li><strong>崩溃与错误诊断上报（Sentry，可关闭）：</strong>为定位崩溃、错误与卡顿问题，本应用内置开发者的 Sentry 诊断上报地址，默认会向 Sentry（<code>sentry.io</code>）发送匿名的崩溃堆栈、错误与卡顿摘要。上报前会自动脱敏 URL 中的账号密码以及 token、API Key 等敏感参数；这些数据不与您的身份关联，也不用于追踪。您可以随时在「设置 → 诊断与错误上报」关闭「自动上报崩溃与卡顿 (Sentry)」，关闭后不会发送任何诊断数据；也可以填写您自己的 Sentry DSN。</li>
          <li><strong>第三方 AI 服务 / BYOK（可选）：</strong>使用 Filmly Agent 或播放器 AI 字幕伴看功能前，本应用会弹出明确的知情授权确认。获得您同意后，您的提问文本与相关场景所需的片库/字幕摘录会使用您自带的 API Key 直接发送给您自行选择的服务商（如 Google Gemini、OpenAI、Anthropic、DeepSeek、Ollama 本地模型等），相关隐私受对应服务商隐私条款约束。</li>
        </ul>
      </section>
      <section class="card">
        <h2>4. 应用内购买与商店交易</h2>
        <p>在 iOS App Store、macOS App Store 与 Google Play 内购买 <em>Filmly AI Pro</em> 时，所有付款流程与票据校验均由 Apple StoreKit 2 或 Google Play Billing 独立处理。开发者无法访问您的银行卡、账单地址或付款账号。</p>
      </section>
      <section class="card">
        <h2>5. 数据管理、导出与彻底删除</h2>
        <ul>
          <li>您可随时在「设置 → 数据迁移」中导出完整本地数据库备份（<code>.sqlite</code>）。</li>
          <li>您可在「文件源」「设置」「AI 服务」中随时清除全部本地库缓存、凭据或会话记录；卸载应用（并在 macOS 删除应用容器/支持目录）即可从设备彻底移除所有本地数据。</li>
        </ul>
      </section>
      <section class="card">
        <h2>6. 儿童隐私与联系方式</h2>
        <p>本应用不面向 13 周岁以下儿童定向收集个人信息。如您对本隐私政策有任何疑问，请通过邮件联系我们：<a href="mailto:doctor.oyy@gmail.com">doctor.oyy@gmail.com</a>。</p>
      </section>
    `
  },
  "/terms": {
    titleZh: "使用条款与 EULA — Open Filmly",
    titleEn: "Terms of Use & EULA — Open Filmly",
    badge: "TERMS OF USE / EULA",
    h1Zh: "使用条款 · Terms of Use (EULA)",
    h1En: "Terms of Use & End-User License",
    leadZh: "适用于 Open Filmly iOS / macOS / Android / Windows 客户端",
    leadEn: "Applies to Open Filmly across iOS, macOS, Android, and Windows",
    bodyHtml: `
      <section class="card">
        <h2>1. 许可范围与合法使用</h2>
        <p>Open Filmly 是一款本地与私有网络多媒体播放与管理工具。您被授予个人的、不可转让、非独占的使用许可。<strong>本应用不提供、不内置、也不推广任何第三方受版权保护的影视资源。</strong>您必须确保所添加与播放的视频、音频与字幕文件均拥有合法访问与观看权限。</p>
      </section>
      <section class="card">
        <h2>2. Filmly AI Pro 一次性买断与恢复购买</h2>
        <ul>
          <li>核心本地播放器、SMB/WebDAV/Emby/Jellyfin 接入与基础媒体库管理功能免费可用（Windows 免费预览期开放完整体验）。</li>
          <li>Apple iOS/macOS 及 Google Play 版本的「Filmly AI Pro」为<strong>一次性买断（Non-Consumable）</strong>项目，不包含自动续费订阅。</li>
          <li>同一 Apple ID 或 Google 账号下的对应平台设备可通过应用内「恢复购买」按钮免费重新激活已购权益，退款事宜遵循 Apple App Store 或 Google Play 官方政策。</li>
        </ul>
      </section>
      <section class="card">
        <h2>3. 自带 API Key（BYOK）与第三方服务免责</h2>
        <p>AI 对话、字幕伴看及 TMDB 元数据刮削均需使用您自行获取的合法 API Key 或本地部署模型（如 Ollama）。第三方 API 的配额消耗、可用性、响应内容准确性及合规性均由相应服务商及配置方负责；本应用亦不建议或保证任何 AI 回复构成专业意见。</p>
      </section>
      <section class="card">
        <h2>4. 免责声明与开源组件</h2>
        <p>在适用法律允许的最大范围内，本应用按「现状」提供。有关所集成的 LGPL / MIT / Apache 开源媒体解码与界面库许可详情，请参阅 <a href="/licenses">开源许可页</a>。</p>
        <p>支持与法律联系邮箱：<a href="mailto:doctor.oyy@gmail.com">doctor.oyy@gmail.com</a>。</p>
      </section>
    `
  },
  "/support": {
    titleZh: "技术支持 — Open Filmly",
    titleEn: "Support — Open Filmly",
    badge: "SUPPORT",
    h1Zh: "技术支持 · Support",
    h1En: "Support & FAQ",
    leadZh: "使用指南、故障排查与联系我们",
    leadEn: "Help Center, Troubleshooting & Contact",
    bodyHtml: `
      <section class="card">
        <h2>常见问题 · Frequently Asked Questions</h2>
        <ul>
          <li><strong>Q: 如何从旧版本（非沙盒 macOS 版）迁移片库到 Mac App Store 沙盒版？</strong><br>先在旧版「设置 → 导出数据库」保存 <code>.sqlite</code> 文件；打开新版商店应用后，进入「设置 → 导入数据库」（或空库首屏迁移引导），选中刚才导出的文件即可 100% 保留播放记录与收藏状态。当地本地目录需重新授权一次文件夹访问。</li>
          <li><strong>Q: 局域网无法连接 SMB / NAS 或提示权限不足？</strong><br>在 iOS 上请确保「系统设置 → 隐私与安全性 → 本地网络」中已开启 Open Filmly 权限；连接主机地址支持填写 IP（如 <code>192.168.1.10</code>）或 <code>.local</code> 域名及共享路径。</li>
          <li><strong>Q: 局域网/公网自建 HTTP Emby 或 WebDAV 无法连接？</strong><br>WebDAV 表单支持显式切换 <code>HTTP</code> 与 <code>HTTPS</code> 协议；Emby 省略协议时支持按常见私有端口自动补全并允许自建 HTTP 服务连通。</li>
          <li><strong>Q: 如何购买或恢复 Filmly AI Pro？</strong><br>点击设置或智能功能弹窗中的「解锁 Filmly AI Pro」，购买完成后若换机或重装，点击「恢复购买」即可。</li>
        </ul>
      </section>
      <section class="card">
        <h2>联系支持 · Contact Us</h2>
        <p>如遇播放兼容、闪退或合规咨询问题，请附带设备型号、系统版本与问题现象发送邮件至：</p>
        <p><a class="cta" href="mailto:doctor.oyy@gmail.com">doctor.oyy@gmail.com</a></p>
      </section>
    `
  },
  "/licenses": {
    titleZh: "开源许可 — Open Filmly",
    titleEn: "Open Source Licenses — Open Filmly",
    badge: "OPEN SOURCE LICENSES",
    h1Zh: "开源组件声明 · Open Source Licenses",
    h1En: "Open Source Licenses",
    leadZh: "致谢优秀的开源媒体与基础软件社区",
    leadEn: "Open Filmly uses the following third-party open-source components.",
    bodyHtml: `
      <section class="card">
        <h2>MobileVLCKit / VLCKit / LibVLC / FFmpeg (LGPL v2.1+)</h2>
        <p>Open Filmly 在 Apple iOS / macOS 平台通过动态链接库方式集成 <code>MobileVLCKit.xcframework</code> 与 <code>VLCKit.xcframework</code>，在 Android 平台动态集成 <code>org.videolan.android:libvlc-all</code>，在 Windows 桌面端通过动态链接调用 <code>libvlc.dll</code> / <code>libvlccore.dll</code>。依据 GNU Lesser General Public License v2.1 or later (LGPL v2.1+) 协议条款，您可从 VideoLAN 官方仓库获取上述媒体引擎的完整对应源码与构建说明：</p>
        <ul>
          <li>VLCKit / MobileVLCKit: <a href="https://code.videolan.org/videolan/VLCKit" target="_blank" rel="noopener">https://code.videolan.org/videolan/VLCKit</a></li>
          <li>VLC / LibVLC Source: <a href="https://download.videolan.org/pub/videolan/vlc/" target="_blank" rel="noopener">https://download.videolan.org/pub/videolan/vlc/</a></li>
          <li>FFmpeg Project: <a href="https://ffmpeg.org/" target="_blank" rel="noopener">https://ffmpeg.org/</a></li>
        </ul>
      </section>
      <section class="card">
        <h2>其他开源组件 · Other Components</h2>
        <ul>
          <li><strong>Noto Sans SC：</strong>SIL Open Font License 1.1（嵌入式 CJK 字幕字体渲染支持）</li>
          <li><strong>SQLite &amp; sqlite-jdbc：</strong>Public Domain / Apache License 2.0</li>
          <li><strong>Kotlin, Kotlinx Coroutines, Kotlinx Serialization, Jetpack Compose / Compose Multiplatform：</strong>Apache License 2.0</li>
          <li><strong>JNA (Java Native Access)：</strong>LGPL v2.1+ / Apache License 2.0</li>
        </ul>
      </section>
    `
  }
};

function renderPage(path) {
  const page = PAGES[path] || PAGES["/"];
  const isActive = (p) => (p === path ? 'aria-current="page" class="active"' : "");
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
    footer { margin-top: 40px; padding-top: 18px; border-top: 1px solid var(--border); color: var(--muted); font-size: 12.5px; display: flex; justify-content: space-between; flex-wrap: wrap; gap: 10px; }
  </style>
</head>
<body>
  <div class="wrap">
    <header>
      <a class="brand" href="/"><span class="dot"></span>Open Filmly</a>
      <nav>
        <a href="/" ${isActive("/")}>首页</a>
        <a href="/privacy" ${isActive("/privacy")}>隐私政策</a>
        <a href="/terms" ${isActive("/terms")}>使用条款</a>
        <a href="/support" ${isActive("/support")}>技术支持</a>
        <a href="/licenses" ${isActive("/licenses")}>开源许可</a>
      </nav>
    </header>
    <span class="badge">${page.badge}</span>
    <h1>${page.h1Zh}</h1>
    <p class="lead">${page.leadZh}</p>
    ${page.bodyHtml}
    <footer>
      <span>© 2026 Open Filmly · Local-First Media Player</span>
      <span>Support: <a href="mailto:doctor.oyy@gmail.com">doctor.oyy@gmail.com</a></span>
    </footer>
  </div>
</body>
</html>`;
}

export default {
  async fetch(request) {
    const url = new URL(request.url);
    const cleanPath = url.pathname.replace(/\/+$/, "") || "/";
    if (cleanPath === "/health") {
      return new Response(JSON.stringify({ ok: true, service: "open-filmly-site" }), {
        status: 200,
        headers: { "content-type": "application/json; charset=utf-8" }
      });
    }
    if (!Object.prototype.hasOwnProperty.call(PAGES, cleanPath) && cleanPath !== "/") {
      return new Response(renderPage("/"), {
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

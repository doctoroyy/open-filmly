// Open Filmly 轻量级 TMDB 只读代理（Cloudflare Worker + Edge Cache + D1 持久化共享缓存）
// 安全原则：
// 1. TMDB_API_KEY 仅通过 Wrangler Secret 注入，客户端无需填写 Key，且响应与日志绝不泄露 Key；
// 2. 严格限制 GET/HEAD、路径白名单与查询参数白名单，拒绝任意上游路径转发；
// 3. 仅缓存 HTTP 200 JSON 响应到 D1（404 仅做短时边缘缓存），并支持过期后后台静默刷新。

const TMDB_ORIGIN = "https://api.themoviedb.org";

/** 允许的只读 TMDB v3 路径（不含前缀 /tmdb 或 /3） */
const ALLOWED_PATH_PATTERNS = [
  /^\/search\/movie$/,
  /^\/search\/tv$/,
  /^\/search\/multi$/,
  /^\/movie\/\d+$/,
  /^\/movie\/\d+\/credits$/,
  /^\/tv\/\d+$/,
  /^\/tv\/\d+\/credits$/,
  /^\/tv\/\d+\/season\/\d+$/,
  /^\/tv\/\d+\/season\/\d+\/episode\/\d+$/,
];

/** 允许透传的查询参数（故意不包含 api_key，统一由服务端注入） */
const ALLOWED_QUERY_KEYS = new Set([
  "query",
  "language",
  "page",
  "year",
  "first_air_date_year",
  "include_adult",
]);

const SEARCH_TTL_SECONDS = 24 * 60 * 60; // 搜索结果：24 小时
const DETAIL_TTL_SECONDS = 30 * 24 * 60 * 60; // 详情 / 演员 / 分集：30 天
const NOT_FOUND_EDGE_TTL_SECONDS = 60 * 60; // 404 仅短时边缘缓存：1 小时
const MAX_CACHE_BODY_BYTES = 1024 * 1024; // 单条 D1 缓存上限 1 MB，避免异常大响应撑爆配额

const JSON_HEADERS = {
  "content-type": "application/json; charset=utf-8",
  "x-content-type-options": "nosniff",
  "access-control-allow-origin": "*",
  "access-control-allow-methods": "GET, HEAD, OPTIONS",
  "access-control-allow-headers": "Content-Type, User-Agent",
};

/**
 * 解析并校验请求路径，归一化为 `/3/...`。
 * 支持 `/tmdb/3/...`、`/3/...` 两种挂载前缀。
 */
export function resolveAllowedTmdbPath(pathname) {
  let path = pathname;
  if (path.startsWith("/tmdb/3/")) {
    path = path.slice("/tmdb/3".length);
  } else if (path.startsWith("/3/")) {
    path = path.slice("/3".length);
  } else {
    return null;
  }

  // 拒绝编码穿越或多余斜杠
  if (path.includes("..") || path.includes("//") || path.includes("%")) {
    return null;
  }

  const matched = ALLOWED_PATH_PATTERNS.some((re) => re.test(path));
  return matched ? path : null;
}

/**
 * 过滤并规范化查询参数，确保缓存键稳定且不包含客户端传入的 api_key。
 */
export function normalizeQueryParams(searchParams, tmdbPath) {
  const entries = [];
  for (const [key, rawValue] of searchParams.entries()) {
    if (!ALLOWED_QUERY_KEYS.has(key)) continue;
    const value = rawValue.trim();
    if (!value) continue;
    if (key === "query" && value.length > 200) {
      throw new Error("query_too_long");
    }
    if (key === "page") {
      const pageNum = Number(value);
      if (!Number.isInteger(pageNum) || pageNum < 1 || pageNum > 10) continue;
    }
    entries.push([key, value]);
  }

  // 统一强制关闭成人内容过滤参数（如未传则默认 false）
  if (tmdbPath.startsWith("/search/")) {
    const filtered = entries.filter(([k]) => k !== "include_adult");
    filtered.push(["include_adult", "false"]);
    entries.length = 0;
    entries.push(...filtered);
  }

  entries.sort(([a], [b]) => a.localeCompare(b));
  const normalized = new URLSearchParams(entries);
  const language = normalized.get("language") || "zh-CN";
  return { normalized, language };
}

function ttlForPath(tmdbPath) {
  return tmdbPath.startsWith("/search/") ? SEARCH_TTL_SECONDS : DETAIL_TTL_SECONDS;
}

function jsonResponse(body, status, extraHeaders = {}) {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      ...JSON_HEADERS,
      ...extraHeaders,
    },
  });
}

function logEvent(payload) {
  console.log(JSON.stringify(payload));
}

async function readD1Cache(db, cacheKey) {
  if (!db) return null;
  try {
    return await db
      .prepare(
        "SELECT body, status_code, content_type, expires_at FROM tmdb_cache WHERE cache_key = ?1"
      )
      .bind(cacheKey)
      .first();
  } catch (err) {
    logEvent({ level: "warn", event: "d1_read_error", message: String(err) });
    return null;
  }
}

async function writeD1Cache(db, { cacheKey, endpoint, language, statusCode, body, contentType, ttlSeconds }) {
  if (!db || statusCode !== 200) return;
  if (new TextEncoder().encode(body).byteLength > MAX_CACHE_BODY_BYTES) return;
  const now = Math.floor(Date.now() / 1000);
  const expiresAt = now + ttlSeconds;
  try {
    await db
      .prepare(
        `INSERT INTO tmdb_cache (cache_key, endpoint, language, status_code, body, content_type, hit_count, updated_at, expires_at)
         VALUES (?1, ?2, ?3, ?4, ?5, ?6, 1, ?7, ?8)
         ON CONFLICT(cache_key) DO UPDATE SET
           body = excluded.body,
           status_code = excluded.status_code,
           content_type = excluded.content_type,
           updated_at = excluded.updated_at,
           expires_at = excluded.expires_at`
      )
      .bind(cacheKey, endpoint, language, statusCode, body, contentType, now, expiresAt)
      .run();
  } catch (err) {
    logEvent({ level: "warn", event: "d1_write_error", message: String(err) });
  }
}

async function incrementD1Hit(db, cacheKey) {
  if (!db) return;
  try {
    await db
      .prepare("UPDATE tmdb_cache SET hit_count = hit_count + 1 WHERE cache_key = ?1")
      .bind(cacheKey)
      .run();
  } catch {
    // 命中计数为非关键统计，忽略瞬时错误
  }
}

async function fetchUpstreamAndBuildResponse({
  tmdbPath,
  normalizedQuery,
  language,
  cacheKey,
  edgeCacheKey,
  env,
  ctx,
  fetchImpl,
  edgeCache,
  ttlSeconds,
}) {
  const upstreamUrl = new URL(`/3${tmdbPath}`, TMDB_ORIGIN);
  upstreamUrl.search = normalizedQuery.toString();
  upstreamUrl.searchParams.set("api_key", env.TMDB_API_KEY);

  const upstreamResp = await fetchImpl(upstreamUrl.toString(), {
    method: "GET",
    headers: {
      accept: "application/json",
    },
  });

  const status = upstreamResp.status;
  const contentType = upstreamResp.headers.get("content-type") || "application/json; charset=utf-8";
  const body = await upstreamResp.text();

  let cacheControl = "no-store";
  if (status === 200) {
    cacheControl = `public, max-age=${ttlSeconds}, s-maxage=${ttlSeconds}`;
  } else if (status === 404) {
    cacheControl = `public, max-age=${NOT_FOUND_EDGE_TTL_SECONDS}, s-maxage=${NOT_FOUND_EDGE_TTL_SECONDS}`;
  }

  const response = new Response(body, {
    status,
    headers: {
      ...JSON_HEADERS,
      "content-type": contentType,
      "cache-control": cacheControl,
      "x-filmly-cache": "MISS",
    },
  });

  if (status === 200) {
    const writeTask = writeD1Cache(env.TMDB_CACHE_DB, {
      cacheKey,
      endpoint: tmdbPath,
      language,
      statusCode: status,
      body,
      contentType,
      ttlSeconds,
    });
    const edgeTask = edgeCache ? edgeCache.put(edgeCacheKey, response.clone()) : Promise.resolve();
    ctx.waitUntil(Promise.all([writeTask, edgeTask]));
  } else if (status === 404 && edgeCache) {
    ctx.waitUntil(edgeCache.put(edgeCacheKey, response.clone()));
  }

  return response;
}

const HEARTBEAT_PATH = "/api/users/heartbeat";
const HEARTBEAT_HEADERS = {
  "content-type": "application/json; charset=utf-8",
  "x-content-type-options": "nosniff",
  "access-control-allow-origin": "*",
  "access-control-allow-methods": "POST, OPTIONS",
  "access-control-allow-headers": "Content-Type, User-Agent",
  "cache-control": "no-store",
};

function heartbeatJson(body, status, extraHeaders = {}) {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      ...HEARTBEAT_HEADERS,
      ...extraHeaders,
    },
  });
}

function optionalHeartbeatText(value, maxLen) {
  if (typeof value !== "string") return null;
  const trimmed = value.trim();
  if (!trimmed) return null;
  return trimmed.slice(0, maxLen);
}

async function handleUsersHeartbeat(request, env) {
  const method = request.method.toUpperCase();
  if (method === "OPTIONS") {
    return new Response(null, { status: 204, headers: HEARTBEAT_HEADERS });
  }
  if (method !== "POST") {
    return heartbeatJson({ error: "method_not_allowed" }, 405, { allow: "POST, OPTIONS" });
  }
  let payload;
  try {
    payload = await request.json();
  } catch {
    return heartbeatJson({ error: "invalid_json" }, 400);
  }
  if (!payload || typeof payload !== "object" || Array.isArray(payload)) {
    return heartbeatJson({ error: "invalid_user_id" }, 400);
  }
  const rawUserId = payload.userId;
  if (typeof rawUserId !== "string") {
    return heartbeatJson({ error: "invalid_user_id" }, 400);
  }
  const userId = rawUserId.trim();
  if (!userId || rawUserId.length > 128 || userId.length > 128) {
    return heartbeatJson({ error: "invalid_user_id" }, 400);
  }
  if (!env.TMDB_CACHE_DB) {
    return heartbeatJson({ error: "database_unavailable" }, 503);
  }
  try {
    await env.TMDB_CACHE_DB.prepare(
      `INSERT INTO users (id, platform, os_version, app_version, app_build, locale, first_seen_at, last_seen_at, launch_count)
       VALUES (?1, ?2, ?3, ?4, ?5, ?6, strftime('%Y-%m-%dT%H:%M:%fZ', 'now'), strftime('%Y-%m-%dT%H:%M:%fZ', 'now'), 1)
       ON CONFLICT(id) DO UPDATE SET
         platform = COALESCE(excluded.platform, users.platform),
         os_version = COALESCE(excluded.os_version, users.os_version),
         app_version = COALESCE(excluded.app_version, users.app_version),
         app_build = COALESCE(excluded.app_build, users.app_build),
         locale = COALESCE(excluded.locale, users.locale),
         last_seen_at = strftime('%Y-%m-%dT%H:%M:%fZ', 'now'),
         launch_count = users.launch_count + 1`
    ).bind(
      userId,
      optionalHeartbeatText(payload.platform, 64),
      optionalHeartbeatText(payload.osVersion, 64),
      optionalHeartbeatText(payload.appVersion, 64),
      optionalHeartbeatText(payload.appBuild, 64),
      optionalHeartbeatText(payload.locale, 32)
    ).run();
  } catch (err) {
    logEvent({ level: "error", event: "users_heartbeat_error", message: String(err) });
    return heartbeatJson({ error: "database_error" }, 500);
  }
  return heartbeatJson({ ok: true }, 200);
}

export async function handleRequest(request, env, ctx, deps = {}) {
  const startedAt = Date.now();
  const url = new URL(request.url);
  const method = request.method.toUpperCase();

  if (url.pathname === HEARTBEAT_PATH) {
    return handleUsersHeartbeat(request, env);
  }

  if (method === "OPTIONS") {
    return new Response(null, { status: 204, headers: JSON_HEADERS });
  }

  if (url.pathname === "/health" || url.pathname === "/") {
    return jsonResponse({
      ok: true,
      service: "open-filmly-tmdb-proxy",
      configured: Boolean(env.TMDB_API_KEY && env.TMDB_API_KEY.trim()),
      hasD1Cache: Boolean(env.TMDB_CACHE_DB),
    }, 200, { "cache-control": "no-store" });
  }

  if (method !== "GET" && method !== "HEAD") {
    return jsonResponse({ error: "method_not_allowed" }, 405, { allow: "GET, HEAD, OPTIONS" });
  }

  const tmdbPath = resolveAllowedTmdbPath(url.pathname);
  if (!tmdbPath) {
    return jsonResponse({ error: "path_not_allowed" }, 404);
  }

  let normalized;
  let language;
  try {
    ({ normalized, language } = normalizeQueryParams(url.searchParams, tmdbPath));
  } catch {
    return jsonResponse({ error: "invalid_query" }, 400);
  }

  const cacheKey = `${tmdbPath}?${normalized.toString()}`;
  const ttlSeconds = ttlForPath(tmdbPath);
  const edgeCache = deps.cache !== undefined ? deps.cache : (typeof caches !== "undefined" ? caches.default : null);
  const fetchImpl = deps.fetch || fetch;
  const edgeCacheKey = new Request(`https://cache.filmly.internal/v1${cacheKey}`, { method: "GET" });

  // 1) 边缘缓存命中：毫秒级返回，不访问 D1 或上游 TMDB
  if (edgeCache) {
    const cachedEdge = await edgeCache.match(edgeCacheKey);
    if (cachedEdge) {
      const hitResp = new Response(method === "HEAD" ? null : cachedEdge.body, cachedEdge);
      hitResp.headers.set("x-filmly-cache", "EDGE");
      logEvent({ event: "tmdb_proxy", path: tmdbPath, status: hitResp.status, cache: "edge", ms: Date.now() - startedAt });
      return hitResp;
    }
  }

  // 2) 共享 D1 缓存命中：即使边缘节点未命中也无需再消耗 TMDB 额度
  const now = Math.floor(Date.now() / 1000);
  const d1Row = await readD1Cache(env.TMDB_CACHE_DB, cacheKey);
  if (d1Row && d1Row.status_code === 200) {
    const isFresh = d1Row.expires_at > now;
    const response = new Response(method === "HEAD" ? null : d1Row.body, {
      status: d1Row.status_code,
      headers: {
        ...JSON_HEADERS,
        "content-type": d1Row.content_type || "application/json; charset=utf-8",
        "cache-control": `public, max-age=${ttlSeconds}, s-maxage=${ttlSeconds}`,
        "x-filmly-cache": isFresh ? "D1" : "D1-STALE",
      },
    });
    const bgTasks = [incrementD1Hit(env.TMDB_CACHE_DB, cacheKey)];
    if (edgeCache && isFresh) {
      bgTasks.push(edgeCache.put(edgeCacheKey, response.clone()));
    }
    if (!isFresh && env.TMDB_API_KEY && env.TMDB_API_KEY.trim()) {
      bgTasks.push(
        fetchUpstreamAndBuildResponse({
          tmdbPath,
          normalizedQuery: normalized,
          language,
          cacheKey,
          edgeCacheKey,
          env,
          ctx,
          fetchImpl,
          edgeCache,
          ttlSeconds,
        }).catch(() => undefined)
      );
    }
    ctx.waitUntil(Promise.all(bgTasks));
    logEvent({
      event: "tmdb_proxy",
      path: tmdbPath,
      status: response.status,
      cache: isFresh ? "d1" : "d1-stale",
      ms: Date.now() - startedAt,
    });
    return response;
  }

  // 3) 未配置 TMDB_API_KEY 时返回明确的 503（不泄露内部细节）
  if (!env.TMDB_API_KEY || !env.TMDB_API_KEY.trim()) {
    return jsonResponse(
      { error: "proxy_not_configured", message: "TMDB_API_KEY secret is not configured." },
      503,
      { "cache-control": "no-store" }
    );
  }

  // 4) 回源 TMDB 并异步写入边缘缓存与 D1
  try {
    const upstreamResponse = await fetchUpstreamAndBuildResponse({
      tmdbPath,
      normalizedQuery: normalized,
      language,
      cacheKey,
      edgeCacheKey,
      env,
      ctx,
      fetchImpl,
      edgeCache,
      ttlSeconds,
    });
    logEvent({
      event: "tmdb_proxy",
      path: tmdbPath,
      status: upstreamResponse.status,
      cache: "miss",
      ms: Date.now() - startedAt,
    });
    return method === "HEAD"
      ? new Response(null, { status: upstreamResponse.status, headers: upstreamResponse.headers })
      : upstreamResponse;
  } catch (err) {
    logEvent({
      level: "error",
      event: "tmdb_upstream_error",
      path: tmdbPath,
      message: String(err),
      ms: Date.now() - startedAt,
    });
    return jsonResponse({ error: "upstream_error" }, 502, { "cache-control": "no-store" });
  }
}

export default {
  fetch(request, env, ctx) {
    return handleRequest(request, env, ctx);
  },
};

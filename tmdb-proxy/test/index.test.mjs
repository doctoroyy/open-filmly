import assert from "node:assert/strict";
import test from "node:test";
import { handleRequest, normalizeQueryParams, resolveAllowedTmdbPath } from "../src/index.js";

function makeCtx() {
  const pending = [];
  return {
    ctx: {
      waitUntil(promise) {
        pending.push(Promise.resolve(promise));
      },
    },
    async flush() {
      await Promise.all(pending);
    },
  };
}

function makeMemoryCache() {
  const map = new Map();
  return {
    async match(req) {
      const hit = map.get(req.url);
      return hit ? hit.clone() : undefined;
    },
    async put(req, resp) {
      map.set(req.url, resp.clone());
    },
    size() {
      return map.size;
    },
  };
}

function makeMemoryD1() {
  const rows = new Map();
  return {
    rows,
    prepare(sql) {
      return {
        bind(...args) {
          return {
            async first() {
              const row = rows.get(args[0]);
              return row ? { ...row } : null;
            },
            async run() {
              if (sql.includes("INSERT INTO tmdb_cache")) {
                const [cache_key, endpoint, language, status_code, body, content_type, updated_at, expires_at] = args;
                rows.set(cache_key, {
                  cache_key,
                  endpoint,
                  language,
                  status_code,
                  body,
                  content_type,
                  hit_count: 1,
                  updated_at,
                  expires_at,
                });
              } else if (sql.includes("hit_count = hit_count + 1")) {
                const row = rows.get(args[0]);
                if (row) row.hit_count += 1;
              }
              return { success: true };
            },
          };
        },
      };
    },
  };
}

test("resolveAllowedTmdbPath accepts only whitelisted read-only endpoints", () => {
  assert.equal(resolveAllowedTmdbPath("/tmdb/3/search/movie"), "/search/movie");
  assert.equal(resolveAllowedTmdbPath("/3/search/tv"), "/search/tv");
  assert.equal(resolveAllowedTmdbPath("/tmdb/3/search/multi"), "/search/multi");
  assert.equal(resolveAllowedTmdbPath("/tmdb/3/movie/12345"), "/movie/12345");
  assert.equal(resolveAllowedTmdbPath("/tmdb/3/movie/12345/credits"), "/movie/12345/credits");
  assert.equal(resolveAllowedTmdbPath("/tmdb/3/tv/99/season/1"), "/tv/99/season/1");
  assert.equal(resolveAllowedTmdbPath("/tmdb/3/tv/99/season/1/episode/3"), "/tv/99/season/1/episode/3");

  assert.equal(resolveAllowedTmdbPath("/tmdb/3/account/1"), null);
  assert.equal(resolveAllowedTmdbPath("/tmdb/3/movie/abc"), null);
  assert.equal(resolveAllowedTmdbPath("/tmdb/3/movie/1/../account"), null);
  assert.equal(resolveAllowedTmdbPath("/tmdb/3/search/movie%2f.."), null);
  assert.equal(resolveAllowedTmdbPath("/unknown/path"), null);
});

test("normalizeQueryParams strips api_key and keeps canonical ordering", () => {
  const params = new URLSearchParams({
    api_key: "client-leak",
    language: "zh-CN",
    query: " 沙丘 ",
    extra: "ignored",
    include_adult: "true",
  });
  const { normalized, language } = normalizeQueryParams(params, "/search/movie");
  assert.equal(language, "zh-CN");
  assert.equal(normalized.get("api_key"), null);
  assert.equal(normalized.get("extra"), null);
  assert.equal(normalized.get("include_adult"), "false");
  assert.equal(normalized.toString(), "include_adult=false&language=zh-CN&query=%E6%B2%99%E4%B8%98");
});

test("health endpoint reports configuration without leaking secret", async () => {
  const { ctx } = makeCtx();
  const res = await handleRequest(
    new Request("https://api.filmly.doctoroyy.net/health"),
    { TMDB_API_KEY: "super-secret-value", TMDB_CACHE_DB: makeMemoryD1() },
    ctx
  );
  assert.equal(res.status, 200);
  const text = await res.text();
  assert.equal(text.includes("super-secret-value"), false);
  assert.deepEqual(JSON.parse(text), {
    ok: true,
    service: "open-filmly-tmdb-proxy",
    configured: true,
    hasD1Cache: true,
  });
});

test("rejects non-GET methods and returns 503 when TMDB_API_KEY is missing", async () => {
  const { ctx } = makeCtx();
  const postRes = await handleRequest(
    new Request("https://api.filmly.doctoroyy.net/tmdb/3/search/movie?query=test", { method: "POST" }),
    { TMDB_API_KEY: "k" },
    ctx
  );
  assert.equal(postRes.status, 405);

  const missingKeyRes = await handleRequest(
    new Request("https://api.filmly.doctoroyy.net/tmdb/3/search/movie?query=test"),
    {},
    ctx,
    { cache: makeMemoryCache() }
  );
  assert.equal(missingKeyRes.status, 503);
});

test("caches 200 responses in Edge Cache and D1, then serves subsequent hits without upstream", async () => {
  const cache = makeMemoryCache();
  const db = makeMemoryD1();
  const env = { TMDB_API_KEY: "server-key-only", TMDB_CACHE_DB: db };
  let upstreamCalls = 0;

  const fetchImpl = async (url) => {
    upstreamCalls += 1;
    assert.ok(url.startsWith("https://api.themoviedb.org/3/movie/42?"));
    assert.ok(url.includes("api_key=server-key-only"));
    return new Response(JSON.stringify({ id: 42, title: "Demo" }), {
      status: 200,
      headers: { "content-type": "application/json; charset=utf-8" },
    });
  };

  // First request: MISS -> upstream -> writes Edge & D1
  const firstCtx = makeCtx();
  const r1 = await handleRequest(
    new Request("https://api.filmly.doctoroyy.net/tmdb/3/movie/42?language=zh-CN&api_key=spoof"),
    env,
    firstCtx.ctx,
    { cache, fetch: fetchImpl }
  );
  await firstCtx.flush();
  assert.equal(r1.status, 200);
  assert.equal(r1.headers.get("x-filmly-cache"), "MISS");
  assert.equal(upstreamCalls, 1);
  assert.equal(db.rows.size, 1);

  // Second request: EDGE hit
  const secondCtx = makeCtx();
  const r2 = await handleRequest(
    new Request("https://api.filmly.doctoroyy.net/tmdb/3/movie/42?language=zh-CN"),
    env,
    secondCtx.ctx,
    { cache, fetch: fetchImpl }
  );
  await secondCtx.flush();
  assert.equal(r2.status, 200);
  assert.equal(r2.headers.get("x-filmly-cache"), "EDGE");
  assert.equal(upstreamCalls, 1);

  // Third request with cold edge cache: D1 hit
  const coldEdge = makeMemoryCache();
  const thirdCtx = makeCtx();
  const r3 = await handleRequest(
    new Request("https://api.filmly.doctoroyy.net/tmdb/3/movie/42?language=zh-CN"),
    env,
    thirdCtx.ctx,
    { cache: coldEdge, fetch: fetchImpl }
  );
  await thirdCtx.flush();
  assert.equal(r3.status, 200);
  assert.equal(r3.headers.get("x-filmly-cache"), "D1");
  assert.equal(upstreamCalls, 1);
  assert.equal(db.rows.get("/movie/42?language=zh-CN").hit_count, 2);
});

test("does not cache upstream 429 or 500 responses in D1", async () => {
  const cache = makeMemoryCache();
  const db = makeMemoryD1();
  const env = { TMDB_API_KEY: "server-key", TMDB_CACHE_DB: db };

  const { ctx, flush } = makeCtx();
  const res = await handleRequest(
    new Request("https://api.filmly.doctoroyy.net/tmdb/3/search/movie?query=test"),
    env,
    ctx,
    {
      cache,
      fetch: async () => new Response("rate limited", { status: 429 }),
    }
  );
  await flush();
  assert.equal(res.status, 429);
  assert.equal(db.rows.size, 0);
  assert.equal(cache.size(), 0);
});

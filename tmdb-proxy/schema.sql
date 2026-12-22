-- Open Filmly 共享 TMDB 缓存数据库（D1 / SQLite）
-- 设计目标：按标准化请求键持久化只读 TMDB 响应，热门片源一次拉取全网复用，越用越完整。
CREATE TABLE IF NOT EXISTS tmdb_cache (
  cache_key TEXT PRIMARY KEY,
  endpoint TEXT NOT NULL,
  language TEXT NOT NULL DEFAULT 'zh-CN',
  status_code INTEGER NOT NULL,
  body TEXT NOT NULL,
  content_type TEXT NOT NULL DEFAULT 'application/json; charset=utf-8',
  hit_count INTEGER NOT NULL DEFAULT 1,
  updated_at INTEGER NOT NULL,
  expires_at INTEGER NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_tmdb_cache_endpoint ON tmdb_cache(endpoint);
CREATE INDEX IF NOT EXISTS idx_tmdb_cache_expires_at ON tmdb_cache(expires_at);

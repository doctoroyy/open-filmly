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

-- 匿名活跃用户统计表（用于统计总用户数与日新增用户）
CREATE TABLE IF NOT EXISTS users (
  id TEXT PRIMARY KEY,
  platform TEXT,
  os_version TEXT,
  app_version TEXT,
  app_build TEXT,
  locale TEXT,
  first_seen_at TEXT NOT NULL,
  last_seen_at TEXT NOT NULL,
  launch_count INTEGER NOT NULL DEFAULT 1
);

CREATE INDEX IF NOT EXISTS idx_users_first_seen_at ON users(first_seen_at);
CREATE INDEX IF NOT EXISTS idx_users_last_seen_at ON users(last_seen_at);

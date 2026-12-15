-- Initial D1 schema for ai-usage-widget.
-- Mirrors src/ai_usage_widget/storage_sqlite.py::_ensure_schema.

CREATE TABLE IF NOT EXISTS collection_runs (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  collected_at TEXT NOT NULL,
  timezone TEXT NOT NULL,
  collector_version TEXT,
  status TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS source_reports (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  run_id INTEGER NOT NULL,
  source_id TEXT NOT NULL,
  report_type TEXT NOT NULL,
  command TEXT NOT NULL,
  status TEXT NOT NULL,
  ccusage_version TEXT,
  first_period TEXT,
  last_period TEXT,
  error_type TEXT,
  error_message TEXT,
  FOREIGN KEY(run_id) REFERENCES collection_runs(id)
);

-- Backfilled from 0005: the scheduled audit-retention job must stay proportional
-- to expired rows on a freshly created database too, not only on one that walked
-- the migration chain.
CREATE INDEX IF NOT EXISTS idx_collection_runs_collected_at
  ON collection_runs(collected_at);

CREATE INDEX IF NOT EXISTS idx_source_reports_run_id
  ON source_reports(run_id);

-- Read model for ingest-time source-report decisions. Keeping the latest
-- report per source here avoids re-sorting the full audit history on every
-- accepted ingest request.
CREATE TABLE IF NOT EXISTS source_report_states (
  source_id TEXT PRIMARY KEY,
  collected_at TEXT NOT NULL,
  report_type TEXT NOT NULL,
  command TEXT NOT NULL,
  status TEXT NOT NULL,
  ccusage_version TEXT,
  first_period TEXT,
  last_period TEXT,
  error_type TEXT,
  error_message TEXT,
  -- Collector version of the last payload the server successfully accepted for
  -- this source -- not the version the device is currently running: payloads
  -- with an incompatible version are rejected before any write.
  -- Must stay last: 0007 adds this column to already-deployed databases, and
  -- SQLite can only append columns, so any other position would fork the
  -- column order between fresh installs and migrated databases.
  collector_version TEXT
);

-- Backfilled from 0009: authenticated requests rejected before the normal write
-- model can still be identified during a staged collector rollout.
CREATE TABLE IF NOT EXISTS rejected_ingest_attempts (
  source_id_claimed TEXT NOT NULL,
  error_type TEXT NOT NULL,
  path TEXT NOT NULL,
  day TEXT NOT NULL, -- AIUSAGE_TIMEZONE product day, UTC only if the timezone binding is invalid.
  first_seen_at TEXT NOT NULL,
  last_seen_at TEXT NOT NULL,
  count INTEGER NOT NULL DEFAULT 1,
  PRIMARY KEY(source_id_claimed, error_type, day)
);

CREATE INDEX IF NOT EXISTS idx_rejected_ingest_attempts_last_seen
  ON rejected_ingest_attempts(last_seen_at);

CREATE TABLE IF NOT EXISTS usage_daily (
  source_id TEXT NOT NULL,
  date TEXT NOT NULL,
  agent TEXT NOT NULL,
  input_tokens INTEGER NOT NULL DEFAULT 0,
  output_tokens INTEGER NOT NULL DEFAULT 0,
  cache_creation_tokens INTEGER NOT NULL DEFAULT 0,
  cache_read_tokens INTEGER NOT NULL DEFAULT 0,
  total_tokens INTEGER NOT NULL DEFAULT 0,
  total_cost REAL,
  metadata_json TEXT,
  raw_json TEXT,
  first_seen_at TEXT NOT NULL,
  last_seen_at TEXT NOT NULL,
  PRIMARY KEY(source_id, date, agent)
);

CREATE TABLE IF NOT EXISTS usage_daily_models (
  source_id TEXT NOT NULL,
  date TEXT NOT NULL,
  agent TEXT NOT NULL,
  model_name TEXT NOT NULL,
  input_tokens INTEGER NOT NULL DEFAULT 0,
  output_tokens INTEGER NOT NULL DEFAULT 0,
  cache_creation_tokens INTEGER NOT NULL DEFAULT 0,
  cache_read_tokens INTEGER NOT NULL DEFAULT 0,
  total_tokens INTEGER NOT NULL DEFAULT 0,
  cost REAL,
  raw_json TEXT,
  first_seen_at TEXT NOT NULL,
  last_seen_at TEXT NOT NULL,
  PRIMARY KEY(source_id, date, agent, model_name)
);

CREATE TABLE IF NOT EXISTS usage_hourly (
  source_id TEXT NOT NULL,
  hour TEXT NOT NULL,
  agent TEXT NOT NULL,
  input_tokens INTEGER NOT NULL DEFAULT 0,
  output_tokens INTEGER NOT NULL DEFAULT 0,
  cache_creation_tokens INTEGER NOT NULL DEFAULT 0,
  cache_read_tokens INTEGER NOT NULL DEFAULT 0,
  total_tokens INTEGER NOT NULL DEFAULT 0,
  total_cost REAL,
  metadata_json TEXT,
  raw_json TEXT,
  first_seen_at TEXT NOT NULL,
  last_seen_at TEXT NOT NULL,
  PRIMARY KEY(source_id, hour, agent)
);

-- usage_blocks 已随 #74 删除：#91 停采 `ccusage blocks` 后该表零写入零读取，
-- 部署库由 0008_drop_usage_blocks.sql 收敛到同一形状。

CREATE TABLE IF NOT EXISTS source_identities (
  source_id TEXT PRIMARY KEY,
  host TEXT,
  machine TEXT,
  os_user TEXT,
  platform TEXT,
  first_seen_at TEXT NOT NULL,
  last_seen_at TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS machines (
  machine_id TEXT PRIMARY KEY,
  machine_name TEXT NOT NULL,
  host TEXT,
  platform TEXT NOT NULL,
  first_seen_at TEXT NOT NULL,
  last_seen_at TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS os_identities (
  machine_id TEXT NOT NULL,
  os_user TEXT NOT NULL,
  display_name TEXT NOT NULL,
  first_seen_at TEXT NOT NULL,
  last_seen_at TEXT NOT NULL,
  PRIMARY KEY(machine_id, os_user)
);

CREATE TABLE IF NOT EXISTS ai_accounts (
  provider TEXT NOT NULL,
  account_id TEXT NOT NULL,
  account_label TEXT NOT NULL,
  display_name TEXT,
  subscription TEXT,
  first_seen_at TEXT NOT NULL,
  last_seen_at TEXT NOT NULL,
  PRIMARY KEY(provider, account_id)
);

CREATE TABLE IF NOT EXISTS usage_hourly_facts (
  fact_id TEXT PRIMARY KEY,
  source_id TEXT NOT NULL,
  machine_id TEXT NOT NULL,
  os_user TEXT NOT NULL,
  ai_provider TEXT NOT NULL,
  ai_account_id TEXT NOT NULL,
  agent TEXT NOT NULL,
  client TEXT,
  window_start TEXT NOT NULL,
  window_end TEXT NOT NULL,
  timezone TEXT NOT NULL,
  input_tokens INTEGER NOT NULL DEFAULT 0,
  output_tokens INTEGER NOT NULL DEFAULT 0,
  cache_creation_tokens INTEGER NOT NULL DEFAULT 0,
  cache_read_tokens INTEGER NOT NULL DEFAULT 0,
  reasoning_output_tokens INTEGER NOT NULL DEFAULT 0,
  total_tokens INTEGER NOT NULL DEFAULT 0,
  total_cost REAL,
  event_count INTEGER NOT NULL DEFAULT 0,
  session_count INTEGER NOT NULL DEFAULT 0,
  attribution_confidence TEXT NOT NULL,
  provenance TEXT NOT NULL,
  account_evidence_json TEXT,
  metadata_json TEXT,
  first_seen_at TEXT NOT NULL,
  last_seen_at TEXT NOT NULL
);

-- Revision watermarks are separate from unchanged facts to avoid rewriting usage/rollups.
-- Retain keys after authoritative deletion so delayed older batches cannot resurrect them.
CREATE TABLE IF NOT EXISTS usage_fact_revisions (
  source_id TEXT NOT NULL,
  agent TEXT NOT NULL,
  client TEXT NOT NULL,
  window_start TEXT NOT NULL,
  window_end TEXT NOT NULL,
  ai_provider TEXT NOT NULL,
  ai_account_id TEXT NOT NULL,
  attribution_confidence TEXT NOT NULL,
  provenance TEXT NOT NULL,
  observed_at TEXT NOT NULL,
  PRIMARY KEY (source_id, agent, client, window_start, window_end,
               ai_provider, ai_account_id, attribution_confidence, provenance)
);

CREATE TABLE IF NOT EXISTS usage_hourly_models (
  fact_id TEXT NOT NULL,
  model TEXT NOT NULL,
  input_tokens INTEGER NOT NULL DEFAULT 0,
  output_tokens INTEGER NOT NULL DEFAULT 0,
  cache_creation_tokens INTEGER NOT NULL DEFAULT 0,
  cache_read_tokens INTEGER NOT NULL DEFAULT 0,
  reasoning_output_tokens INTEGER NOT NULL DEFAULT 0,
  total_tokens INTEGER NOT NULL DEFAULT 0,
  total_cost REAL,
  metadata_json TEXT,
  first_seen_at TEXT NOT NULL,
  last_seen_at TEXT NOT NULL,
  PRIMARY KEY(fact_id, model)
);

CREATE TABLE IF NOT EXISTS source_accuracy (
  source_id TEXT NOT NULL,
  agent TEXT NOT NULL,
  provenance TEXT NOT NULL,
  collector_version TEXT,
  parser_schema_version INTEGER,
  mode TEXT NOT NULL,
  lookback_hours REAL,
  coverage_start TEXT,
  coverage_end TEXT,
  report_digest TEXT,
  facts_digest TEXT,
  scan_complete INTEGER NOT NULL DEFAULT 0,
  read_errors INTEGER NOT NULL DEFAULT 0,
  unresolved_mismatch INTEGER NOT NULL DEFAULT 0,
  matching_full_scans INTEGER NOT NULL DEFAULT 0,
  accuracy_status TEXT NOT NULL,
  verified_at TEXT,
  metadata_json TEXT,
  observed_at TEXT NOT NULL,
  first_seen_at TEXT NOT NULL,
  last_seen_at TEXT NOT NULL,
  PRIMARY KEY(source_id, agent)
);

CREATE TABLE IF NOT EXISTS limit_windows (
  source_id TEXT NOT NULL,
  provider TEXT NOT NULL,
  window TEXT NOT NULL,
  used_percent REAL NOT NULL,
  remaining_percent REAL NOT NULL,
  reset_at TEXT NOT NULL,
  window_duration_minutes INTEGER NOT NULL,
  source_type TEXT NOT NULL,
  confidence TEXT NOT NULL,
  status TEXT NOT NULL,
  observed_at TEXT NOT NULL,
  first_seen_at TEXT NOT NULL,
  last_seen_at TEXT NOT NULL,
  PRIMARY KEY(source_id, provider, window)
);

CREATE INDEX IF NOT EXISTS idx_usage_hourly_facts_window
  ON usage_hourly_facts(window_start, window_end);

CREATE INDEX IF NOT EXISTS idx_usage_hourly_facts_account
  ON usage_hourly_facts(ai_provider, ai_account_id, window_start);

CREATE INDEX IF NOT EXISTS idx_usage_hourly_facts_machine_user
  ON usage_hourly_facts(machine_id, os_user, window_start);

CREATE INDEX IF NOT EXISTS idx_usage_hourly_facts_agent
  ON usage_hourly_facts(agent, window_start);

CREATE INDEX IF NOT EXISTS idx_usage_hourly_facts_source
  ON usage_hourly_facts(source_id, window_start);

-- Read models for the user-facing summary. Hourly rows are retained for the
-- recent window; daily rows retain the longer history.
CREATE TABLE IF NOT EXISTS usage_hourly_rollups (
  bucket_start TEXT NOT NULL,
  bucket_end TEXT NOT NULL,
  source_id TEXT NOT NULL,
  machine_id TEXT NOT NULL,
  os_user TEXT NOT NULL,
  ai_provider TEXT NOT NULL,
  ai_account_id TEXT NOT NULL,
  agent TEXT NOT NULL,
  client TEXT NOT NULL,
  attribution_confidence TEXT NOT NULL,
  provenance TEXT NOT NULL,
  input_tokens INTEGER NOT NULL,
  output_tokens INTEGER NOT NULL,
  cache_creation_tokens INTEGER NOT NULL,
  cache_read_tokens INTEGER NOT NULL,
  reasoning_output_tokens INTEGER NOT NULL,
  total_tokens INTEGER NOT NULL,
  event_count INTEGER NOT NULL,
  session_count INTEGER NOT NULL,
  fact_count INTEGER NOT NULL,
  -- Backfilled from 0014: sum(total_cost) per bucket, so summary can read item-level
  -- cost straight off the rollup it already fetched instead of a second facts scan.
  -- Must stay last: ALTER TABLE ADD COLUMN can only append.
  total_cost REAL,
  PRIMARY KEY (bucket_start, source_id, machine_id, os_user, ai_provider, ai_account_id, agent, client, attribution_confidence, provenance)
);

CREATE TABLE IF NOT EXISTS usage_daily_rollups (
  date TEXT NOT NULL,
  bucket_start TEXT NOT NULL,
  bucket_end TEXT NOT NULL,
  source_id TEXT NOT NULL,
  machine_id TEXT NOT NULL,
  os_user TEXT NOT NULL,
  ai_provider TEXT NOT NULL,
  ai_account_id TEXT NOT NULL,
  agent TEXT NOT NULL,
  client TEXT NOT NULL,
  attribution_confidence TEXT NOT NULL,
  provenance TEXT NOT NULL,
  input_tokens INTEGER NOT NULL,
  output_tokens INTEGER NOT NULL,
  cache_creation_tokens INTEGER NOT NULL,
  cache_read_tokens INTEGER NOT NULL,
  reasoning_output_tokens INTEGER NOT NULL,
  total_tokens INTEGER NOT NULL,
  event_count INTEGER NOT NULL,
  session_count INTEGER NOT NULL,
  fact_count INTEGER NOT NULL,
  -- Backfilled from 0014: same rationale as usage_hourly_rollups.total_cost above.
  total_cost REAL,
  PRIMARY KEY (date, source_id, machine_id, os_user, ai_provider, ai_account_id, agent, client, attribution_confidence, provenance)
);

CREATE INDEX IF NOT EXISTS idx_usage_hourly_rollups_bucket
  ON usage_hourly_rollups(bucket_start);

CREATE INDEX IF NOT EXISTS idx_usage_daily_rollups_date
  ON usage_daily_rollups(date);

-- Backfilled from 0014: julianday() range predicates on window_start/bucket_start
-- (read-model/db.ts periodWhere) can't use a plain column index once the column is
-- wrapped in julianday(); these expression indexes match that exact predicate shape.
CREATE INDEX IF NOT EXISTS idx_usage_hourly_facts_window_julianday
  ON usage_hourly_facts(julianday(window_start));

CREATE INDEX IF NOT EXISTS idx_usage_hourly_rollups_bucket_julianday
  ON usage_hourly_rollups(julianday(bucket_start));

CREATE INDEX IF NOT EXISTS idx_usage_daily_rollups_bucket_julianday
  ON usage_daily_rollups(julianday(bucket_start));

CREATE INDEX IF NOT EXISTS idx_source_accuracy_status
  ON source_accuracy(accuracy_status, source_id, agent);

CREATE UNIQUE INDEX IF NOT EXISTS idx_usage_hourly_facts_unique_hour
  ON usage_hourly_facts(
    source_id, agent, client, window_start, window_end,
    ai_provider, ai_account_id, attribution_confidence, provenance
  );

-- Durable authoritative coverage also protects keys never received before the scan.
CREATE TABLE IF NOT EXISTS usage_reconciliation_ranges (
  source_id TEXT NOT NULL,
  agent TEXT NOT NULL,
  provenance TEXT NOT NULL,
  coverage_start TEXT NOT NULL,
  coverage_end TEXT NOT NULL,
  observed_at TEXT NOT NULL,
  PRIMARY KEY (source_id, agent, provenance, coverage_start, coverage_end)
);

-- The queue is marked by canonical fact mutations in the same transaction.
-- #287：登记的是 UTC 日；Worker 按统计时区换算成本地日再重算（触发器里拿不到时区规则）。
CREATE TABLE IF NOT EXISTS usage_rollup_dirty_days (
  date TEXT NOT NULL PRIMARY KEY
);

CREATE TRIGGER IF NOT EXISTS usage_rollup_dirty_insert
AFTER INSERT ON usage_hourly_facts
BEGIN
  INSERT INTO usage_rollup_dirty_days (date) VALUES (date(NEW.window_start)) ON CONFLICT(date) DO NOTHING;
END;

CREATE TRIGGER IF NOT EXISTS usage_rollup_dirty_delete
AFTER DELETE ON usage_hourly_facts
BEGIN
  INSERT INTO usage_rollup_dirty_days (date) VALUES (date(OLD.window_start)) ON CONFLICT(date) DO NOTHING;
END;

-- Backfilled from 0014 P1（Codex 审查）：WHEN 条件曾经不含 total_cost，只改
-- total_cost（其它列不变）的 UPDATE 不会把当天标脏，rollup 的 sum(total_cost)
-- 永远不会重算——0014 的 total_cost 回填对这类后续更新形同虚设。NULL 用 IS NOT 比较。
CREATE TRIGGER IF NOT EXISTS usage_rollup_dirty_update
AFTER UPDATE ON usage_hourly_facts
WHEN OLD.source_id IS NOT NEW.source_id OR OLD.machine_id IS NOT NEW.machine_id
  OR OLD.os_user IS NOT NEW.os_user OR OLD.ai_provider IS NOT NEW.ai_provider
  OR OLD.ai_account_id IS NOT NEW.ai_account_id OR OLD.agent IS NOT NEW.agent
  OR OLD.client IS NOT NEW.client OR OLD.window_start IS NOT NEW.window_start
  OR OLD.window_end IS NOT NEW.window_end OR OLD.attribution_confidence IS NOT NEW.attribution_confidence
  OR OLD.provenance IS NOT NEW.provenance OR OLD.input_tokens IS NOT NEW.input_tokens
  OR OLD.output_tokens IS NOT NEW.output_tokens OR OLD.cache_creation_tokens IS NOT NEW.cache_creation_tokens
  OR OLD.cache_read_tokens IS NOT NEW.cache_read_tokens OR OLD.reasoning_output_tokens IS NOT NEW.reasoning_output_tokens
  OR OLD.total_tokens IS NOT NEW.total_tokens OR OLD.total_cost IS NOT NEW.total_cost
  OR OLD.event_count IS NOT NEW.event_count OR OLD.session_count IS NOT NEW.session_count
BEGIN
  INSERT INTO usage_rollup_dirty_days (date) VALUES (date(OLD.window_start)) ON CONFLICT(date) DO NOTHING;
  INSERT INTO usage_rollup_dirty_days (date) VALUES (date(NEW.window_start)) ON CONFLICT(date) DO NOTHING;
END;

-- Backfilled from 0012: preserve historical limit window snapshots for quota analytics.
-- 账户证据列由 0017 追加；新库初始化也须运行 0017（或全部迁移）。
CREATE TABLE IF NOT EXISTS limit_window_history (
  source_id TEXT NOT NULL,
  provider TEXT NOT NULL,
  window TEXT NOT NULL,
  used_percent REAL NOT NULL,
  remaining_percent REAL NOT NULL,
  reset_at TEXT NOT NULL,
  window_duration_minutes INTEGER NOT NULL,
  source_type TEXT NOT NULL,
  confidence TEXT NOT NULL,
  status TEXT NOT NULL,
  observed_at TEXT NOT NULL,
  recorded_at TEXT NOT NULL,
  PRIMARY KEY (source_id, provider, window, observed_at)
);

CREATE INDEX IF NOT EXISTS idx_limit_window_history_lookup
  ON limit_window_history (source_id, provider, window, observed_at DESC);

-- Backfilled from 0013: #183-b 官方额度持续校准的存储层（账户指纹观察 + 每日系数结果）。
CREATE TABLE IF NOT EXISTS account_observations (
  source_id TEXT NOT NULL,
  provider TEXT NOT NULL,
  account_fingerprint TEXT NOT NULL,
  first_seen_at TEXT NOT NULL,
  last_seen_at TEXT NOT NULL,
  PRIMARY KEY (source_id, provider, account_fingerprint)
);

-- Backfilled from 0016: #287 账户资料（展示名 + 套餐时间段）。
CREATE TABLE IF NOT EXISTS account_profiles (
  provider TEXT NOT NULL,
  account_fingerprint TEXT NOT NULL,
  plan TEXT NOT NULL,
  label TEXT,
  first_seen_at TEXT NOT NULL,
  last_seen_at TEXT NOT NULL,
  PRIMARY KEY (provider, account_fingerprint, plan)
);

CREATE TABLE IF NOT EXISTS quota_calibration (
  provider TEXT NOT NULL,
  model_family TEXT NOT NULL,
  coef REAL NOT NULL,
  effective_delta_u REAL NOT NULL,
  backtest_max_err REAL,
  grade TEXT NOT NULL,
  sample_intervals INTEGER NOT NULL,
  fitted_at TEXT NOT NULL,
  formula_version TEXT NOT NULL,
  PRIMARY KEY (provider, model_family)
);

CREATE INDEX IF NOT EXISTS idx_limit_window_history_provider
  ON limit_window_history (provider, window, observed_at DESC);

-- Device credentials are source-scoped; raw credentials and enrollment secrets never enter D1.
CREATE TABLE IF NOT EXISTS device_enrollment_requests (
  request_id TEXT PRIMARY KEY,
  user_code TEXT NOT NULL UNIQUE,
  request_secret_hash TEXT NOT NULL,
  credential_hash TEXT NOT NULL UNIQUE,
  source_ids TEXT NOT NULL,
  machine TEXT NOT NULL,
  os_user TEXT NOT NULL,
  platform TEXT NOT NULL CHECK(platform IN ('linux','darwin')),
  read_requested INTEGER NOT NULL CHECK(read_requested IN (0,1)),
  status TEXT NOT NULL DEFAULT 'pending' CHECK(status IN ('pending','approved','denied')),
  created_at TEXT NOT NULL,
  expires_at TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS device_enrollment_expiry ON device_enrollment_requests(expires_at);
CREATE TABLE IF NOT EXISTS device_credentials (
  credential_hash TEXT PRIMARY KEY,
  request_id TEXT NOT NULL UNIQUE,
  source_ids TEXT NOT NULL,
  read_allowed INTEGER NOT NULL CHECK(read_allowed IN (0,1)),
  approved_at TEXT NOT NULL,
  revoked_at TEXT
);
CREATE TABLE IF NOT EXISTS device_enrollment_budget (
  hour TEXT PRIMARY KEY,
  count INTEGER NOT NULL CHECK(count BETWEEN 0 AND 32)
);

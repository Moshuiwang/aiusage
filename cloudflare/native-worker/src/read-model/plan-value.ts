import { estimate } from "./api-value";
import { cacheCreation1hTokensSql } from "./db";

type Provider = "codex" | "claude" | "google";
type ValueDay = { day: string; nano: number; tokens: number; priced: number };
type PlanAccount = {
  id: string; provider: Provider; plan: string;
  firstSeenAt: string; lastSeenAt: string; firstDay: string; lastDay: string;
  days: ValueDay[];
};
type PlanUsageRow = {
  provider: Provider; id: string; plan: string; first_seen: string; last_seen: string;
  first_day: string; last_day: string; day: string | null; price_day: string | null; model_name: string | null;
  input_tokens: number; output_tokens: number; cache_creation_tokens: number; cache_read_tokens: number; total_tokens: number;
  cache_creation_1h_tokens: number;
};

function providerColumn(column: string): string {
  return `CASE lower(trim(${column}))
    WHEN 'openai' THEN 'codex' WHEN 'codex' THEN 'codex'
    WHEN 'anthropic' THEN 'claude' WHEN 'claude' THEN 'claude' END`;
}

// Observations are compact first/last ranges. Do not apply today's login to historical scans.
// The writer can suppress a repeated observation for up to six hours. Allow that lag only
// at the latest end of a range and stop it at any competing first observation.
const QUERY = `
  WITH source_ranges AS (
    SELECT source_id, ${providerColumn("provider")} AS provider, account_fingerprint AS id,
           MIN(julianday(first_seen_at)) AS first_seen, MAX(julianday(last_seen_at)) AS last_seen
    FROM account_observations
    GROUP BY source_id, 2, account_fingerprint
  ), sources AS MATERIALIZED (
    SELECT s.*,
      MIN(s.last_seen + 0.25, COALESCE((
        SELECT MIN(c.first_seen) FROM source_ranges c
        WHERE c.source_id = s.source_id AND c.provider = s.provider AND c.id <> s.id
          AND c.last_seen >= s.last_seen
      ), s.last_seen + 0.25)) AS through
    FROM source_ranges s WHERE s.provider IS NOT NULL
  ), plan_ranges AS (
    SELECT ${providerColumn("provider")} AS provider, account_fingerprint AS id, lower(trim(plan)) AS plan,
           MIN(julianday(first_seen_at)) AS first_seen, MAX(julianday(last_seen_at)) AS last_seen
    FROM account_profiles
    WHERE lower(trim(plan)) NOT IN ('', 'unknown')
    GROUP BY 1, 2, 3
  ), plans AS MATERIALIZED (
    SELECT p.*,
      MIN(p.last_seen + 0.25, COALESCE((
        SELECT MIN(c.first_seen) FROM plan_ranges c
        WHERE c.provider = p.provider AND c.id = p.id AND c.plan <> p.plan
          AND c.last_seen >= p.last_seen
      ), p.last_seen + 0.25)) AS through
    FROM plan_ranges p
    WHERE p.provider IS NOT NULL AND p.last_seen >= julianday(?1) AND p.first_seen <= julianday(?2)
  ), antigravity_facts AS MATERIALIZED (
    SELECT f.fact_id, julianday(f.window_start) AS started, date(f.window_start, '+8 hours') AS day,
           date(f.window_start) AS price_day, f.total_tokens
    FROM usage_hourly_facts f INDEXED BY idx_usage_hourly_facts_window_julianday
    WHERE ?3 = 1
      AND julianday(f.window_start) >= julianday(?4) AND julianday(f.window_start) < julianday(?2)
      AND f.total_tokens > 0 AND julianday(f.window_end) > julianday(f.window_start)
      AND (
        lower(trim(f.ai_provider)) = 'antigravity'
        OR (lower(trim(f.ai_provider)) IN ('google', 'gemini') AND (
          lower(trim(f.agent)) = 'antigravity' OR lower(trim(f.client)) = 'antigravity'
          OR f.provenance = 'mswusage_antigravity_token_count'
        ))
      )
  ), catalog AS (
    SELECT provider, id, plan, first_seen, last_seen FROM plans
    UNION ALL
    SELECT 'google', 'agy-all', 'antigravity', MIN(started), MAX(started)
    FROM antigravity_facts
    HAVING COUNT(*) > 0
  ), facts AS MATERIALIZED (
    SELECT f.fact_id, s.provider, s.id, p.plan, date(f.window_start) AS day, date(f.window_start) AS price_day, f.total_tokens
    FROM usage_hourly_facts f INDEXED BY idx_usage_hourly_facts_window_julianday
    JOIN sources s ON s.source_id = f.source_id AND s.provider = ${providerColumn("f.ai_provider")}
    JOIN plans p ON p.provider = s.provider AND p.id = s.id
    WHERE julianday(f.window_start) >= MAX(julianday(?1), COALESCE((SELECT MIN(first_seen) FROM plans), julianday(?2)))
      AND julianday(f.window_start) < julianday(?2)
      AND f.total_tokens > 0
      AND julianday(f.window_end) > julianday(f.window_start)
      AND julianday(f.window_start) >= MAX(s.first_seen, p.first_seen)
      AND julianday(f.window_end) <= MIN(s.through, p.through)
      AND NOT EXISTS (
        SELECT 1 FROM source_ranges c
        WHERE c.source_id = s.source_id AND c.provider = s.provider AND c.id <> s.id
          AND c.first_seen < julianday(f.window_end) AND c.last_seen >= julianday(f.window_start)
      )
      AND NOT EXISTS (
        SELECT 1 FROM plan_ranges c
        WHERE c.provider = p.provider AND c.id = p.id AND c.plan <> p.plan
          AND c.first_seen < julianday(f.window_end) AND c.last_seen >= julianday(f.window_start)
      )
    UNION ALL
    SELECT fact_id, 'google', 'agy-all', 'antigravity', day, price_day, total_tokens FROM antigravity_facts
  ), totals AS (
    SELECT provider, id, plan, day, NULL AS price_day, NULL AS model_name,
           0 AS input_tokens, 0 AS output_tokens, 0 AS cache_creation_tokens, 0 AS cache_read_tokens,
           SUM(total_tokens) AS total_tokens, 0 AS cache_creation_1h_tokens
    FROM facts
    GROUP BY provider, id, plan, day
  ), models AS (
    SELECT f.provider, f.id, f.plan, f.day, f.price_day, m.model AS model_name,
           m.input_tokens, m.output_tokens, m.cache_creation_tokens, m.cache_read_tokens,
           m.total_tokens, f.total_tokens AS fact_tokens,
           ${cacheCreation1hTokensSql("m")} AS cache_creation_1h_tokens,
           SUM(MAX(m.total_tokens, 0)) OVER (PARTITION BY f.fact_id) AS model_tokens
    FROM facts f
    JOIN usage_hourly_models m ON m.fact_id = f.fact_id
  ), daily_models AS (
    SELECT provider, id, plan, day, price_day, model_name, SUM(input_tokens) AS input_tokens,
           SUM(output_tokens) AS output_tokens, SUM(cache_creation_tokens) AS cache_creation_tokens,
           SUM(cache_read_tokens) AS cache_read_tokens, SUM(total_tokens) AS total_tokens,
           SUM(cache_creation_1h_tokens) AS cache_creation_1h_tokens
    FROM models
    WHERE model_tokens <= fact_tokens AND total_tokens > 0
      AND MIN(input_tokens, output_tokens, cache_creation_tokens, cache_read_tokens) >= 0
      AND total_tokens = input_tokens + output_tokens + cache_creation_tokens + cache_read_tokens
    GROUP BY provider, id, plan, day, price_day, model_name
  ), usage AS (
    SELECT * FROM totals
    UNION ALL
    SELECT * FROM daily_models
  )
  SELECT p.provider, p.id, p.plan,
         strftime('%Y-%m-%dT%H:%M:%fZ', p.first_seen) AS first_seen,
         strftime('%Y-%m-%dT%H:%M:%fZ', p.last_seen) AS last_seen,
         date(p.first_seen, CASE WHEN p.provider = 'google' THEN '+8 hours' ELSE '+0 hours' END) AS first_day,
         date(p.last_seen, CASE WHEN p.provider = 'google' THEN '+8 hours' ELSE '+0 hours' END) AS last_day,
         u.day, u.price_day, u.model_name, u.input_tokens, u.output_tokens, u.cache_creation_tokens,
         u.cache_read_tokens, u.total_tokens, u.cache_creation_1h_tokens
  FROM catalog p LEFT JOIN usage u ON u.provider = p.provider AND u.id = p.id AND u.plan = p.plan
  ORDER BY p.provider, p.id, p.plan, u.day
`;

export async function buildPlanValue(db: D1Database, now: Date, includeAntigravity = false): Promise<{ accounts: PlanAccount[] }> {
  // Include the six complete UTC calendar months preceding the current partial month.
  const start = new Date(Date.UTC(now.getUTCFullYear(), now.getUTCMonth() - 6, 1));
  // AGY follows the homepage's Beijing calendar for reporting and keeps UTC for prices.
  const beijingOffset = 8 * 60 * 60 * 1000;
  const beijingNow = new Date(now.getTime() + beijingOffset);
  const beijingStart = new Date(Date.UTC(beijingNow.getUTCFullYear(), beijingNow.getUTCMonth() - 6, 1) - beijingOffset);
  const { results } = await db.prepare(QUERY)
    .bind(start.toISOString(), now.toISOString(), Number(includeAntigravity), beijingStart.toISOString()).all<PlanUsageRow>();
  const accounts = new Map<string, { summary: PlanAccount; days: Map<string, ValueDay> }>();
  for (const row of results) {
    const key = JSON.stringify([row.provider, row.id, row.plan]);
    let entry = accounts.get(key);
    if (!entry) {
      const summary = {
        id: row.id, provider: row.provider, plan: row.plan,
        firstSeenAt: row.first_seen, lastSeenAt: row.last_seen,
        firstDay: row.first_day, lastDay: row.last_day, days: [],
      };
      entry = { summary, days: new Map() };
      accounts.set(key, entry);
    }
    if (!row.day) continue;
    let value = entry.days.get(row.day);
    if (!value) {
      value = { day: row.day, nano: 0, tokens: 0, priced: 0 };
      entry.days.set(row.day, value);
      entry.summary.days.push(value);
    }
    if (row.model_name === null) {
      value.tokens = row.total_tokens;
    } else {
      const nano = estimate({ ...row, model_name: row.model_name, date: row.day, priceDay: row.price_day ?? row.day });
      if (nano !== null) {
        value.nano += nano;
        value.priced += row.total_tokens;
      }
    }
  }
  return { accounts: Array.from(accounts.values(), ({ summary }) => summary) };
}

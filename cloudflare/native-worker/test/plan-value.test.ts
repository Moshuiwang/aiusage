import { expect, test } from "vitest";
import { withWorker } from "./golden/harness";

const now = "2026-12-15T12:00:00Z";

function observation(db: D1Database, source: string, provider: string, account: string, first: string, last: string) {
  return db.prepare("INSERT INTO account_observations VALUES (?, ?, ?, ?, ?)").bind(source, provider, account, first, last);
}

function plan(db: D1Database, provider: string, account: string, name: string, first: string, last: string) {
  return db.prepare("INSERT INTO account_profiles VALUES (?, ?, ?, ?, ?, ?)").bind(provider, account, name, null, first, last);
}

function fact(
  db: D1Database, id: string, source: string, provider: string, start: string, end: string,
  tokens = 100, model = "gpt-6-sol", modelTokens = tokens, agent = "codex",
  cacheCreation = 0, metadata: string | null = null,
) {
  return [
    db.prepare(`INSERT INTO usage_hourly_facts (
      fact_id, source_id, machine_id, os_user, ai_provider, ai_account_id, agent, client, window_start, window_end,
      timezone, input_tokens, cache_creation_tokens, total_tokens, attribution_confidence, provenance, first_seen_at, last_seen_at
    ) VALUES (?, ?, ?, 'test', ?, 'unconfirmed', ?, ?, ?, ?, 'UTC', ?, ?, ?, 'unconfirmed', 'mswusage', ?, ?)`)
      .bind(id, source, source, provider, agent, agent, start, end, tokens - cacheCreation, cacheCreation, tokens, end, end),
    db.prepare(`INSERT INTO usage_hourly_models (
      fact_id, model, input_tokens, cache_creation_tokens, total_tokens, metadata_json, first_seen_at, last_seen_at
    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?)`).bind(id, model, modelTokens - cacheCreation, cacheCreation, modelTokens, metadata, end, end),
  ];
}

test("plan value clamps each hour's 1h writes and treats missing or invalid metadata as 5m writes", async () => {
  await withWorker({ now }, async ({ db, fetchRaw }) => {
    const day = "2026-12-14";
    const at = (hour: number) => `${day}T${String(hour).padStart(2, "0")}:00:00Z`;
    const metadata = [
      '{"cache_creation_1h_tokens":40}',
      null,
      '{broken',
      '{"cache_creation_1h_tokens":150}',
      '{"cache_creation_1h_tokens":-25}',
      '{"cache_creation_1h_tokens":"95"}',
      '{"cache_creation_1h_tokens":99.5}',
      '{"cache_creation_1h_tokens":true}',
      '{}',
    ];
    await db.batch([
      observation(db, "laptop", "claude", "account", at(0), now),
      plan(db, "claude", "account", "pro", at(0), now),
      ...metadata.flatMap((json, hour) =>
        fact(db, `cache-${hour}`, "laptop", "claude", at(hour), at(hour + 1),
          100, "claude-opus-5", 100, "claude", 100, json)),
    ]);
    const response = await fetchRaw({ method: "GET", path: "/api/plan-value", auth: true });
    expect(response.status).toBe(200);
    expect(JSON.parse(response.body.toString()).accounts).toEqual([
      expect.objectContaining({ id: "account", days: [{ day, nano: 6_150_000, tokens: 900, priced: 900 }] }),
    ]);
    expect(response.body.toString()).not.toContain("cache_creation_1h_tokens");
  });
});

test("GET /api/plan-value authenticates and values eligible UTC hours once across devices and plans", async () => {
  await withWorker({ now }, async ({ db, fetchRaw }) => {
    const path = "/api/plan-value";
    expect((await fetchRaw({ method: "GET", path })).status).toBe(401);
    expect((await fetchRaw({ method: "POST", path, auth: true })).status).toBe(405);
    const first = "2026-05-01T00:00:00Z";
    const change = "2026-12-14T08:30:00Z";
    const seen = "2026-12-15T09:00:00Z";
    await db.batch([
      observation(db, "laptop", "codex", "same", first, seen),
      observation(db, "server", "openai", "same", first, seen),
      observation(db, "server", "anthropic", "anthropic", first, seen),
      plan(db, "codex", "same", "plus", first, "2026-12-14T08:00:00Z"),
      plan(db, "openai", "same", "pro", change, seen),
      plan(db, "claude", "anthropic", "max_5x", first, seen),
      ...fact(db, "too-old", "laptop", "openai", "2026-05-31T23:00:00Z", "2026-06-01T00:00:00Z"),
      ...fact(db, "first-month", "laptop", "openai", "2026-06-01T00:00:00Z", "2026-06-01T01:00:00Z"),
      ...fact(db, "first-device", "laptop", "openai", "2026-12-15T03:00:00+04:00", "2026-12-15T04:00:00+04:00"),
      ...fact(db, "second-device", "server", "codex", "2026-12-14T23:00:00Z", "2026-12-15T00:00:00Z"),
      ...fact(db, "crosses-change", "laptop", "openai", "2026-12-14T08:00:00Z", "2026-12-14T09:00:00Z"),
      ...fact(db, "before-change", "laptop", "openai", "2026-12-14T07:00:00Z", "2026-12-14T08:00:00Z"),
      ...fact(db, "recent", "laptop", "codex", "2026-12-15T10:00:00Z", "2026-12-15T11:00:00Z", 100, "unpriced"),
      ...fact(db, "overreported", "laptop", "codex", "2026-12-15T09:00:00Z", "2026-12-15T10:00:00Z", 100, "gpt-6-sol", 200),
      ...fact(db, "unobserved", "unmapped", "codex", "2026-12-14T07:00:00Z", "2026-12-14T08:00:00Z"),
      ...fact(db, "other-provider", "server", "google", "2026-12-14T07:00:00Z", "2026-12-14T08:00:00Z", 100, "claude-opus-5"),
      ...fact(db, "claude", "server", "anthropic", "2026-12-14T07:00:00Z", "2026-12-14T08:00:00Z", 100, "claude-opus-5-high"),
    ]);
    const response = await fetchRaw({ method: "GET", path, auth: true });
    expect(response.status).toBe(200);
    expect(JSON.parse(response.body.toString()).accounts).toEqual([
      expect.objectContaining({ provider: "claude", id: "anthropic", plan: "max_5x", days: [
        { day: "2026-12-14", nano: 500_000, tokens: 100, priced: 100 },
      ] }),
      expect.objectContaining({ provider: "codex", id: "same", plan: "plus", firstDay: "2026-05-01", lastDay: "2026-12-14", days: [
        { day: "2026-06-01", nano: 200_000, tokens: 100, priced: 100 },
        { day: "2026-12-14", nano: 200_000, tokens: 100, priced: 100 },
      ] }),
      expect.objectContaining({ provider: "codex", id: "same", plan: "pro", firstSeenAt: "2026-12-14T08:30:00.000Z", lastSeenAt: "2026-12-15T09:00:00.000Z", days: [
        { day: "2026-12-14", nano: 400_000, tokens: 200, priced: 200 },
        { day: "2026-12-15", nano: 0, tokens: 200, priced: 0 },
      ] }),
    ]);
  });
});

test("history skips overlapping source observations and plans that cannot be distinguished", async () => {
  await withWorker({ now }, async ({ db, fetchRaw }) => {
    const day = "2026-12-14";
    const at = (hour: string) => `${day}T${hour}:00:00Z`;
    await db.batch([
      observation(db, "source", "codex", "old", at("00"), at("12")),
      observation(db, "source", "openai", "new", at("10"), at("20")),
      plan(db, "codex", "old", "plus", at("00"), at("12")),
      plan(db, "codex", "new", "pro", at("10"), at("20")),
      plan(db, "codex", "new", "team", at("15"), at("17")),
      ...fact(db, "only-old", "source", "openai", at("08"), at("09")),
      ...fact(db, "conflicting-accounts", "source", "openai", at("11"), at("12")),
      ...fact(db, "only-new", "source", "openai", at("13"), at("14")),
      ...fact(db, "conflicting-plans", "source", "openai", at("16"), at("17")),
    ]);
    const response = await fetchRaw({ method: "GET", path: "/api/plan-value", auth: true });
    expect(response.status).toBe(200);
    expect(JSON.parse(response.body.toString()).accounts).toEqual([
      expect.objectContaining({ id: "new", plan: "pro", days: [{ day, nano: 200_000, tokens: 100, priced: 100 }] }),
      expect.objectContaining({ id: "new", plan: "team", days: [] }),
      expect.objectContaining({ id: "old", plan: "plus", days: [{ day, nano: 200_000, tokens: 100, priced: 100 }] }),
    ]);
  });
});

test("AGY opt-in values Google-backed tool usage across devices without mixing independent subscriptions", async () => {
  await withWorker({ now }, async ({ db, fetchRaw }) => {
    const path = "/api/plan-value";
    const first = "2026-09-14T23:00:00Z";
    const firstEnd = "2026-09-15T00:00:00Z";
    const last = "2026-12-15T03:00:00+04:00";
    const lastEnd = "2026-12-15T04:00:00+04:00";
    await db.batch([
      observation(db, "server", "claude", "claude-id", first, now),
      plan(db, "claude", "claude-id", "pro", first, now),
      ...fact(db, "agy-old", "laptop", "antigravity", first, firstEnd, 100, "gemini-3.8-flash"),
      ...fact(db, "agy-other-device", "server", "google", first, firstEnd, 100, "claude-opus-5-high", 100, "antigravity"),
      ...fact(db, "agy-unpriced", "laptop", "antigravity", last, lastEnd, 300, "unknown"),
      ...fact(db, "other-google-tool", "server", "google", last, lastEnd, 100, "gemini-3.8-flash", 100, "gemini"),
      ...fact(db, "claude", "server", "anthropic", last, lastEnd, 100, "claude-opus-5-high", 100, "claude"),
    ]);
    const accounts = async (suffix: string) => {
      const response = await fetchRaw({ method: "GET", path: path + suffix, auth: true });
      expect(response.status).toBe(200);
      return JSON.parse(response.body.toString()).accounts;
    };
    const claude = expect.objectContaining({ provider: "claude", id: "claude-id", days: [
      { day: "2026-12-14", nano: 500_000, tokens: 100, priced: 100 },
    ] });
    expect(await accounts("")).toEqual([claude]);
    expect(await accounts("?include=google")).toEqual([claude]);
    expect(await accounts("?include=agy")).toEqual([claude, {
      id: "agy-all", provider: "google", plan: "antigravity",
      firstDay: "2026-09-15", lastDay: "2026-12-15",
      firstSeenAt: "2026-09-14T23:00:00.000Z", lastSeenAt: "2026-12-14T23:00:00.000Z",
      days: [
        { day: "2026-09-15", nano: 575_000, tokens: 200, priced: 200 },
        { day: "2026-12-15", nano: 0, tokens: 300, priced: 0 },
      ],
    }]);
  });
});

test("AGY follows Beijing month boundaries while price changes take effect in UTC", async () => {
  await withWorker({ now: "2027-01-01T12:00:00Z" }, async ({ db, fetchRaw }) => {
    const agyFact = (id: string, start: string, end: string) =>
      fact(db, id, "ag-device", "antigravity", start, end, 100, "gemini-3.8-flash");
    await db.batch([
      ...agyFact("before-earliest-month", "2026-06-30T15:00:00Z", "2026-06-30T16:00:00Z"),
      ...agyFact("first-beijing-hour", "2026-06-30T16:00:00Z", "2026-06-30T17:00:00Z"),
      ...agyFact("before-beijing-new-year", "2026-12-31T15:00:00Z", "2026-12-31T16:00:00Z"),
      ...agyFact("first-beijing-hour-of-year", "2026-12-31T16:00:00Z", "2026-12-31T17:00:00Z"),
      ...agyFact("new-utc-price", "2027-01-01T00:00:00Z", "2027-01-01T01:00:00Z"),
    ]);
    const response = await fetchRaw({ method: "GET", path: "/api/plan-value?include=agy", auth: true });
    expect(response.status).toBe(200);
    expect(JSON.parse(response.body.toString()).accounts).toEqual([expect.objectContaining({
      firstDay: "2026-07-01", firstSeenAt: "2026-06-30T16:00:00.000Z", lastDay: "2027-01-01",
      days: [
        { day: "2026-07-01", nano: 75_000, tokens: 100, priced: 100 },
        { day: "2026-12-31", nano: 75_000, tokens: 100, priced: 100 },
        { day: "2027-01-01", nano: 225_000, tokens: 200, priced: 200 },
      ],
    })]);
  });
});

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
  tokens = 100, model = "gpt-6-sol", modelTokens = tokens,
) {
  return [
    db.prepare(`INSERT INTO usage_hourly_facts (
      fact_id, source_id, machine_id, os_user, ai_provider, ai_account_id, agent, client, window_start, window_end,
      timezone, input_tokens, total_tokens, attribution_confidence, provenance, first_seen_at, last_seen_at
    ) VALUES (?, ?, ?, 'test', ?, 'unconfirmed', 'codex', 'codex', ?, ?, 'UTC', ?, ?, 'unconfirmed', 'mswusage', ?, ?)`)
      .bind(id, source, source, provider, start, end, tokens, tokens, end, end),
    db.prepare(`INSERT INTO usage_hourly_models (
      fact_id, model, input_tokens, total_tokens, first_seen_at, last_seen_at
    ) VALUES (?, ?, ?, ?, ?, ?)`).bind(id, model, modelTokens, modelTokens, end, end),
  ];
}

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

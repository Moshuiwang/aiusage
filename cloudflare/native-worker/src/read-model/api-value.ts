import { itemKey, type ModelRow, type ProviderUsageTotals } from "./shared";

// USD per million tokens: standard text, short context, with a separate Claude 1h cache write rate.
// Reviewed 2026-12-13. Earlier usage at a reference rate is flagged, never historical billing.
// https://developers.openai.com/api/docs/pricing and /api/docs/models/<model>
// Claude 1h multiplier reviewed 2026-12-22: https://platform.claude.com/docs/en/about-claude/pricing
// https://ai.google.dev/gemini-api/docs/pricing
type Rate = [input: number, output: number, write: number | null, read: number];
const rates = new Map<string, Rate>([
  ["gpt-6.3-astra", [8, 40, 10, .4]],
  ["gpt-6.2-astra", [8, 40, 10, .4]],
  ["gpt-6.2-sol", [2, 10, 2.5, .1]],
  ["gpt-6.1-sol", [2, 10, 2.5, .1]],
  ["gpt-6.1-terra", [1, 5, 1.25, .05]],
  ["gpt-6-astra", [10, 50, 12.5, 1]],
  ["gpt-6-sol", [2, 10, 2.5, .2]],
  ["gpt-6-luna", [.1, .5, .125, .01]],
  ["gpt-5.6-luna", [.2, 1.2, null, .02]],
  ["gpt-5.6-sol", [5, 30, 6.25, .5]],
  ["gpt-5.6-terra", [2, 12, null, .2]],
  ["claude-fable-5-2", [8, 40, 10, .2]],
  ["claude-fable-5-1", [10, 50, 12.5, .25]],
  // Claude 5.6 rates checked 2026-12-22.
  ["claude-opus-5-6", [4, 20, 5, .2]],
  ["claude-sonnet-5-6", [2, 10, 2.5, .1]],
  ["claude-opus-5-5", [4, 20, 5, .2]],
  ["claude-sonnet-5-5", [2, 10, 2.5, .1]],
  ["claude-haiku-5-5", [.1, .5, .125, .01]],
  ["claude-opus-5", [5, 25, 6.25, .5]],
  ["claude-sonnet-5", [2, 10, 2.5, .2]],
  ["claude-opus-4-8", [5, 25, 6.25, .5]],
  ["claude-opus-4-7", [5, 25, 6.25, .5]],
  ["claude-opus-4-6", [5, 25, 6.25, .5]],
  ["claude-sonnet-4-6", [3, 15, 3.75, .3]],
  ["claude-haiku-4-5", [1, 5, 1.25, .1]],
  ["gemini-4-hydrogen", [1.5, 7.5, null, .075]],
  ["gemini-3.5-flash-lite", [.3, 2.5, null, .03]],
  ["gemini-4-carbon", [4, 20, null, .2]],
  ["gemini-4-neon", [3, 15, null, .15]],
  ["gemini-3.8-flash", [.75, 3.75, null, .075]],
  // Checked 2026-12-22 against https://aistudio.google.com/docs/pricing.
  ["gemini-4-helium", [1.5, 7.5, null, .075]],
  ["gemini-3.6-flash", [.75, 3.75, null, .075]],
  ["gemini-3.1-pro-preview", [2, 12, null, .2]],
  ["gemini-3-flash-preview", [.5, 3, null, .05]],
  // Standard peak rate; off-peak is half. https://api-docs.deepseek.com/quick_start/pricing
  ["deepseek-v4-pro", [1.32, 3.96, null, .044]],
  // No official rate found on 2026-12-22, so these use third-party listings.
  // https://models.litellm.ai/models/gemini-4-argon and /gemini-3.7-flash
  ["gemini-4-argon", [2, 10, null, .1]],
  ["gemini-3.7-flash", [.75, 3.75, null, .075]],
  // https://www.getmaxim.ai/bifrost/llm-cost-calculator/provider/openai/model/codex-auto-review
  ["codex-auto-review", [.2, 1.2, null, .02]],
]);
// Client-side variant names, priced as the public model they are named after.
const aliases = new Map<string, string>([
  ["gemini-helium", "gemini-4-helium"],
  ["gemini-4-hydrogen-tiered-high", "gemini-4-hydrogen"],
  ["gemini-4-argon-trial", "gemini-4-argon"],
  ["gemini-4-argon-c", "gemini-4-argon"],
  ["gemini-3.8-flash-n", "gemini-3.8-flash"],
  ["gemini-3.8-flash-tiered", "gemini-3.8-flash"],
  ["gemini-3.7-flash-control", "gemini-3.7-flash"],
  ["gemini-3.7-flash-exp-a", "gemini-3.7-flash"],
  ["gemini-3.7-flash-exp-b", "gemini-3.7-flash"],
  ["gemini-3-flash-a", "gemini-3-flash-preview"],
  ["claude-opus-4-6-thinking", "claude-opus-4-6"],
  ["claude-haiku-4-5-20251001", "claude-haiku-4-5"],
]);
const reviewed = "2026-12-13";
const claudeCacheWrite1h = {
  source_field: "cache_creation_1h_tokens",
  model_prefix: "claude-",
  input_multiplier: 2,
  missing: "price_as_5m",
} as const;
const changes = new Map<string, [string, Rate][]>([
  ["gemini-3.8-flash", [["2027-01-01", [1.5, 7.5, null, .15]]]],
  ["gemini-3.6-flash", [["2027-01-01", [1.5, 7.5, null, .15]]]],
  ["gemini-4-argon", [["2026-12-01", [4, 20, null, .2]]]],
]);

// Archive the exact rate inputs with each backup, independently of future deployments.
export function pricingSnapshot() {
  return {
    schema_version: 1, reviewed, currency: "USD", denominator: 1_000_000,
    fields: ["input_tokens", "output_tokens", "cache_creation_tokens", "cache_read_tokens"],
    tier: "standard_short_context",
    cache_write_1h: claudeCacheWrite1h,
    rates: Object.fromEntries(rates), changes_utc: Object.fromEntries(changes),
    aliases: Object.fromEntries(aliases),
    claude_effort_suffixes: ["low", "medium", "high", "max"],
  };
}

export function estimate(row: Pick<ModelRow, "model_name" | "date" | "priceDay" | "input_tokens"
  | "output_tokens" | "cache_creation_tokens" | "cache_creation_1h_tokens" | "cache_read_tokens" | "total_tokens">): number | null {
  const raw = row.model_name.toLowerCase();
  const base = raw.startsWith(claudeCacheWrite1h.model_prefix) ? raw.replace(/-(low|medium|high|max)$/, "") : raw;
  const id = aliases.get(base) ?? base;
  let rate = rates.get(id);
  for (const [day, next] of changes.get(id) ?? []) if ((row.priceDay ?? row.date) >= day) rate = next;
  const counts = [row.input_tokens, row.output_tokens, row.cache_creation_tokens, row.cache_read_tokens];
  if (!rate || counts.some(n => !Number.isSafeInteger(n) || n < 0)
      || counts.reduce((sum, n) => sum + n, 0) !== row.total_tokens) return null;
  const reported1h = row[claudeCacheWrite1h.source_field] ?? 0;
  const writes1h = id.startsWith(claudeCacheWrite1h.model_prefix)
    && Number.isSafeInteger(reported1h) && reported1h >= 0 && reported1h <= row.cache_creation_tokens ? reported1h : 0;
  counts[2] -= writes1h;
  let nano = writes1h * Math.round(rate[0] * claudeCacheWrite1h.input_multiplier * 1000);
  for (const [i, n] of counts.entries()) {
    const price = rate[i];
    if (price === null && n > 0) return null;
    nano += n * Math.round((price ?? 0) * 1000);
  }
  return nano;
}

function subscription(provider: string) {
  switch (provider.toLowerCase()) {
    case "google": case "gemini": case "antigravity": return "Google";
    case "openai": case "codex": return "OpenAI";
    case "anthropic": case "claude": return "Anthropic";
    default: return "未知厂商";
  }
}

type Amount = { tokens: number; priced: number; nano: number; reference: number };
function empty(): Amount { return { tokens: 0, priced: 0, nano: 0, reference: 0 }; }
function group() {
  return { ...empty(), providers: new Map<string, Amount & { models: Map<string, Amount> }>() };
}
function add(target: ReturnType<typeof group>, name: string, model: string, n: number, nano: number | null, reference: boolean) {
  if (n <= 0) return;
  const provider = target.providers.get(name) ?? { ...empty(), models: new Map<string, Amount>() };
  const detail = provider.models.get(model) ?? empty();
  for (const amount of [target, provider, detail]) {
    amount.tokens += n;
    if (nano !== null) {
      amount.nano += nano;
      amount.priced += n;
      if (reference) amount.reference += n;
    }
  }
  provider.models.set(model, detail);
  target.providers.set(name, provider);
}
function serialize(value: ReturnType<typeof group>) {
  const byUsage = (a: Amount, b: Amount) => b.tokens - a.tokens;
  return { ...value, providers: Array.from(value.providers, ([name, p]) => ({
    ...p, name, models: Array.from(p.models, ([name, m]) => ({ ...m, name })).sort(byUsage),
  })).sort(byUsage) };
}

// Reuse the hourly query. Reconcile each subscription independently before combining devices.
export function apiValue(items: Record<string, unknown>[], providers: Map<string, Map<string, ProviderUsageTotals>>, models: ModelRow[]) {
  const total = group();
  const devices = new Map<string, ReturnType<typeof group>>();
  const byItem = new Map<string, Map<string, ModelRow[]>>();
  for (const row of models) {
    const key = itemKey(row.source_id, row.date, row.agent);
    const bucket = byItem.get(key) ?? new Map<string, ModelRow[]>();
    const name = subscription(row.provider ?? "");
    const entries = bucket.get(name) ?? [];
    entries.push(row);
    bucket.set(name, entries);
    byItem.set(key, bucket);
  }
  for (const item of items) {
    const key = itemKey(String(item.source_id), String(item.date), String(item.agent));
    const machine = String(item.machine);
    const device = devices.get(machine) ?? group();
    devices.set(machine, device);
    const amounts = new Map<string, number>();
    for (const [provider, usage] of providers.get(key) ?? []) {
      const name = subscription(provider);
      amounts.set(name, (amounts.get(name) ?? 0) + usage.total_tokens);
    }
    if ([...amounts.values()].reduce((a,b) => a+b, 0) !== item.total_tokens) {
      amounts.clear();
      amounts.set("未知厂商", Number(item.total_tokens));
    }
    for (const [name, n] of amounts) {
      const rows = byItem.get(key)?.get(name) ?? [];
      const assigned = rows.reduce((sum, row) => sum + row.total_tokens, 0);
      const valid = assigned <= n;
      if (valid) for (const row of rows) {
        const nano = estimate(row);
        for (const target of [total, device]) add(target, name, row.model_name, row.total_tokens, nano, (row.priceDay ?? row.date) < reviewed);
      }
      for (const target of [total, device]) add(target, name, "unknown", valid ? n - assigned : n, null, false);
    }
  }
  return { reviewed, total: serialize(total), devices: Object.fromEntries(Array.from(devices, ([id, value]) => [id, serialize(value)])) };
}

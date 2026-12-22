import { expect, test } from "vitest";
import { apiValue, estimate, pricingSnapshot } from "../src/read-model/api-value";
import { itemKey } from "../src/read-model/shared";
const row = {
  source_id: "s", date: "2026-12-13", agent: "antigravity", model_name: "claude-opus-5-5",
  provider: "antigravity", input_tokens: 1_000_000, output_tokens: 1_000_000,
  cache_creation_tokens: 1_000_000, cache_read_tokens: 1_000_000, total_tokens: 4_000_000, cost: null,
};
const ledger = new Map([[itemKey(row.source_id, row.date, row.agent), new Map([
  ["antigravity", {total_tokens: 5_000_000, input_tokens: 2_000_000, output_tokens: 1_000_000, cache_tokens: 2_000_000}],
])]]);
const items = [{ ...row, total_tokens: 5_000_000, machine: "A" }];
test("Claude through a Google subscription, partial dollar coverage", () => {
  const value = apiValue(items, ledger, [row]);
  expect(value.total).toEqual(value.devices.A);
  expect(value.total.providers[0]).toMatchObject({name:"Google", tokens:5_000_000, priced:4_000_000, nano:29_200_000_000});
  expect(value.total.providers[0].models[1]).toMatchObject({name:"unknown", priced:0});
});
test("model identity cannot reassign a subscription or overstate usage", () => {
  expect(apiValue(items, ledger, [row,row]).total.priced).toBe(0);
  expect(apiValue(items, new Map(), [row]).total.providers[0].name).toBe("未知厂商");
  expect(estimate({...row, model_name:"unlisted"})).toBeNull();
  expect(estimate({...row, total_tokens: 3})).toBeNull();
});
test("Claude 5.6 uses its published rates for every token class, with or without an effort suffix", () => {
  const each = {...row, input_tokens:1_000_000, output_tokens:2_000_000, cache_creation_tokens:3_000_000, cache_read_tokens:4_000_000, total_tokens:10_000_000};
  for (const suffix of ["", "-high"]) {
    expect(estimate({...each, model_name:"claude-opus-5-6"+suffix})).toBe(59_800_000_000);
    expect(estimate({...each, model_name:"claude-sonnet-5-6"+suffix})).toBe(29_900_000_000);
  }
});
test("Claude 1h writes use twice the input rate and the remainder uses the 5m rate", () => {
  expect(estimate({ ...row, cache_creation_1h_tokens: 1_000_000 })).toBe(32_200_000_000);
  expect(estimate({ ...row, cache_creation_1h_tokens: 250_000 })).toBe(29_950_000_000);
  expect(estimate({ ...row, model_name: "claude-opus-5-5-high", cache_creation_1h_tokens: 250_000 }))
    .toBe(29_950_000_000);
  expect(estimate({ ...row, model_name: "claude-opus-4-6-thinking-max", cache_creation_1h_tokens: 1_000_000 }))
    .toBe(40_500_000_000);
});
test.each([undefined, 0, -1, 1.5, 1_000_001, 2 ** 53, NaN, Infinity, "250000", true, null])(
  "a missing or invalid Claude 1h count (%s) leaves all writes at the 5m rate",
  (count) => {
    expect(estimate({ ...row, cache_creation_1h_tokens: count as number })).toBe(29_200_000_000);
  },
);
test("a non-Claude model ignores a valid 1h count", () => {
  expect(estimate({ ...row, model_name: "gpt-6-sol", cache_creation_1h_tokens: 1_000_000 })).toBe(14_700_000_000);
});
test("the archived pricing snapshot describes Claude's 1h write rule", () => {
  expect(pricingSnapshot()).toMatchObject({
    schema_version: 1,
    tier: "standard_short_context",
    cache_write_1h: {
      source_field: "cache_creation_1h_tokens", model_prefix: "claude-", input_multiplier: 2,
      missing: "price_as_5m",
    },
  });
});
test("previously unpriced models and client variants use their listed rates", () => {
  const usage = {...row, cache_creation_tokens:0, total_tokens:3_000_000};
  const at = (model_name: string, priceDay = "2026-12-13") => estimate({...usage, model_name, priceDay});
  expect(at("codex-auto-review")).toBe(1_420_000_000);
  expect(at("gemini-4-helium")).toBe(9_075_000_000);
  expect(at("gemini-3.1-pro-preview")).toBe(14_200_000_000);
  expect(at("deepseek-v4-pro")).toBe(5_324_000_000);
  expect(at("gemini-4-argon-trial", "2026-11-30")).toBe(12_100_000_000);
  expect(at("gemini-4-argon-trial", "2026-12-01")).toBe(24_200_000_000);
  expect(at("gemini-3.8-flash-n", "2027-01-01")).toBe(at("gemini-3.8-flash", "2027-01-01"));
  expect(at("gemini-3.7-flash-exp-a")).toBe(4_575_000_000);
  expect(at("gemini-3-flash-a")).toBe(3_550_000_000);
  expect(at("claude-haiku-4-5-20251001")).toBe(6_100_000_000);
  expect(at("claude-opus-4-6-thinking")).toBe(30_500_000_000);
  for (const model of ["gemini-pro-default", "qwen3.8-27b", "unknown"]) expect(at(model)).toBeNull();
});
test("rate boundary follows usage, prior unverified rates are flagged", () => {
  const flash = {...row, model_name:"gemini-3.8-flash", cache_creation_tokens:0, total_tokens:3_000_000};
  expect(estimate({...flash,priceDay:"2026-12-31"})).toBe(4_575_000_000);
  expect(estimate({...flash,priceDay:"2027-01-01"})).toBe(9_150_000_000);
  expect(apiValue(items, ledger, [{...row,priceDay:"2026-12-12"}]).total.reference).toBe(4_000_000);
});

import { withWorker } from "./golden/harness";
import { collectModelPayloads } from "./golden/navigation-models";
import collectorPayloads from "./collector_payload_fixture.json";
test("mobile summary keeps existing clients unchanged and reconciles devices", async () => {
  await withWorker({ now: "2026-09-22T12:00:00+08:00" }, async ({fetchRaw}) => {
    for (const payload of collectModelPayloads("2026-09-21")) {
      expect((await fetchRaw({method:"POST", path:"/ingest", auth:true, body:payload})).status).toBe(200);
    }
    const path = "/api/mobile/summary?period=month&offset=0&statistics=client";
    const read = async (suffix: string) => {
      const response = await fetchRaw({method:"GET", path:path+suffix, auth:true});
      expect(response.status).toBe(200);
      return JSON.parse(response.body.toString());
    };
    expect((await read("")).period.api_value).toBeUndefined();
    const {period,breakdown} = await read("&value=usd");
    expect(period.api_value.total).toMatchObject({tokens:1000, priced:600, reference:600, nano:2 * (85*2000 + 5*200 + 10*10000 + 185*100 + 5*10 + 10*500)});
    for (const device of breakdown.by_machine) {
      expect(period.api_value.devices[device.id].tokens).toBe(device.tokens);
    }
  });
});

test("mobile USD summary prices the cache split persisted by ingest without exposing it", async () => {
  const now = "2026-06-04T12:00:00+08:00";
  const fixture = collectorPayloads.find(({ name }) => name === "partial-ccusage-missing-tool-ledger-ok")!;
  await withWorker({ now }, async ({ fetchRaw }) => {
    const path = "/api/mobile/summary?period=month&offset=0&statistics=client";
    // An upgraded collector re-reports the same hours with only the split added.
    const before = structuredClone(fixture.payload);
    for (const fact of before.usage_hourly_facts ?? []) {
      for (const model of ("model_breakdowns" in fact && fact.model_breakdowns) || []) {
        delete (model as { cache_creation_1h_tokens?: number }).cache_creation_1h_tokens;
      }
    }
    expect((await fetchRaw({
      method: "POST", path: "/ingest", auth: true, body: { ...before, observed_at: "2026-06-04T11:00:00+08:00" },
    })).status).toBe(200);
    const legacy = await fetchRaw({ method: "GET", path: path + "&value=usd", auth: true });
    expect(JSON.parse(legacy.body.toString()).period.api_value.total.providers
      .find(({ name }: { name: string }) => name === "Anthropic")).toMatchObject({ tokens: 5390, nano: 9_037_500 });
    expect((await fetchRaw({
      method: "POST", path: "/ingest", auth: true, body: { ...fixture.payload, observed_at: now },
    })).status).toBe(200);
    const response = await fetchRaw({ method: "GET", path: path + "&value=usd", auth: true });
    expect(response.status).toBe(200);
    expect(response.body.toString()).not.toContain("cache_creation_1h_tokens");
    const { period } = JSON.parse(response.body.toString());
    const claude = period.api_value.total.providers.find(({ name }: { name: string }) => name === "Anthropic");
    expect(claude).toMatchObject({ tokens: 5390, priced: 5390, nano: 9_116_250 });
    const tokenResponse = await fetchRaw({ method: "GET", path, auth: true });
    expect(tokenResponse.status).toBe(200);
    expect(tokenResponse.body.toString()).not.toContain("cache_creation_1h_tokens");
    const summaryResponse = await fetchRaw({ method: "GET", path: path.replace("/mobile", ""), auth: true });
    expect(summaryResponse.status).toBe(200);
    expect(summaryResponse.body.toString()).toContain("model_breakdowns");
    expect(summaryResponse.body.toString()).not.toContain("cache_creation_1h_tokens");
  });
});

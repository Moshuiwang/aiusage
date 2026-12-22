import { buildMobile, buildSummary } from "./read-model";
import { runQuotaCalibration } from "./quota-calibration-cron";
import { hasPendingRollups, HOURLY_ROLLUP_RETENTION_DAYS } from "./read-model/db";
import { buildPlanValue } from "./read-model/plan-value";
import { configureReportingTimezone, currentReportingTimezone, formatDate, isValidClientTimezone } from "./read-model/shared";
import { backupCanonicalTables, MONTHLY_BACKUP_CRON } from "./backup";
import { syncDailyRollupsToSupabase } from "./supabase-sync";
import { handleIngestWrite, handleLimitsWrite, WriteValidationError } from "./write-model";
import { authTokens, isAuthenticated } from "./auth";
import { AUDIT_RETENTION_DAYS, backendMode, buildHealthResponse, referenceTime } from "./health";
import { json } from "./http";
import { deviceRoute, deviceIdentity, ownsPayload, canRead, digest } from "./device-auth";

export interface Env {
  AIUSAGE_DB: D1Database;
  AIUSAGE_BACKUPS?: R2Bucket;
  AIUSAGE_TOKEN?: string;
  AIUSAGE_CLOUD_SUMMARY_TOKEN_SHA256?: string;
  AIUSAGE_DEVICE_ADMIN_TOKEN?: string;
  AIUSAGE_TOKEN_SPECS?: string;
  AIUSAGE_TIMEZONE?: string;
  AIUSAGE_NOW?: string;
  AIUSAGE_CACHE_NAMESPACE?: string;
  AIUSAGE_DISABLE_SUMMARY_CACHE?: string;
  AIUSAGE_BACKEND_MODE?: string;
  AIUSAGE_SUPABASE_URL?: string;
  AIUSAGE_SUPABASE_SECRET_KEY?: string;
}

const SUMMARY_CACHE_TTL_SECONDS = 60;
const CLIENT_WEEK_MONTH_TIMEZONE = "Asia/Shanghai";

export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    configureReportingTimezone(env.AIUSAGE_TIMEZONE);
    if (backendMode(env) === "native_d1_production" && !authTokens(env).length && !env.AIUSAGE_DEVICE_ADMIN_TOKEN?.trim()) {
      return json({
        status: "error",
        error_type: "auth_unconfigured",
        message: "Authentication is not configured",
      }, 503);
    }
    const url = new URL(request.url);
    const deviceResponse = await deviceRoute(request, env);
    if (deviceResponse) return deviceResponse;
    if (url.pathname === "/ingest" || url.pathname === "/ingest-limits") {
      if (request.method !== "POST") {
        return json({ status: "error", error_type: "method_not_allowed", message: "Method not allowed" }, 405);
      }
      const operatorAuthorized = await isAuthenticated(request, env);
      const device = operatorAuthorized ? null : await deviceIdentity(request, env);
      if (!operatorAuthorized && !device) {
        return json({ status: "error", error_type: "http_auth_failed", message: "Invalid or missing token" }, 401);
      }
      let payload: unknown;
      try {
        payload = await request.json();
      } catch (_exc) {
        return json({ status: "error", error_type: "http_schema_invalid", message: "Request body must be valid JSON" }, 400);
      }
      if (device && !ownsPayload(payload, device, url.pathname === "/ingest-limits")) {
        return json({ status: "error", error_type: "device_source_forbidden" }, 403);
      }
      try {
        const result = url.pathname === "/ingest"
          ? await handleIngestWrite(payload, env)
          : await handleLimitsWrite(payload, env);
        return json(result.body, 200, { "X-AIUsage-Rows-Written": String(result.rowsWritten) });
      } catch (exc) {
        if (exc instanceof WriteValidationError) {
          try {
            await recordRejectedIngestAttempt(payload, exc, url.pathname, env);
          } catch (_recordingError) {
            // Rejection telemetry is best-effort and must never change the established response.
          }
          return json({ status: "error", error_type: exc.errorType, message: exc.message }, exc.status);
        }
        return json({ status: "error", error_type: "write_failed", message: "Failed to save data" }, 500);
      }
    }
    if (url.pathname === "/api/health") {
      if (!(await canRead(request, env))) {
        return json({ status: "error", error_type: "auth_required", message: "Authentication required" }, await deviceIdentity(request, env) ? 403 : 401);
      }
      return json(await buildHealthResponse(env));
    }
    if (url.pathname === "/api/plan-value") {
      if (!(await canRead(request, env))) {
        return json({ status: "error", error_type: "auth_required", message: "Authentication required" }, await deviceIdentity(request, env) ? 403 : 401);
      }
      if (request.method !== "GET") {
        return json({ status: "error", error_type: "method_not_allowed", message: "Method not allowed" }, 405);
      }
      const cacheKey = env.AIUSAGE_DISABLE_SUMMARY_CACHE === "true" ? null : await summaryCacheKey(request, env);
      if (cacheKey) {
        try {
          const cached = await caches.default.match(cacheKey);
          if (cached) return cacheResponse(cached, "HIT");
        } catch (_exc) {
          // Cache availability must not affect history reads.
        }
      }
      const includeAntigravity = url.searchParams.get("include") === "agy";
      const response = json(await buildPlanValue(env.AIUSAGE_DB, referenceTime(env), includeAntigravity), 200, summaryResponseHeaders("MISS"));
      if (cacheKey) {
        try {
          await caches.default.put(cacheKey, cacheableSummaryResponse(response.clone()));
        } catch (_exc) {
          // Cache availability must not affect history reads.
        }
      }
      return response;
    }
    if (url.pathname === "/api/summary" || url.pathname === "/api/mobile/summary") {
      const queryTokenHash = env.AIUSAGE_CLOUD_SUMMARY_TOKEN_SHA256;
      const queryToken = request.headers.get("Authorization")?.match(/^Bearer ([^\s]{1,256})$/i)?.[1];
      const cloudSummaryReader = request.method === "GET"
        && url.pathname === "/api/mobile/summary"
        && !!queryTokenHash && !!queryToken
        && (await digest(queryToken)) === queryTokenHash;
      if (!cloudSummaryReader && !(await canRead(request, env))) {
        return json({ status: "error", error_type: "auth_required", message: "Authentication required" }, await deviceIdentity(request, env) ? 403 : 401);
      }
      const rawOffset = url.searchParams.get("offset");
      const requestedDate = url.searchParams.get("date");
      const period = url.searchParams.get("period") ?? "today";
      const clientStatistics = url.searchParams.get("statistics") === "client";
      const offset = rawOffset === null
        ? (clientStatistics && requestedDate === null && ["today", "week", "month"].includes(period) ? 0 : undefined)
        : Number(rawOffset);
      if (rawOffset !== null && (!/^-?\d+$/.test(rawOffset) || !Number.isSafeInteger(offset)
        || offset! > 0 || offset! < -12000 || !["today", "week", "month"].includes(period)
        || (period === "today" && offset! < -6))) {
        return json({ status: "error", error_type: "invalid_history_offset", message: "Invalid history offset" }, 400);
      }
      const serviceTimezone = currentReportingTimezone();
      let timezone = serviceTimezone;
      if (clientStatistics && period === "today" && offset === 0) {
        const clientTimezone = url.searchParams.get("timezone") ?? "";
        if (!isValidClientTimezone(clientTimezone)) {
          return json({ status: "error", error_type: "invalid_timezone", message: "Expected an IANA time zone for today" }, 400);
        }
        timezone = clientTimezone;
      } else if (clientStatistics && (period === "week" || period === "month")) {
        timezone = CLIENT_WEEK_MONTH_TIMEZONE;
      }
      const refTime = referenceTime(env);
      const date = (offset === undefined ? requestedDate : null) ?? formatDate(refTime, timezone);
      let cacheKey = request.method === "GET" && env.AIUSAGE_DISABLE_SUMMARY_CACHE !== "true"
        ? await summaryCacheKey(request, env, clientStatistics ? { date, timezone, serviceTimezone } : undefined)
        : null;
      if (cacheKey && await hasPendingRollups(env.AIUSAGE_DB)) {
        try { await caches.default.delete(cacheKey); } catch (_exc) { /* Cache is optional. */ }
        cacheKey = null;
      }
      if (cacheKey) {
        try {
          const cached = await caches.default.match(cacheKey);
          if (cached) return cacheResponse(cached, "HIT");
        } catch (_exc) {
          // Cache availability must not affect a user's ability to read current data.
        }
      }
      const requestParams = {
        apiValue: url.pathname === "/api/mobile/summary" && url.searchParams.get("value") === "usd",
        date,
        period,
        offset,
        timezone,
        serviceTimezone: clientStatistics ? serviceTimezone : undefined,
        machine: url.searchParams.get("machine"),
        account: url.searchParams.get("account"),
        currentTime: clientStatistics ? refTime.toISOString() : env.AIUSAGE_NOW,
        backendMode: backendMode(env),
      };
      const payload = url.pathname === "/api/mobile/summary"
        ? await buildMobile(env.AIUSAGE_DB, requestParams)
        : await buildSummary(env.AIUSAGE_DB, requestParams);
      const response = json(payload, 200, cacheKey ? summaryResponseHeaders("MISS") : {});
      if (cacheKey) {
        try {
          await caches.default.put(cacheKey, cacheableSummaryResponse(response.clone()));
        } catch (_exc) {
          // A failed cache write is safe to ignore because this is only a read optimization.
        }
      }
      return response;
    }
    return json({ status: "error", error_type: "not_found", message: "Endpoint not found" }, 404);
  },

  async scheduled(controller: ScheduledController, env: Env): Promise<void> {
    configureReportingTimezone(env.AIUSAGE_TIMEZONE);
    const scheduledTime = Number(controller.scheduledTime || 0)
      ? new Date(controller.scheduledTime)
      : new Date();
    if (controller.cron === MONTHLY_BACKUP_CRON) {
      await backupCanonicalTables(env, scheduledTime);
      return;
    }
    await pruneAuditTables(env.AIUSAGE_DB, scheduledTime);
    if (env.AIUSAGE_SUPABASE_URL && env.AIUSAGE_SUPABASE_SECRET_KEY) {
      try {
        await syncDailyRollupsToSupabase({
          db: env.AIUSAGE_DB,
          supabaseUrl: env.AIUSAGE_SUPABASE_URL,
          secretKey: env.AIUSAGE_SUPABASE_SECRET_KEY,
          now: scheduledTime,
        });
      } catch (error) {
        console.error("Supabase daily rollup sync failed", error);
      }
    }
    // #183-b 部署前审查（Must 1a）：额度校准挪到每日分支最后——冷启动 CPU 实测三账户
    // 合计能到 10ms+ 量级（预热测法低估，见 quota-calibration-cron.ts / calibration-cpu-
    // budget.test.ts 头注释），排在最后可以保证它之前的维护步骤（审计清理、Supabase 同步）
    // 不会因为它超时/异常而不跑。
    try {
      await runQuotaCalibration(env.AIUSAGE_DB, scheduledTime);
    } catch (error) {
      // 额度校准失败绝不能拖垮它之前已经跑完的维护步骤——只记录，不 throw。
      console.error("Quota calibration failed", error);
    }
  },
};

async function pruneAuditTables(db: D1Database, now: Date): Promise<void> {
  const cutoff = new Date(now.getTime() - AUDIT_RETENTION_DAYS * 24 * 60 * 60 * 1000).toISOString();
  const hourlyRollupCutoff = new Date(now.getTime() - HOURLY_ROLLUP_RETENTION_DAYS * 24 * 60 * 60 * 1000).toISOString();
  await db.batch([
    db.prepare(`
      DELETE FROM source_reports
      WHERE run_id IN (
        SELECT id
        FROM collection_runs
        WHERE collected_at < ?
      )
    `).bind(cutoff),
    db.prepare("DELETE FROM collection_runs WHERE collected_at < ?").bind(cutoff),
    db.prepare("DELETE FROM rejected_ingest_attempts WHERE last_seen_at < ?").bind(cutoff),
    db.prepare("DELETE FROM usage_hourly_rollups WHERE bucket_start < ?").bind(hourlyRollupCutoff),
  ]);
}

async function recordRejectedIngestAttempt(
  payload: unknown,
  error: WriteValidationError,
  path: string,
  env: Env,
): Promise<void> {
  const observedAt = referenceTime(env);
  const now = observedAt.toISOString();
  const sourceIdClaimed = await claimedSourceId(payload, env.AIUSAGE_DB);
  const day = formatDate(observedAt);
  await env.AIUSAGE_DB.prepare(`
    INSERT INTO rejected_ingest_attempts (
      source_id_claimed, error_type, path, day, first_seen_at, last_seen_at, count
    ) VALUES (?, ?, ?, ?, ?, ?, 1)
    ON CONFLICT(source_id_claimed, error_type, day) DO UPDATE SET
      path = excluded.path,
      last_seen_at = excluded.last_seen_at,
      count = rejected_ingest_attempts.count + 1
  `).bind(sourceIdClaimed, error.errorType, path, day, now, now).run();
}

async function claimedSourceId(payload: unknown, db: D1Database): Promise<string> {
  if (!payload || typeof payload !== "object" || Array.isArray(payload)) return "unknown";
  const claimed = (payload as Record<string, unknown>).source_id;
  if (typeof claimed !== "string") return "unknown";
  const value = claimed.trim();
  if (!/^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$/.test(value)) return "unknown";
  const known = await db.prepare(`
    SELECT source_id FROM source_identities WHERE source_id = ?
    UNION
    SELECT source_id FROM source_report_states WHERE source_id = ?
    LIMIT 1
  `).bind(value, value).first<{ source_id: string }>();
  return known?.source_id === value ? value : "unknown";
}

async function summaryCacheKey(
  request: Request, env: Env, calendar?: { date: string; timezone: string; serviceTimezone: string },
): Promise<Request> {
  const cacheUrl = new URL(request.url);
  cacheUrl.protocol = "https:";
  cacheUrl.hostname = `${env.AIUSAGE_CACHE_NAMESPACE ?? "default"}.aiusage-summary-cache.invalid`;
  cacheUrl.port = "";
  if (calendar) {
    cacheUrl.searchParams.set("timezone", calendar.timezone);
    cacheUrl.searchParams.set("__calendar_date", calendar.date);
    cacheUrl.searchParams.set("__service_timezone", calendar.serviceTimezone);
    cacheUrl.searchParams.sort();
  }
  const credential = request.headers.get("Authorization") ?? request.headers.get("Cookie") ?? "unprotected";
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(credential));
  cacheUrl.searchParams.set("__auth", Array.from(new Uint8Array(digest)).map((byte) => byte.toString(16).padStart(2, "0")).join(""));
  return new Request(cacheUrl.toString(), { method: "GET" });
}

function summaryResponseHeaders(status: "HIT" | "MISS"): Record<string, string> {
  return {
    "Cache-Control": "private, no-store",
    "X-AIUsage-Cache": status,
    "Vary": "Authorization, Cookie",
  };
}

function cacheableSummaryResponse(response: Response): Response {
  const headers = new Headers(response.headers);
  headers.set("Cache-Control", `max-age=${SUMMARY_CACHE_TTL_SECONDS}`);
  return new Response(response.body, { status: response.status, headers });
}

function cacheResponse(cached: Response, status: "HIT"): Response {
  const headers = new Headers(cached.headers);
  headers.set("X-AIUsage-Cache", status);
  headers.set("Cache-Control", "private, no-store");
  return new Response(cached.body, { status: cached.status, headers });
}

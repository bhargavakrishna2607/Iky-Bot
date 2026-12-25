// Iky Feedback Inbox Cloudflare Worker
// Public ingest:  POST /v1/reports (and legacy POST /)
// Admin inbox:    GET /v1/reports, GET /v1/reports/:id,
//                 GET /v1/reports/:id/screenshot, PATCH /v1/reports/:id,
//                 DELETE /v1/reports/:id  (Bearer ADMIN_TOKEN, constant-time compare)
// Storage:        Cloudflare KV (FEEDBACK_KV) with 180-day expiry
// Abuse control:  FeedbackGuard Durable Object (atomic idempotency + hashed IP & install limits)
// Notifications:  Optional Telegram alert when TELEGRAM_BOT_TOKEN & TELEGRAM_CHAT_ID secrets exist
// Privacy:        Zero logging of request bodies, tokens, or personal data.

const ALLOWED_TYPES = new Set([
  "bug",
  "slow_or_laggy",
  "wrong_or_cutoff_reply",
  "idea",
  "other",
]);

const ALLOWED_STATUSES = new Set([
  "new",
  "seen",
  "in-progress",
  "fixed",
]);

const REPORT_TTL_SEC = 180 * 24 * 60 * 60; // 180 days
const IDEMPOTENCY_TTL_MS = 7 * 24 * 60 * 60 * 1000;
const IN_FLIGHT_STALE_MS = 60 * 1000;
const RATE_LIMIT_WINDOW_MS = 60 * 60 * 1000;
const MAX_JSON_BYTES = 32 * 1024;
const MAX_SCREENSHOT_BYTES = 1572864; // 1.5 MiB
const MAX_SCREENSHOT_B64_CHARS = 2100000;
const MAX_REVERSE_TS = 9999999999999;

export function stripHtml(input) {
  return String(input || "").replace(/<[^>]*>/g, "").trim();
}

function hasHtmlTag(input) {
  return /<[a-z!/][\s\S]*>/i.test(String(input || ""));
}

function safeJsonResponse(obj, status = 200, extraHeaders = {}) {
  return new Response(JSON.stringify(obj), {
    status,
    headers: {
      "Content-Type": "application/json",
      "X-Content-Type-Options": "nosniff",
      "Cache-Control": "no-store",
      ...extraHeaders,
    },
  });
}

function utf8ByteLength(str) {
  return new TextEncoder().encode(String(str || "")).byteLength;
}

export async function sha256Hex(input) {
  const bytes = new TextEncoder().encode(String(input || ""));
  const digest = await crypto.subtle.digest("SHA-256", bytes);
  return Array.from(new Uint8Array(digest))
    .map((b) => b.toString(16).padStart(2, "0"))
    .join("");
}

function timingSafeEqualStr(a, b) {
  const enc = new TextEncoder();
  const ab = enc.encode(String(a || ""));
  const bb = enc.encode(String(b || ""));
  if (ab.length !== bb.length || ab.length === 0) return false;
  let diff = 0;
  for (let i = 0; i < ab.length; i++) {
    diff |= ab[i] ^ bb[i];
  }
  return diff === 0;
}

function requireAdminAuth(request, env) {
  const expected = String(env.ADMIN_TOKEN || "").trim();
  if (!expected) {
    return { ok: false, response: safeJsonResponse({ error: "Admin auth not configured" }, 503) };
  }
  const auth = String(request.headers.get("Authorization") || "").trim();
  const match = /^Bearer\s+(.+)$/i.exec(auth);
  if (!match || !timingSafeEqualStr(match[1].trim(), expected)) {
    return { ok: false, response: safeJsonResponse({ error: "Unauthorized" }, 401) };
  }
  return { ok: true };
}

function sortKeysDeep(value) {
  if (Array.isArray(value)) {
    return value.map(sortKeysDeep);
  }
  if (value && typeof value === "object") {
    const out = {};
    for (const key of Object.keys(value).sort()) {
      out[key] = sortKeysDeep(value[key]);
    }
    return out;
  }
  return value;
}

export async function canonicalPayloadHash(data) {
  const screenshotHash = data.screenshot_jpeg_base64
    ? await sha256Hex(data.screenshot_jpeg_base64)
    : "";
  const canonical = sortKeysDeep({
    type: String(data.type || ""),
    message: String(data.message || ""),
    reported_reply:
      typeof data.reported_reply === "string" ? data.reported_reply : "",
    diagnostics: data.diagnostics ?? null,
    screenshot_sha256: screenshotHash,
  });
  return sha256Hex(JSON.stringify(canonical));
}

function base64ToBytes(b64) {
  const binStr = atob(b64);
  const bytes = new Uint8Array(binStr.length);
  for (let i = 0; i < binStr.length; i++) {
    bytes[i] = binStr.charCodeAt(i);
  }
  return bytes;
}

function makeIndexKey(createdAtMs, refId) {
  const rev = String(Math.max(0, MAX_REVERSE_TS - Math.floor(createdAtMs))).padStart(13, "0");
  return `idx:${rev}_${refId}`;
}

export function validatePayload(data) {
  if (!data || typeof data !== "object" || Array.isArray(data)) {
    return "Invalid JSON object";
  }
  const ref = String(data.reference_id || data.id || "");
  if (!/^IKY-[A-Z0-9]{4,8}$/.test(ref)) {
    return "Invalid reference_id";
  }
  if (!ALLOWED_TYPES.has(String(data.type || ""))) {
    return "Invalid feedback type";
  }
  if (typeof data.message !== "string" || data.message.length > 2500) {
    return "Invalid message field";
  }
  if (hasHtmlTag(data.message)) {
    return "HTML is not allowed in message";
  }
  if (data.type_label !== undefined && data.type_label !== null) {
    if (typeof data.type_label !== "string" || data.type_label.length > 64 || hasHtmlTag(data.type_label)) {
      return "Invalid type_label field";
    }
  }
  if (data.install_id !== undefined && data.install_id !== null) {
    if (typeof data.install_id !== "string" || data.install_id.length > 80) {
      return "Invalid install_id field";
    }
  }
  if (data.reported_reply !== undefined && data.reported_reply !== null) {
    if (typeof data.reported_reply !== "string" || data.reported_reply.length > 2500) {
      return "Invalid reported_reply field";
    }
  }
  // Enforce 32 KB limit on non-screenshot JSON payload
  const jsonCopy = { ...data };
  delete jsonCopy.screenshot_jpeg_base64;
  if (utf8ByteLength(JSON.stringify(jsonCopy)) > MAX_JSON_BYTES) {
    return "JSON payload exceeds 32 KB limit";
  }
  if (data.screenshot_jpeg_base64 !== undefined && data.screenshot_jpeg_base64 !== null) {
    if (
      typeof data.screenshot_jpeg_base64 !== "string" ||
      data.screenshot_jpeg_base64.length > MAX_SCREENSHOT_B64_CHARS
    ) {
      return "screenshot too large";
    }
    if (!/^[A-Za-z0-9+/=\s]+$/.test(data.screenshot_jpeg_base64)) {
      return "Invalid screenshot encoding";
    }
  }
  return null;
}

export function formatTelegramMessage(data) {
  const ref = stripHtml(data.reference_id || data.id);
  const typeLabel = stripHtml(data.type_label || data.type);
  const msg = stripHtml(data.message) || "(no text)";
  const lines = [`Iky Feedback: ${ref}`, `Type: ${typeLabel}`, "", msg];

  if (data.reported_reply) {
    lines.push("", "Reported reply:", stripHtml(data.reported_reply).slice(0, 600));
  }
  if (data.diagnostics && typeof data.diagnostics === "object") {
    const app = data.diagnostics.app || {};
    const dev = data.diagnostics.device || {};
    const lat = data.diagnostics.latency || {};
    const counts = lat.http_counts || {};
    lines.push(
      "",
      `App: v${stripHtml(app.version)} (${stripHtml(app.build)}) / vc ${stripHtml(app.version_code)}`,
      `Device: ${stripHtml(dev.brand)} ${stripHtml(dev.model)} | Android ${stripHtml(dev.android_version)} | ${stripHtml(dev.abi)}`,
      `Net: ${stripHtml(dev.network_type)} | Storage: ${stripHtml(dev.free_storage_band)} | BatterySaver: ${Boolean(dev.battery_saver)}`,
      `Latency: first p50=${lat.first_text_p50_ms ?? "-"}ms p90=${lat.first_text_p90_ms ?? "-"}ms | 200:${counts["200"] ?? 0} 429:${counts["429"] ?? 0} 5xx:${counts["5xx"] ?? 0} to:${counts.timeouts ?? 0}`
    );
  }
  return lines.join("\n").slice(0, 3800);
}

async function maybeNotifyTelegram(env, data, screenshotBytes) {
  const botToken = env.TELEGRAM_BOT_TOKEN;
  const chatId = env.TELEGRAM_CHAT_ID;
  if (!botToken || !chatId) return;
  try {
    const text = formatTelegramMessage(data);
    await fetch(`https://api.telegram.org/bot${botToken}/sendMessage`, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({
        chat_id: chatId,
        text,
        disable_web_page_preview: true,
      }),
    });
    if (screenshotBytes && screenshotBytes.byteLength > 0) {
      const refId = stripHtml(data.reference_id || data.id);
      const form = new FormData();
      form.append("chat_id", chatId);
      form.append("caption", `Screenshot for ${refId}`);
      form.append(
        "photo",
        new Blob([screenshotBytes], { type: "image/jpeg" }),
        `${refId}.jpg`
      );
      await fetch(`https://api.telegram.org/bot${botToken}/sendPhoto`, {
        method: "POST",
        body: form,
      });
    }
  } catch {
    // Optional notification never fails report ingestion
  }
}

export class FeedbackGuard {
  constructor(state) {
    this.state = state;
  }

  async fetch(request) {
    const url = new URL(request.url);
    if (request.method !== "POST") {
      return safeJsonResponse({ error: "Method not allowed" }, 405);
    }

    let body;
    try {
      body = await request.json();
    } catch {
      return safeJsonResponse({ error: "Invalid JSON" }, 400);
    }

    const now = Number(body.now_ms || Date.now());

    if (url.pathname === "/idempotency/claim") {
      const payloadHash = String(body.payload_hash || "");
      const existing = await this.state.storage.get("entry");

      if (existing && now - Number(existing.created_at || 0) < IDEMPOTENCY_TTL_MS) {
        if (existing.payload_hash !== payloadHash) {
          return safeJsonResponse(
            {
              ok: false,
              conflict: true,
              error: "reference_id already used with a different payload",
            },
            409
          );
        }
        if (existing.state === "delivered") {
          return safeJsonResponse(
            {
              ok: true,
              status: "delivered",
              duplicate: true,
            },
            200
          );
        }
        if (
          existing.state === "in_flight" &&
          now - Number(existing.created_at || 0) < IN_FLIGHT_STALE_MS
        ) {
          return safeJsonResponse(
            {
              ok: false,
              in_progress: true,
              error: "Report delivery already in progress",
            },
            409
          );
        }
      }

      const record = {
        state: "in_flight",
        payload_hash: payloadHash,
        created_at: now,
      };
      await this.state.storage.put("entry", record);
      if (typeof this.state.storage.setAlarm === "function") {
        await this.state.storage.setAlarm(now + IDEMPOTENCY_TTL_MS);
      }
      return safeJsonResponse({ ok: true, status: "claimed", duplicate: false }, 200);
    }

    if (url.pathname === "/idempotency/mark-delivered") {
      const payloadHash = String(body.payload_hash || "");
      const existing = await this.state.storage.get("entry");
      if (!existing || existing.payload_hash !== payloadHash) {
        return safeJsonResponse({ ok: false, error: "Entry mismatch" }, 409);
      }
      await this.state.storage.put("entry", {
        ...existing,
        state: "delivered",
        delivered_at: existing.delivered_at || now,
      });
      return safeJsonResponse({ ok: true, status: "delivered" }, 200);
    }

    if (url.pathname === "/idempotency/release") {
      const payloadHash = String(body.payload_hash || "");
      const existing = await this.state.storage.get("entry");
      if (existing && existing.state === "in_flight" && existing.payload_hash === payloadHash) {
        await this.state.storage.delete("entry");
      }
      return safeJsonResponse({ ok: true }, 200);
    }

    if (url.pathname === "/ratelimit/check") {
      const maxPerHour = Math.max(1, Number(body.max_per_hour || 10));
      let rl = await this.state.storage.get("rl");
      if (!rl || now >= Number(rl.resetAt || 0)) {
        rl = { count: 0, resetAt: now + RATE_LIMIT_WINDOW_MS };
      }
      if (rl.count >= maxPerHour) {
        const retryAfterSec = Math.max(1, Math.ceil((Number(rl.resetAt) - now) / 1000));
        return safeJsonResponse(
          { ok: false, allowed: false, retry_after_sec: retryAfterSec, error: "Rate limit exceeded" },
          429
        );
      }
      rl.count += 1;
      await this.state.storage.put("rl", rl);
      if (typeof this.state.storage.setAlarm === "function") {
        await this.state.storage.setAlarm(Number(rl.resetAt));
      }
      return safeJsonResponse(
        { ok: true, allowed: true, count: rl.count, remaining: Math.max(0, maxPerHour - rl.count) },
        200
      );
    }

    return safeJsonResponse({ error: "Not found" }, 404);
  }

  async alarm() {
    const now = Date.now();
    const entry = await this.state.storage.get("entry");
    if (entry && now - Number(entry.created_at || 0) >= IDEMPOTENCY_TTL_MS) {
      await this.state.storage.delete("entry");
    }
    const rl = await this.state.storage.get("rl");
    if (rl && now >= Number(rl.resetAt || 0)) {
      await this.state.storage.delete("rl");
    }
  }
}

async function callGuard(namespace, key, path, payload) {
  const id = namespace.idFromName(key);
  const stub = namespace.get(id);
  const req = new Request(`https://guard.internal${path}`, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify(payload),
  });
  const resp = await stub.fetch(req);
  const data = await resp.json();
  return { status: resp.status, data };
}

function buildSummaryMeta(record) {
  const dev = record.diagnostics && record.diagnostics.device ? record.diagnostics.device : {};
  const app = record.diagnostics && record.diagnostics.app ? record.diagnostics.app : {};
  const devLabel = [dev.brand, dev.model].filter(Boolean).join(" ").trim() || "Unknown";
  return {
    id: record.id,
    created_at: record.created_at,
    type: record.type,
    version: app.version ? `${app.version}+${app.build || ""}`.replace(/\+$/, "") : "unknown",
    device: devLabel.slice(0, 64),
    short_message: stripHtml(record.message).replace(/\s+/g, " ").slice(0, 120),
    status: record.status,
    has_screenshot: Boolean(record.has_screenshot),
  };
}

async function handleSubmitReport(request, env) {
  const maxBodyBytes = Number(env.MAX_BODY_BYTES || "2200000");
  const contentLen = Number(request.headers.get("content-length") || "0");
  if (contentLen > maxBodyBytes) {
    return safeJsonResponse({ error: "Payload too large" }, 413);
  }

  let raw;
  try {
    raw = await request.text();
  } catch {
    return safeJsonResponse({ error: "Could not read body" }, 400);
  }
  if (utf8ByteLength(raw) > maxBodyBytes) {
    return safeJsonResponse({ error: "Payload too large" }, 413);
  }

  let data;
  try {
    data = JSON.parse(raw);
  } catch {
    return safeJsonResponse({ error: "Invalid JSON" }, 400);
  }

  const validationError = validatePayload(data);
  if (validationError) {
    return safeJsonResponse({ error: validationError }, validationError.includes("limit") ? 413 : 400);
  }

  if (!env.FEEDBACK_KV || !env.FEEDBACK_GUARD) {
    return safeJsonResponse({ error: "Inbox storage not configured" }, 503);
  }

  const refId = String(data.reference_id || data.id);
  let screenshotBytes = null;
  if (data.screenshot_jpeg_base64) {
    try {
      screenshotBytes = base64ToBytes(data.screenshot_jpeg_base64);
    } catch {
      return safeJsonResponse({ error: "Invalid screenshot encoding" }, 400);
    }
    if (screenshotBytes.byteLength > MAX_SCREENSHOT_BYTES) {
      return safeJsonResponse({ error: "screenshot exceeds 1.5 MB limit" }, 413);
    }
  }

  const nowMs = Date.now();
  const payloadHash = await canonicalPayloadHash(data);
  const refKey = `ref:${refId}`;

  // 1. Atomic idempotency check before rate limit so retries of already-saved
  //    reports return 200 duplicate without consuming quota.
  const claim = await callGuard(
    env.FEEDBACK_GUARD,
    refKey,
    "/idempotency/claim",
    { reference_id: refId, payload_hash: payloadHash, now_ms: nowMs }
  );
  if (claim.status === 409) {
    return safeJsonResponse(claim.data, 409);
  }
  if (claim.data && claim.data.status === "delivered") {
    return safeJsonResponse(
      { ok: true, id: refId, reference_id: refId, duplicate: true },
      200
    );
  }

  // 2. Persistent per-hashed-IP and per-hashed-install rate limits.
  const rawIp = request.headers.get("cf-connecting-ip") || "unknown";
  const ipHash = await sha256Hex(rawIp);
  const maxPerIp = Number(env.RATE_LIMIT_PER_HOUR || "10");
  const ipRl = await callGuard(
    env.FEEDBACK_GUARD,
    `ip:${ipHash}`,
    "/ratelimit/check",
    { max_per_hour: maxPerIp, now_ms: nowMs }
  );
  if (ipRl.status === 429) {
    await callGuard(env.FEEDBACK_GUARD, refKey, "/idempotency/release", {
      payload_hash: payloadHash,
    });
    return safeJsonResponse(
      { error: "Rate limit exceeded", retry_after_sec: ipRl.data.retry_after_sec },
      429,
      { "Retry-After": String(ipRl.data.retry_after_sec || 60) }
    );
  }

  if (typeof data.install_id === "string" && data.install_id.trim().length > 0) {
    const instHash = await sha256Hex(data.install_id.trim());
    const maxPerInstall = Number(env.RATE_LIMIT_PER_INSTALL_HOUR || env.RATE_LIMIT_PER_HOUR || "10");
    const instRl = await callGuard(
      env.FEEDBACK_GUARD,
      `inst:${instHash}`,
      "/ratelimit/check",
      { max_per_hour: maxPerInstall, now_ms: nowMs }
    );
    if (instRl.status === 429) {
      await callGuard(env.FEEDBACK_GUARD, refKey, "/idempotency/release", {
        payload_hash: payloadHash,
      });
      return safeJsonResponse(
        { error: "Install rate limit exceeded", retry_after_sec: instRl.data.retry_after_sec },
        429,
        { "Retry-After": String(instRl.data.retry_after_sec || 60) }
      );
    }
  }

  // 3. Persist report + optional screenshot to Cloudflare KV (180-day expiry).
  const createdAtIso = new Date(nowMs).toISOString();
  const indexKey = makeIndexKey(nowMs, refId);
  const record = {
    id: refId,
    reference_id: refId,
    index_key: indexKey,
    created_at: createdAtIso,
    updated_at: createdAtIso,
    type: String(data.type),
    type_label: stripHtml(data.type_label || data.type),
    message: stripHtml(data.message),
    reported_reply:
      typeof data.reported_reply === "string" ? data.reported_reply.slice(0, 2500) : null,
    diagnostics: data.diagnostics && typeof data.diagnostics === "object" ? data.diagnostics : null,
    has_screenshot: Boolean(screenshotBytes && screenshotBytes.byteLength > 0),
    screenshot_bytes: screenshotBytes ? screenshotBytes.byteLength : 0,
    status: "new",
    note: "",
  };

  try {
    const writes = [
      env.FEEDBACK_KV.put(`rep:${refId}`, JSON.stringify(record), {
        expirationTtl: REPORT_TTL_SEC,
      }),
      env.FEEDBACK_KV.put(indexKey, "", {
        expirationTtl: REPORT_TTL_SEC,
        metadata: buildSummaryMeta(record),
      }),
    ];
    if (screenshotBytes && screenshotBytes.byteLength > 0) {
      writes.push(
        env.FEEDBACK_KV.put(`shot:${refId}`, screenshotBytes.buffer, {
          expirationTtl: REPORT_TTL_SEC,
        })
      );
    }
    await Promise.all(writes);
  } catch {
    await callGuard(env.FEEDBACK_GUARD, refKey, "/idempotency/release", {
      payload_hash: payloadHash,
    });
    return safeJsonResponse({ error: "Failed to store report" }, 502);
  }

  await callGuard(env.FEEDBACK_GUARD, refKey, "/idempotency/mark-delivered", {
    payload_hash: payloadHash,
    now_ms: Date.now(),
  });

  // 4. Optional Telegram notification (no-op unless both secrets exist).
  await maybeNotifyTelegram(env, { ...data, reference_id: refId }, screenshotBytes);

  return safeJsonResponse(
    { ok: true, id: refId, reference_id: refId, status: "new", duplicate: false },
    201
  );
}

async function handleListReports(url, env) {
  if (!env.FEEDBACK_KV) {
    return safeJsonResponse({ error: "Inbox storage not configured" }, 503);
  }
  const statusFilter = (url.searchParams.get("status") || "").trim().toLowerCase();
  const typeFilter = (url.searchParams.get("type") || "").trim().toLowerCase();
  const versionFilter = (url.searchParams.get("version") || "").trim().toLowerCase();
  const sinceRaw = (url.searchParams.get("since") || "").trim();
  const sinceMs = sinceRaw ? Date.parse(sinceRaw) : NaN;
  const limit = Math.min(100, Math.max(1, Number(url.searchParams.get("limit") || "50")));
  const cursor = url.searchParams.get("cursor") || undefined;

  const listRes = await env.FEEDBACK_KV.list({
    prefix: "idx:",
    limit,
    cursor,
  });

  const reports = [];
  for (const key of listRes.keys || []) {
    const meta = key.metadata || {};
    if (statusFilter && String(meta.status || "").toLowerCase() !== statusFilter) continue;
    if (typeFilter && String(meta.type || "").toLowerCase() !== typeFilter) continue;
    if (versionFilter && !String(meta.version || "").toLowerCase().includes(versionFilter)) continue;
    if (!Number.isNaN(sinceMs) && meta.created_at) {
      const createdMs = Date.parse(meta.created_at);
      if (!Number.isNaN(createdMs) && createdMs < sinceMs) continue;
    }
    reports.push(meta);
  }

  return safeJsonResponse({
    ok: true,
    count: reports.length,
    reports,
    next_cursor: listRes.list_complete ? null : listRes.cursor || null,
  });
}

export default {
  async fetch(request, env) {
    if (request.method === "OPTIONS" || request.headers.has("Origin")) {
      return safeJsonResponse({ error: "Cross-origin requests are disabled" }, 403);
    }
    const cfVisitor = request.headers.get("cf-visitor") || "";
    if (cfVisitor.includes('"scheme":"http"')) {
      return safeJsonResponse({ error: "HTTPS required" }, 403);
    }

    const url = new URL(request.url);
    const path = url.pathname.replace(/\/+$/, "") || "/";

    // Public ingest
    if (request.method === "POST" && (path === "/v1/reports" || path === "/")) {
      return handleSubmitReport(request, env);
    }

    // Admin inbox endpoints
    if (path === "/v1/reports" && request.method === "GET") {
      const auth = requireAdminAuth(request, env);
      if (!auth.ok) return auth.response;
      return handleListReports(url, env);
    }

    const shotMatch = /^\/v1\/reports\/(IKY-[A-Z0-9]{4,8})\/screenshot$/.exec(path);
    if (shotMatch && request.method === "GET") {
      const auth = requireAdminAuth(request, env);
      if (!auth.ok) return auth.response;
      if (!env.FEEDBACK_KV) {
        return safeJsonResponse({ error: "Inbox storage not configured" }, 503);
      }
      const id = shotMatch[1];
      const buf = await env.FEEDBACK_KV.get(`shot:${id}`, { type: "arrayBuffer" });
      if (!buf) {
        return safeJsonResponse({ error: "Screenshot not found" }, 404);
      }
      return new Response(buf, {
        status: 200,
        headers: {
          "Content-Type": "image/jpeg",
          "X-Content-Type-Options": "nosniff",
          "Cache-Control": "no-store",
        },
      });
    }

    const idMatch = /^\/v1\/reports\/(IKY-[A-Z0-9]{4,8})$/.exec(path);
    if (idMatch) {
      const auth = requireAdminAuth(request, env);
      if (!auth.ok) return auth.response;
      if (!env.FEEDBACK_KV) {
        return safeJsonResponse({ error: "Inbox storage not configured" }, 503);
      }
      const id = idMatch[1];
      const rawRep = await env.FEEDBACK_KV.get(`rep:${id}`);
      if (!rawRep) {
        return safeJsonResponse({ error: "Report not found" }, 404);
      }
      const record = JSON.parse(rawRep);

      if (request.method === "GET") {
        return safeJsonResponse({ ok: true, report: record }, 200);
      }

      if (request.method === "PATCH") {
        let patch;
        try {
          patch = await request.json();
        } catch {
          return safeJsonResponse({ error: "Invalid JSON" }, 400);
        }
        if (patch.status !== undefined) {
          const st = String(patch.status).trim().toLowerCase();
          if (!ALLOWED_STATUSES.has(st)) {
            return safeJsonResponse({ error: "Invalid status" }, 400);
          }
          record.status = st;
        }
        if (patch.note !== undefined) {
          if (typeof patch.note !== "string" || patch.note.length > 1000 || hasHtmlTag(patch.note)) {
            return safeJsonResponse({ error: "Invalid note" }, 400);
          }
          record.note = stripHtml(patch.note);
        }
        record.updated_at = new Date().toISOString();

        const writes = [
          env.FEEDBACK_KV.put(`rep:${id}`, JSON.stringify(record), {
            expirationTtl: REPORT_TTL_SEC,
          }),
        ];
        if (record.index_key) {
          writes.push(
            env.FEEDBACK_KV.put(record.index_key, "", {
              expirationTtl: REPORT_TTL_SEC,
              metadata: buildSummaryMeta(record),
            })
          );
        }
        await Promise.all(writes);
        return safeJsonResponse({ ok: true, report: record }, 200);
      }

      if (request.method === "DELETE") {
        const deletes = [
          env.FEEDBACK_KV.delete(`rep:${id}`),
          env.FEEDBACK_KV.delete(`shot:${id}`),
        ];
        if (record.index_key) {
          deletes.push(env.FEEDBACK_KV.delete(record.index_key));
        }
        await Promise.all(deletes);
        return safeJsonResponse({ ok: true, deleted: id }, 200);
      }

      return safeJsonResponse({ error: "Method not allowed" }, 405);
    }

    return safeJsonResponse({ error: "Not found" }, 404);
  },
};

// Iky Feedback Cloudflare Worker
// Receives privacy-scrubbed JSON reports (+ optional base64 JPEG screenshot)
// and forwards them to a Telegram chat using Worker secrets (never in the app).
// No request bodies or personal data are logged.

const ALLOWED_TYPES = new Set([
  "bug",
  "slow_or_laggy",
  "wrong_or_cutoff_reply",
  "idea",
  "other",
]);

const ipBuckets = new Map();

function checkRateLimit(ip, maxPerHour) {
  const now = Date.now();
  const windowMs = 60 * 60 * 1000;
  const entry = ipBuckets.get(ip) || { count: 0, resetAt: now + windowMs };
  if (now > entry.resetAt) {
    entry.count = 0;
    entry.resetAt = now + windowMs;
  }
  entry.count += 1;
  ipBuckets.set(ip, entry);
  return entry.count <= maxPerHour;
}

function stripHtml(input) {
  return String(input || "").replace(/<[^>]*>/g, "").trim();
}

function safeJsonResponse(obj, status = 200) {
  return new Response(JSON.stringify(obj), {
    status,
    headers: {
      "Content-Type": "application/json",
      "X-Content-Type-Options": "nosniff",
    },
  });
}

function validatePayload(data) {
  if (!data || typeof data !== "object" || Array.isArray(data)) {
    return "Invalid JSON object";
  }
  const ref = String(data.reference_id || "");
  if (!/^IKY-[A-Z0-9]{4,8}$/.test(ref)) {
    return "Invalid reference_id";
  }
  if (!ALLOWED_TYPES.has(String(data.type || ""))) {
    return "Invalid feedback type";
  }
  if (typeof data.message !== "string" || data.message.length > 2500) {
    return "Invalid message field";
  }
  if (/<[a-z][\s\S]*>/i.test(data.message)) {
    return "HTML is not allowed in message";
  }
  if (data.reported_reply && typeof data.reported_reply === "string") {
    if (data.reported_reply.length > 2500) return "reported_reply too large";
  }
  if (data.diagnostics && JSON.stringify(data.diagnostics).length > 20000) {
    return "diagnostics payload too large";
  }
  if (
    data.screenshot_jpeg_base64 &&
    (typeof data.screenshot_jpeg_base64 !== "string" ||
      data.screenshot_jpeg_base64.length > 1450000)
  ) {
    return "screenshot too large";
  }
  return null;
}

function formatTelegramMessage(data) {
  const ref = stripHtml(data.reference_id);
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

export default {
  async fetch(request, env) {
    if (request.method !== "POST") {
      return safeJsonResponse({ error: "Method not allowed" }, 405);
    }
    const maxBytes = Number(env.MAX_BODY_BYTES || "1572864");
    const contentLen = Number(request.headers.get("content-length") || "0");
    if (contentLen > maxBytes) {
      return safeJsonResponse({ error: "Payload too large" }, 413);
    }
    const ip = request.headers.get("cf-connecting-ip") || "unknown";
    const maxPerHour = Number(env.RATE_LIMIT_PER_HOUR || "10");
    if (!checkRateLimit(ip, maxPerHour)) {
      return safeJsonResponse({ error: "Rate limit exceeded" }, 429);
    }

    let raw;
    try {
      raw = await request.text();
    } catch {
      return safeJsonResponse({ error: "Could not read body" }, 400);
    }
    if (raw.length > maxBytes) {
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
      return safeJsonResponse({ error: validationError }, 400);
    }

    const botToken = env.TELEGRAM_BOT_TOKEN;
    const chatId = env.TELEGRAM_CHAT_ID;
    if (!botToken || !chatId) {
      return safeJsonResponse({ error: "Worker not configured" }, 503);
    }

    const text = formatTelegramMessage(data);
    const tgTextResp = await fetch(
      `https://api.telegram.org/bot${botToken}/sendMessage`,
      {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({
          chat_id: chatId,
          text,
          disable_web_page_preview: true,
        }),
      }
    );
    if (!tgTextResp.ok) {
      return safeJsonResponse({ error: "Upstream forwarding failed" }, 502);
    }

    if (data.screenshot_jpeg_base64) {
      try {
        const binStr = atob(data.screenshot_jpeg_base64);
        const bytes = new Uint8Array(binStr.length);
        for (let i = 0; i < binStr.length; i++) {
          bytes[i] = binStr.charCodeAt(i);
        }
        const form = new FormData();
        form.append("chat_id", chatId);
        form.append("caption", `Screenshot for ${stripHtml(data.reference_id)}`);
        form.append(
          "photo",
          new Blob([bytes], { type: "image/jpeg" }),
          `${stripHtml(data.reference_id)}.jpg`
        );
        await fetch(`https://api.telegram.org/bot${botToken}/sendPhoto`, {
          method: "POST",
          body: form,
        });
      } catch {
        // Keep text report successful even if screenshot attachment fails
      }
    }

    return safeJsonResponse({ ok: true, reference_id: data.reference_id }, 200);
  },
};

# Feedback Inbox (Cloudflare Worker + KV)

Iky users submit bug reports, ideas, and feedback straight from **Settings → Help & feedback**. Reports are stored in Cloudflare KV (`FEEDBACK_KV`, 180-day expiry) behind `feedback-worker/` with atomic `reference_id` idempotency and persistent per-IP and per-install rate limiting (`FeedbackGuard` Durable Object).

Optional Telegram alerts fire automatically when `TELEGRAM_BOT_TOKEN` and `TELEGRAM_CHAT_ID` Worker secrets are configured.

## Endpoints

- **Public:** `POST /v1/reports` (JSON max 32 KB + optional JPEG screenshot max 1.5 MB; returns `{ id: "IKY-XXXXXXXX", status: "new" }`)
- **Admin (`Authorization: Bearer <ADMIN_TOKEN>`):**
  - `GET /v1/reports` (`status`, `type`, `version`, `since`, `limit`, `cursor`)
  - `GET /v1/reports/:id`
  - `GET /v1/reports/:id/screenshot`
  - `PATCH /v1/reports/:id` (`status`: `new` / `seen` / `in-progress` / `fixed`, `note`)
  - `DELETE /v1/reports/:id`

## Reading Reports Locally

The admin token lives strictly in the gitignored file `.secrets/feedback_admin_token` (never in the app, APK, or Git).

```powershell
# List new reports
.\scripts\read_feedback.ps1 -New

# Export Markdown + screenshots into gitignored feedback-inbox\
.\scripts\read_feedback.ps1 -New -Export

# Inspect one report and mark it seen
.\scripts\read_feedback.ps1 -Id IKY-ABCD1234 -MarkSeen

# Delete a test report
.\scripts\read_feedback.ps1 -Id IKY-ABCD1234 -Delete
```

To have Antigravity summarize incoming user issues, ask:

> `Run scripts\read_feedback.ps1 -New and summarize the issues`

## Privacy Guarantees

- Request bodies and tokens are never logged.
- Only scrubbed diagnostics (app version, device model, frame/reply speed, permission states) are attached when the user keeps **Include app info** enabled.
- Reported AI reply text is excluded unless the user explicitly enables consent.

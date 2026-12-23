# Setting Up Optional Direct Feedback (Cloudflare Worker + Telegram)

The Iky app works fully out of the box with no feedback endpoint (reports open the Android share sheet with a JSON attachment for WhatsApp, Telegram, or email). If you want one-tap direct reporting that lands straight in your private Telegram chat, deploy the optional `feedback-worker/`.

## 1. Create a Telegram bot with BotFather
1. Open Telegram and message **@BotFather**.
2. Send `/newbot`, choose a display name (e.g. `Iky Reports`) and a username ending in `bot`.
3. Copy the **Bot Token** BotFather gives you (keep it secret; never put it in the app or git).

## 2. Get your Telegram chat ID
1. Send any message (e.g. `hello`) to your new bot in Telegram.
2. In your browser or terminal, fetch updates:
   ```text
   https://api.telegram.org/bot<YOUR_BOT_TOKEN>/getUpdates
   ```
3. Copy the numeric `chat.id` from the JSON response (e.g. `123456789`).

## 3. Log in to Cloudflare Wrangler
```powershell
npm install -g wrangler
wrangler login
```

## 4. Store secrets and deploy the Worker
```powershell
cd feedback-worker
wrangler secret put TELEGRAM_BOT_TOKEN
wrangler secret put TELEGRAM_CHAT_ID
wrangler deploy
```
Copy the deployed HTTPS URL printed by Wrangler (e.g. `https://iky-feedback-worker.<your-subdomain>.workers.dev`).

## 5. Configure `app/env.json`
Add the Worker URL (it is **not** a secret; leave it empty for share-sheet-only builds):
```json
{
  "FEEDBACK_ENDPOINT": "https://iky-feedback-worker.<your-subdomain>.workers.dev"
}
```
Rebuild the app with `--dart-define-from-file=env.json`.

## Option A: Pre-addressed Email Draft (`FEEDBACK_EMAIL`)

If you do not want to deploy a Cloudflare Worker yet, set a non-secret recipient email address in `app/env.json`:

```json
{
  "FEEDBACK_EMAIL": "you@example.com"
}
```

When configured, **Help & feedback** shows **"Send to developer"** and opens an email draft pre-addressed to that email with the sanitized JSON report (and optional screenshot) attached. Users can always tap **"Share another way"** to pick WhatsApp, Telegram, or another app.

## Option B: One-Command Worker Deploy (`FEEDBACK_ENDPOINT`)

After running `wrangler login` and setting `TELEGRAM_BOT_TOKEN` / `TELEGRAM_CHAT_ID` secrets:

```powershell
.\scripts\deploy_feedback_worker.ps1
```

## End-to-End Verification Checklist

1. Build with `FEEDBACK_ENDPOINT` and/or `FEEDBACK_EMAIL` set in `app/env.json`.
2. Open **Settings → Updates & About**, tap the version number **7 times** to open Diagnostics.
3. Tap **"Send test report"** and verify it lands in your Telegram chat (for `FEEDBACK_ENDPOINT`) or opens a pre-addressed email draft (for `FEEDBACK_EMAIL`).
4. Confirm zero API keys, personal emails, phone numbers, or task/chat text appear in the report preview.

## 6. Test with `curl`
```bash
curl -X POST "https://iky-feedback-worker.<your-subdomain>.workers.dev" \
  -H "Content-Type: application/json" \
  -d '{
    "reference_id": "IKY-TEST",
    "type": "bug",
    "type_label": "Bug",
    "message": "Smoke test from curl",
    "diagnostics": {
      "app": { "version": "2.1.1", "build": "216", "version_code": 2216 },
      "device": { "brand": "Test", "model": "CLI", "android_version": "14", "abi": "arm64-v8a", "network_type": "wifi", "free_storage_band": "16-64GB", "battery_saver": false },
      "latency": { "first_text_p50_ms": 820, "first_text_p90_ms": 1400, "http_counts": { "200": 5, "429": 0, "5xx": 0, "timeouts": 0 } }
    }
  }'
```
Expected response: `{"ok":true,"reference_id":"IKY-TEST"}` and a formatted message in your Telegram chat.

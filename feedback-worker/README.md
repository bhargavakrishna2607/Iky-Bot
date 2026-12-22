# Iky Feedback Worker (Optional)

A tiny Cloudflare Worker that receives privacy-scrubbed feedback JSON (plus an optional compressed JPEG screenshot) from the Iky Android app and forwards it to your private Telegram chat.

- No request bodies or personal data are logged.
- `TELEGRAM_BOT_TOKEN` and `TELEGRAM_CHAT_ID` live strictly in Cloudflare Worker secrets (never inside the app).
- Validates schema, blocks HTML, enforces payload limits (`1.5 MB`), and rate-limits per IP (`10/hour` default).

See [docs/feedback-setup.md](../docs/feedback-setup.md) for step-by-step setup instructions.

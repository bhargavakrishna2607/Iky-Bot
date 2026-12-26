# Privacy Policy & Data Flow

Iky is built so your personal context stays on your device by default. There is **no Iky user account, no analytics SDK, no advertising ID, and no automatic cloud sync**.

---

## What Stays on Your Phone

| Data | Storage | Protection |
| :--- | :--- | :--- |
| API keys (Gemini, ElevenLabs, Picovoice) | Android Keystore (`flutter_secure_storage`) | Hardware-backed encryption (`EncryptedSharedPreferences`) |
| Email address & App Password / OAuth token | Android Keystore | Never written to logs or plain prefs |
| Chats, to-dos, reminders, routines, memories | `iky_bot_encrypted.db` | **SQLCipher AES-256**, random 32-byte key in Keystore |
| Cached spoken voice clips | App-private `tts_cache/` | Deleted on **Delete all my data** or voice/name change |
| Android backups | Disabled | `android:allowBackup="false"` + exclusion rules |

---

## What Leaves Your Phone (Only When You Use a Feature)

1. **Google Gemini (required for AI replies)**: Your prompt, trimmed recent chat context, relevant memory snippets, and tool results needed to answer your question go directly over HTTPS from your phone to Google using **your own API key**.
2. **ElevenLabs (optional)**: Only the reply text to be spoken is sent directly to ElevenLabs using **your own voice key**. Skipping the voice key keeps Iky strictly text-only.
3. **Email Provider (optional)**: Iky connects directly to Gmail/IMAP/SMTP using your credentials. Email bodies, senders, and subjects are **not persisted** in Iky's database.
4. **Calendar (on-device)**: Read and written directly via Android's local calendar provider.
5. **Web Search (only when invoked)**: Only the concise search query goes out over HTTPS.
6. **GitHub Releases Update Check**: Requests only public release metadata (`HEAD /releases/latest`, `latest.json`) — zero personal identifiers.
7. **Help & Feedback (strictly opt-in)**: Nothing leaves your phone automatically (including crashes). Only when you explicitly tap **Send** does the report go to the configured `FEEDBACK_ENDPOINT` (`feedback-worker/`, 180-day expiry). Diagnostics omit keys, tokens, emails, names, phone numbers, chat history, to-dos, and calendar data. Reported reply text is **OFF by default** and included only if you toggle it on.

---

## Controls You Always Have

- **Learn from my chats**: Toggle off in **Settings → Memory** to stop automatic memory extraction.
- **Hide content in recent apps / App Lock**: Enable in **Settings → Privacy & Data** for biometric/PIN lock (30 s timeout) and `FLAG_SECURE` screen protection.
- **Clear chat history**: Removes conversations while preserving saved long-term memories.
- **Delete all my data**: Wipes the encrypted database, Keystore keys, email credentials, cached TTS audio, alarms, notifications, and preferences, returning Iky to fresh onboarding.

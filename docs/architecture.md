# Architecture Overview

Iky is a **standalone, on-device Android assistant** built with Flutter, Dart, SQLCipher, and native Kotlin services. There is **no mandatory backend server**.

---

## System Diagram

```text
+-----------------------------------------------------------------------+
|                           Flutter UI Layer                            |
|  HomeScreen · ChatScreen · IkyLiveScreen · TasksScreen                |
|  SettingsScreen (+ sub-screens) · OnboardingScreen · Help & Feedback  |
+-----------------------------------------------------------------------+
|                            Provider State                             |
|        ChatProvider   ·   TaskProvider   ·   SettingsProvider         |
+-----------------------------------------------------------------------+
|                             Core Services                             |
|  GeminiAgentService     ·  BriefingService     ·  MemoryService       |
|  VoiceService           ·  EmailService        ·  CalendarService     |
|  DeviceActionService    ·  WakeWordService     ·  WebSearchService    |
|  AppUpdaterService      ·  FeedbackService     ·  SpeedCheckService   |
|  SecretStoreService     ·  SafeLogger          ·  DiagnosticLog       |
+-----------------------------------------------------------------------+
|             Persistence, Scheduling & Native Android Layer            |
|  LocalDbService (SQLCipher AES-256, WAL, schema v9, pre-mig backups)  |
|  AlarmAudioService + Kotlin ReminderAlarmReceiver / PlaybackService   |
|  LocalNotificationService · BackgroundWorkerService (WorkManager)     |
|  Android Device Admin (screen lock) · MethodChannel("iky/system")     |
+-----------------------------------------------------------------------+
```

---

## Subsystems

### 1. AI Conversation & Tool Calling (`GeminiAgentService`)
- Discovers supported Flash/Flash-Lite models once via `ListModels` (`x-goog-api-key` header), prioritizes fast models with `thinkingBudget: 0` (when supported), and caches the active model.
- Streams replies over byte-buffered SSE (`streamGenerateContent?alt=sse`) with cutoff auto-continuation, cancellation support, and explicit HTTP error mapping.
- Executes verified on-device tools across **to-dos**, **routines**, **reminders**, **long-term memories**, **email**, **calendar**, **web search**, and **screen lock**. Every write reads back from storage (`{ok, id, reason}`) before confirming, and destructive/external actions return confirmation cards.
- Preserves full Gemini response `parts` (`thoughtSignature` + `functionCall.id`) across multi-turn tool chains.

### 2. Smarter Daily Briefing (`BriefingService`)
- Aggregates readable calendar events, unread emails, overdue/today to-dos, and active reminders.
- Scores and prioritizes urgent emails, overdue items, and the next upcoming calendar event (skipping already-ended events) into both structured cards and a concise spoken rundown.

### 3. Long-Term Memory (`MemoryService` + `LocalDbService`)
- Separate encrypted `memories` table surviving **Clear chat history**.
- Lightweight non-blocking extraction runs periodically on user turns while filtering out sensitive facts (health, finances, IDs, credentials, addresses) and behavioral inferences from tool clicks.
- Retrieval combines pinned weight, token/prefix/stem overlap, category intent boosts, and recency — updating `last_used_at` only on items actually matched or pinned.

### 4. Voice, Dictation & Wake Word (`VoiceService`, `IkyLiveScreen`, `WakeWordService`)
- Curated ElevenLabs premade voices (**Alice**, **Lily**, **Sarah**) synthesized via `eleven_turbo_v2_5`, split into sentences for fast time-to-first-audio, normalized for spoken delivery (times, symbols, Markdown stripped), and cached locally under `tts_cache/` by SHA-256 hash.
- Continuous accumulating speech recognition (up to 120 s) with configurable silence wait and locale (`en_IN` / `en_US`), full-screen **Iky Live** hands-free mode with barge-in, and optional on-device `"Hey Iky"` wake word via user-supplied Picovoice AccessKey + `.ppn` file.

### 5. Storage, Backups & Migration Safety (`LocalDbService` + `SecretStoreService`)
- **SQLCipher (`iky_bot_encrypted.db`, WAL + `busy_timeout`, schema v9)** encrypted with a 32-byte key in Android Keystore (`flutter_secure_storage`).
- Keeps the 2 latest pre-migration backup snapshots in app-private storage, auto-restores on failed migration, logs before/after counts for the hidden **Upgrade check**, and maintains tombstones + fired-occurrence ledgers so deleted reminders never resurrect.

### 6. Exact Alarms & Safety Net (`AlarmAudioService` + `BackgroundWorkerService`)
- Unified spoken reminder pipeline across routines, to-do reminders, chat reminders, snoozes, and test clips using exact alarms (`setAlarmClock` / `SCHEDULE_EXACT_ALARM`) and a native foreground `mediaPlayback` service (`WakeLock` + `USAGE_ALARM`).
- Periodic WorkManager checks reconcile overdue items and orphans without resurrecting tombstoned items.

### 7. Optional Edge Services (Non-Mandatory)
- **`feedback-worker/`**: Optional Cloudflare Worker + KV (180-day TTL) + `FeedbackGuard` Durable Object for voluntary user feedback submitted from **Settings → Help & feedback**.
- **`proxy/`**: Optional Cloudflare Worker allowing custom builders to keep vendor API keys off-device.

### 8. Updates & Observability (`AppUpdaterService`, `StartupTrace`, `PerformanceTracker`)
- Token-free GitHub Releases checks (`HEAD /releases/latest` redirect → `latest.json` → API fallback), ABI-matched APK selection (`arm64-v8a` / `armeabi-v7a`), `SHA256SUMS.txt` verification, and Android `FileProvider` install flow.
- Hidden **7-tap Version Diagnostics** expose startup timings, frame p50/p90/p99 metrics, task/alarm audit logs, and upgrade checks — all redacted via `SafeLogger`.

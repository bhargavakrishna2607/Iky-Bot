# Changelog

All notable changes to **Iky** are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [2.2.6] - 2027-01-01

### Added
- **Evening Wrap-Up card (Home, after 8 PM)**: Quiet on-device summary showing timestamped items completed today (`todos` and `tasks` — does not guess un-timestamped standalone reminders) and still-pending overdue/due-today items, with zero new notifications or background jobs.
- **Move all overdue to tomorrow**: One-tap bulk move for one-time overdue to-dos and reminders behind a confirmation dialog. Preserves each item's original clock time, keeps date-only items strictly date-only, skips recurring reminders, cancels old alarms before rescheduling, keeps ID-linked to-dos in sync, and supports a single 6-second **Undo** restoring every item verbatim.
- **High priority flag for to-dos (DB `v10 → v11`)**: Added `is_high_priority` (idempotent `ALTER TABLE` migration with in-process + cross-isolate locking and non-destructive failure recovery), **High** badge, 1-tap flag toggle, New To-do sheet switch, and priority-first sorting inside every bucket.
- **Deeper on-device Chat History search**: Searches older local message contents via parameterized SQLite `LIKE ... ESCAPE '\'` (treating `%` and `_` as literal text), displays matching snippet previews, and opens the tapped conversation.
- **README screenshots**: Added real dark-mode screenshots (`Home`, `Chat`, `Email summary`, `Tasks`, `Iky Live`) rendered with fake sample data (`Alex`, `example.com`) and real fonts/icons in `docs/screenshots/`.

### Fixed
- **Home briefing subtitle**: Wrapped `"Mail, schedule & priorities"` onto two lines so it no longer clips on narrow phones or larger text sizes.

## [2.2.5] - 2026-12-29

### Fixed
- **Fixed `DatabaseException(database_closed 1)` when asking `"What are my tasks?"`**:
  - Switched `LocalDbService` to `singleInstance: false` so background isolates (WorkManager `pollNewEmails` / `reconcileAlarms`, alarm callbacks, and notification actions) no longer share and close the UI isolate's native SQLCipher connection via `sqflite_sqlcipher`'s static `_singleInstancesByPath` map.
  - Closed temporary `LocalDbService` instances cleanly in `alarm_audio_service.dart` `finally` blocks so isolated handles do not leak.
  - Updated `LocalDbService._database()` and `close()` to check `isOpen`, synchronize opens via a single in-flight future with a close epoch guard, and reopen existing databases non-destructively (never renaming, restoring `.bak`, deleting, or recreating the DB on reopen).
  - Added `_runWithDb` retry-once recovery on native `database_closed` errors for task, to-do, reminder, and tracked calendar queries.
- **Friendly local error messages**: Replaced raw `Details:` / exception type output in `GeminiAgentService` and `ChatProvider` with plain-language messages while keeping technical details inside `DiagnosticLogService`.

## [2.2.4] - 2026-12-27

### Added
- **Overdue Reminder Actions (Chat & Home)**: Added inline **Done**, **Snooze** (`15 min`, `1 hour`, `Tomorrow 9:00 AM`), and **Reschedule** (date + time picker) buttons on overdue reminders in both Chat and Home. Every action cancels the old alarm first to prevent duplicates, avoids ringing past timestamps, and keeps ID-linked to-dos/routines in sync.
- **Email Summary Quick Actions**: Added **Open**, **Draft reply**, and **Remind me** chips under email summary cards in Chat using sender display names (zero email body/snippet stored in `actionPayload`). Drafts never send without the existing confirmation card.
- **Home Today Summary Strip**: Displays the next upcoming calendar event, total overdue items (to-dos + reminders), and cached/background-refreshed important unread email count.
- **5-Second Reminder Delete Undo**: Swipe-to-delete and the trash button on **Tasks → Reminders** now offer a 5-second **Undo** that restores the exact reminder row (preserving `linked_item_id`, `linked_item_type`, and removing its tombstone), re-schedules future reminders cleanly, and never rings past reminders immediately.

### Fixed
- **Live Task Follow-ups & Overdue Detection**: Unified `_buildLiveTasksOverviewReply()` and Gemini's `list_tasks` tool on `_loadLiveItemsSnapshot()` (returning `todos`, `tasks`, and `reminders` together), extended `_toolsForIntent` to inspect the last 4 messages, and added `TimeFormatter.isReminderOverdue` (date-only reminders turn overdue only after `23:59:59.999` local time; recurring reminders are never flagged overdue).
- **UI, Transitions & Light-Mode Contrast**: Scoped Recent Activity snackbars to `HomeScreen` (4 s, cleared on tab switch), cleared back-arrow padding on collapsed `SliverAppBar`s, made all pushed route transitions opaque slides, raised light-mode markdown link contrast to `#0F6B5B` (`>= 4.5:1`), wrapped long settings and **What's new** titles onto 2 lines (without shrinking or duplicating identical subtitles), and stopped chat/briefing TTS on typing without interrupting native ringing reminders.
- **Updater Cache Parsing & Retry**: Fixed `AppUpdaterService.initialize()` to parse cached `latest.json` payloads (stripping any UTF-8 BOM), logged exact failure details to `DiagnosticLogService`, and switched the button label to **Retry** on failed checks.

## [2.2.3] - 2026-12-27

### Added
- **Overdue & Day-Change Handling**: Added `TodoItem.isOverdue`, `TaskProvider.overdueTodos`, and automatic midnight/resume refresh (`refreshOnResumeOrDayChange`) so unfinished past-due items appear under **Overdue** while **Today** strictly uses the local calendar date.
- **Friendly Timestamps**: Added `TimeFormatter.parseFlexibleDate` and `formatFriendlyDateTime` (`"Today, 4:26 AM"`, `"Yesterday, 8:15 PM"`, `"Dec 24, 9:00 AM"`).

### Changed
- **Seamless 1.80s Opening Animation**: Tightly cropped all 5 density splash PNGs to `72 dp` with 0 px transparent margin, aligned the Android 12+ `android12_animated_icon.xml` vector to `72.0×24.4 dp`, and updated `IkyIntroOverlay` to hold centered with a soft dot bounce (`0–300 ms`), ease out to `58 dp` beside `56 sp` `"Iky"` (`10 dp` gap, `300–900 ms`), hold (`900–1400 ms`), and crossfade over a `Stack` directly into Home (`1400–1800 ms`).
- **Whole-Mailbox Email Search & Complete Briefing**: Removed the `_unreadHeaderCache` early-return in `EmailService.searchEmails`, added `includeSpamTrash=true` and multi-word/domain alias expansion on Gmail REST, added `[Gmail]/All Mail` / `Spam` / promo folder search with OR criteria on IMAP, deduplicated and sorted results newest first (up to 50 matches with `has_more` for `"show more"`), removed `.take(2)` on important unread emails in `BriefingService`, and added retryable error states on the written briefing sheet.
- **Fluid 60fps Iky Live Orb & Transition Polish**: Replaced `_LiveOrbPainter`'s flat circle and bars with a layered 3-lobe fluid morphing orb (`idle`, `listening` with live mic dB, `processing` swirl, `speaking` cadence pulse), removed the `Hero` wrapper causing the flying mic icon on open/close, made `IkyRoute.push` opaque (`260 ms`/`220 ms`) to eliminate overlapping screens, fixed `"1 open item"` singular/plural copy, and showed cached local tasks before background sync.

### Fixed
- **ID-Linked Reminders & Safe One-Time Repair**: Added `linked_item_id` and `linked_item_type` columns (DB schema `v10`) with index on `reminders`, replaced title-based matching with `LocalDbService.listLinkedReminders` / `syncLinkedRemindersForItem` across to-do and routine completion/deletion (including pre-delete notification cancellation snapshots in `TaskProvider` and `GeminiAgentService`), and switched legacy cleanup to a strictly one-time `runOneTimeLegacyReminderRepair` (`meta_flags['legacy_reminder_repair_v10']`) that never deletes rows and skips future, undated, active-title, post-close, already-linked, or ambiguous duplicate reminders.

## [2.2.2] - 2026-12-26

### Changed
- **Smaller, Balanced Orb-i Mark**: Re-proportioned `Orb-i` cleanly across vector icons, Android adaptive foreground/monochrome layers, splash PNGs (`fg_scale: 0.44`), `android12_animated_icon.xml` (`500 ms`, zero overshoot), onboarding (`58 dp`), About (`40 dp`), chat header (`28 dp`), What's New (`28 dp`), and Home orb (`34 dp`). Removed fuzzy neon halos and floating ground shadow ovals; fixed `y` descender spacing on `docs/screenshots/iky_header.png`.
- **Redesigned Opening Animation (`1.50 s`)**: Replaced the bouncing/ripple painter with a calm matte-obsidian (`#0E1014`) horizontal lockup reveal (`[Orb-i 38 dp] Iky`) using `easeOutQuart`, brief resting hold (holds until `appReady`), instant tap-to-skip, and `500 ms` reduced-motion fade.
- **Email & Daily Briefing Accuracy**: Added shared `EmailService.classifyEmail`, `formatSenderName`, `cleanHtmlSnippet` (strips `<style>`/`<script>`/HTML/quoted replies without persisting bodies), and `buildRankedInboxSnapshot`. Fetched `List-Unsubscribe`, `Auto-Submitted`, `Precedence` headers and Gmail `labelIds`, passed `includeBody: true` cleanly for chat email summary/search tools (scanning up to 12–20 unread emails so promos never bury human messages), sorted `BriefingService` calendar events chronologically, and kept promo counts separate from important unread totals.

## [2.2.1] - 2026-12-26

### Added
- **Written Daily Briefing Sheet**: Tap the **Daily Briefing** card on Home to read your prioritized rundown (`Urgent`, `Next`, `Today`, `Inbox` tags, live counts, `Listen`, and `Prioritize` shortcut) even without a voice key configured.
- **Gentle On-Device Proactivity**: Added a quiet, zero-network **Smart Nudge** strip on Home for overdue to-dos, busy 3+ item days, or morning rundowns.
- **Documentation & Governance**: Added `docs/privacy.md`, `CONTRIBUTING.md`, `CODE_OF_CONDUCT.md`, and `LICENSE`, modernized `SECURITY.md` and `docs/architecture.md`/`docs/troubleshooting.md`, and refreshed `README.md`.

### Changed
- **Refined Opening Animation & Logo**: Tightened `IkyIntroOverlay` to a calm, focused `1.75 s` arrival (removed drifting particles, kept hold-until-ready, tap-to-skip, and `600 ms` reduced-motion fade), shortened Android 12+ splash duration to `650 ms`, added a dual-tone hairline glass rim to `IkyLogo`, disabled muddy outer blur on small inline icons (`<= 40 dp`), and balanced optical sizing across onboarding (`88 dp`) and chat header (`34 dp`).
- **Accessibility & Design Tokens**: Raised `darkTextTertiary` to `#8E96A6` (WCAG AA `>= 4.5:1` on dark cards) and added `AppRadius`, `AppElevation`, and `AppMotion` tokens.
- **Upgraded AI Brain, Memory & Briefing**: Rewrote the main system prompt and added detailed parameter descriptions across all 28 Gemini tools; upgraded `BriefingService` to rank overdue items, score urgent mail above newsletters, skip finished calendar meetings, and safely handle empty email subjects; upgraded memory retrieval with 4-char prefix stem matching, category intent boosts, and honest `last_used_at` updates.
- **Cleaner Spoken Voice Flow**: Enhanced `VoiceService.prepareForSpeech` and `splitSentences` for code blocks, symbols (`>`, `&`, pipes), inline emphasis, and abbreviations (`Dr.`, `e.g.`, decimals, `a.m.`/`p.m.`), alongside calmer **Iky Live** turn-taking copy.

## [2.2.0] - 2026-12-25

### Added
- **Direct Feedback Inbox (`Settings → Help & feedback`)**: Added a live Cloudflare Worker + KV inbox (`POST /v1/reports`, 180-day retention, `FeedbackGuard` idempotency and rate limits, optional Telegram alerts), `scripts/read_feedback.ps1`, `docs/feedback-inbox.md`, redesigned feedback form with `"Include app info"` plain-language toggle, `"My reports"` status list with Retry, and `"Share another way"` fallback on failure.
- **New Orb-i Logo & Opening Animation**: Designed the vector `Orb-i` icon (plus saved `Wave-i` and `Halo-i` alternatives in `design/logo-alternatives/` and `scripts/switch_logo.ps1`), Android adaptive/monochrome/notification vector icons, README header artwork, midnight `#0E1014` splash with Android 12+ animated vector drawable, 2.8s single-controller Flutter floating intro with tap-to-skip and 600ms reduced-motion fade, and **Replay intro** in hidden diagnostics.

### Changed
- **Redesigned Settings Hub**: Rebuilt **Settings** with a top profile card, grouped calm sections (`You`, `Accounts`, `Alerts`, `Controls`, `Look & feel`, `Safety`, `Help`), reusable `SettingsSection`/`SettingsTile`/`StatusChip` widgets, merged **Check connection**, single collapsible notifications health card, collapsible wake-word **Advanced** slider, separated **Danger zone**, and overflow menu inside **Updates & About**.
- **Release & Polish Guards**: Hardened `scripts/release.ps1` to require `FEEDBACK_ENDPOINT` in public builds (zero vendor keys, blocking `ADMIN_TOKEN`, Telegram token regex scan) and removed stale `flutter_launcher_icons`/`flutter_native_splash` configs and unused dependencies.

## [2.1.2] - 2026-12-23

### Fixed
- **Crash Dialog Accuracy**: Switched crash prompts to check Android `ApplicationExitInfo` (API 30+) so only real crashes (`REASON_CRASH`, `REASON_CRASH_NATIVE`, `REASON_ANR`) or fatal uncaught Dart errors prompt on next launch — never swipe-aways, low-memory kills, force-stops, updates, or layout warnings. Added up to 30 sanitized navigation breadcrumbs to crash reports.
- **Resilient Local Shortcuts & Clearer Gemini Errors**: Ensured `LocalDbService.ensureConversation` initializes before use and wrapped DB persistence inside chat turns so `"What are my tasks?"` always works offline or with a rejected key. Replaced generic `"Something went wrong"` errors with specific HTTP/reason messages (including Google Cloud `API_KEY_ANDROID_APP_BLOCKED` steps), added key health + **Test key** in **Settings → Connections**, and avoided repeated calls with a known-rejected key.
- **Tag-Only Update Check Fallback**: When `latest.json` and the GitHub REST API fail or return errors, `AppUpdaterService` now compares the `HEAD /releases/latest` redirect tag directly (avoiding false errors when an older release is published), builds direct download URLs, and shows **Last checked** time in **Updates & About**.

### Added
- **Developer Report Destinations (`FEEDBACK_EMAIL` & `FEEDBACK_ENDPOINT`)**: Added optional `FEEDBACK_EMAIL` build config alongside `FEEDBACK_ENDPOINT` with **Send to developer** (direct HTTPS POST or pre-addressed email draft with `mailto:` fallback) and **Share another way**, a hidden **Send test report** button in Diagnostics, and `scripts/deploy_feedback_worker.ps1`.

## [2.1.1] - 2026-12-22

### Added
- **Help & Feedback (`Settings → Help & feedback`)**: Added bug, slowness, wrong/cut-off reply, idea, and other report types with optional compressed screenshots (~1 MB), privacy-scrubbed diagnostics JSON (<=16 KB, never keys/emails/names/phones/chats/to-dos) with an exact preview sheet, `"Report this reply"` in the message long-press menu (reply text OFF by default), crash-on-next-launch prompt, `"Copy app info"` in Updates & About, Android share sheet delivery, optional `FEEDBACK_ENDPOINT` POST with offline queue + reference ID (`IKY-XXXX`), and optional `feedback-worker/` Cloudflare Worker + `docs/feedback-setup.md`.
- **Speed Check (`Settings → Connections`)**: Added one-tap connectivity, Gemini TTFB/total speed, and ElevenLabs reachability check with plain-language results, fix hints, and diagnostics integration.
- **API-free Update Check**: Switched `AppUpdaterService` to check `HEAD /releases/latest` (without following redirects) + `latest.json` before falling back to the GitHub REST API, added hidden **Update check** details tab (7-tap diagnostics), always-visible **Open release page** / **Copy download link** buttons, and `latest.json` generation in `scripts/release.ps1` (4 release assets).

### Changed
- **Faster 429 / Daily Limit Feedback**: Removed slow retries and reduced model fallback depth on failing keys so HTTP 429 fails fast with `"Your Gemini free limit is used up for now. It resets daily. Tap for options."` and a **Check usage** button.

## [2.1.0] - 2026-12-18

### Added
- **Redesigned Iky Live**: Rebuilt the fullscreen voice experience around a deep midnight background, a large audio-reactive single-painter orb (mint listening, lavender speaking, warm amber thinking shimmer, soft red error), state labels & hints above/below the orb, 22-24sp fading live captions, top Alice/Lily/Sarah voice switcher + settings sheet, and accessible 48dp+ circular bottom controls (Mute, Stop/Talk, Keyboard).
- **Recent Activity Management**: Added swipe-to-remove and header **Clear** with a 5-second **Undo** snackbar (hides cards without erasing DB history) alongside an overflow **...** menu separating **Remove from recent** from confirmation-protected **Delete chat**.
- **New Chat on Return**: Added configurable **Start a new chat when I return** policy (`Immediately`, `After 2 minutes` [default], `After 15 minutes`, `Never`) in **Privacy & Data**, **Continue last chat** chip on fresh chats, and lifecycle guards so active streaming replies, dictation, notification opens, and Iky Live sessions are never interrupted.
- **Smooth Mode & Performance Telemetry**: Added release-enabled `PerformanceTracker` (`Performance` tab in hidden diagnostics with per-screen build/raster p50/p90/p99, >16.7ms/>33ms percentages, Hz, and copyable report) and **Smooth mode** (`Auto` / `On` / `Off`) in Appearance.

### Changed
- **Smoothness & Streaming**: Converted `VoiceOrbWidget` to a single `CustomPainter` inside a `RepaintBoundary`, throttled streaming chat UI updates (~24ms), memoized Markdown entity linkification, replaced `Opacity` saveLayers in `StaggeredOnce` with `FadeTransition`, and scoped `Provider` rebuilds with `context.select`.
- **UI Polish**: Unified 22dp card corner radii, 48dp minimum icon/menu touch targets, 260ms Smooth-gated bubble entrance animations, Markdown spacing, and 0-message conversation filtering across Recent Activity and Conversations.

## [2.0.9] - 2026-12-16

### Fixed (build 214)
- **Updated Repository Owner (`bhargavakrishna2607/Iky-Bot`)**: Updated in-app updater endpoints (`githubRepo`, `latestReleaseApiUrl`, `releasesPageUrl`), Settings Releases link, docs, and release script references to `bhargavakrishna2607/Iky-Bot` while preserving multi-hop HTTP redirect following in `AppUpdaterService` (`301`/`302`/`303`/`307`/`308`).

### Fixed (build 213 hotfix)
- **Complete, Uncut Replies & Byte-Buffered SSE**: Added a byte-buffered SSE parser (`parseSseByteStream`) that handles split UTF-8 characters and split JSON lines, raised chat `maxOutputTokens` to `2048` (keeping `thinkingBudget: 0` where supported), tracked `finishReason` and token counts in `LatencyTrace`, and auto-continued on early cutoffs (`MAX_TOKENS`/stream drops) while marking unrecovered partial/stopped replies `Incomplete`/`Stopped` with a **Retry** button and excluding broken/incomplete turns from Gemini history.
- **No Dropped Concurrent Messages & Strict Intent Routing**: Queued overlapping sends sequentially so fast follow-ups never cancel or drop the active turn, tightened local routing and stalling guards so conversational prompts (`"can you hear me"`, `"what ?"`, `"?"`, `"how do u work"`) go straight to Gemini without triggering task summaries, unwrapped backticked emails so emails never render monospace, and stripped raw Markdown from Iky Live transcripts.
- **Model Failover & Cold-Start Keystore Reliability**: Prioritized `gemini-3.1-flash-lite` ahead of slower/deprecated models (`gemini-3.8-flash` removed), coalesced concurrent `SecretStoreService.initialize()` calls with extended cold-boot Keystore timeouts (`3.2s` init / `2.5s` DB key read), and set Dev arm64 `versionCode` to `2000 + buildNumber` (`2213`) so updates install cleanly over previous builds.

### Added
- **Iky Live & Smarter Microphone**: Added a full-screen **Iky Live** hands-free conversation mode with a living audio-reactive orb and waveform, tap-to-interrupt (barge-in), Mute, Repeat, Auto-listen, and Switch to text. Continuous dictation now accumulates across Android recognizer restarts up to 120s, lets you configure silence wait (`1.5s`, `3s`, `5s`) and language (`English (India)` / `English (US)`), and never auto-sends partial speech (default Auto-send OFF, or 2-second cancel countdown when ON).
- **Edit, Regenerate, Delete & Rich Chat**: Added user message **Edit & resend**, assistant **Regenerate reply**, message **Delete** confirmation, **Stop generating**, day date separators, clickable emails/links/phone numbers, fenced code blocks with syntax highlighting & **Copy code**, Markdown tables, and live search + swipe delete in **Conversations**.
- **Safety Net & What's New**: Added automatic pre-migration snapshots (last 2 kept in app backups) with rollback on migration failure, pre/post upgrade count verification in the hidden diagnostic report, and a once-per-update swipeable **What's new in 2.0.9** tour.
- **Device Actions & Optional "Hey Iky" Wake Word**: Added **Settings → Device actions** for `"lock the screen"` via Android Device Admin (`Ask before locking` toggle + uninstall help) and optional **Settings → Hey Iky wake word** (OFF by default) using user-supplied Picovoice AccessKey & `.ppn` keyword file inside a swappable `WakeWordEngine` + Android 14+ microphone foreground service.

### Fixed
- **Deleted Reminders Stay Deleted**: Fixed orphaned SafetyNet entries (~2h OEM Doze re-fires), snooze alarm leaks, native receiver repeating re-arms without checking SQLite, and boot rescheduling of deleted items using unified DB + native tombstones and a fired-occurrence ledger. Exposed a **Reminders** segment (`To-do | Reminders | Routines`) in Tasks and **Scheduled alarms** / **Fire log** tabs in diagnostics.
- **Reply Speed & Empty Chats**: Added persistent pooled IMAP reuse + header-only caching, TLS pre-warm, instant local time/tomorrow-schedule answers, tool progress status pills, cancellation of in-flight requests, short-summary spoken replies (`~20s`) with **Read full answer**, `IKY_LATENCY` timing traces, and automatic pruning of 0-message conversations.
- **Midnight Charcoal Look & Home Header**: Refined dark theme (`#0E1014` charcoal + mint & muted lavender accents), slimmed Poppins font bundle, fixed the large top gap under the Home date row, and upgraded the 1.9s cold-start intro choreography.

## [2.0.8] - 2026-12-14

- **Faster app start**: Iky now opens much quicker with a smooth welcome animation that never stalls on a blank screen.
- **Setup stays saved**: Your name, preferences, and tasks stay safely saved across restarts and app updates without resetting setup.
- **Spoken reminders & messages together**: Every reminder (routines, to-dos, chat reminders, and snoozes) now speaks aloud and shows a clear notification and chat message at the same time, with a new **Reminder voice check** in Settings.
- **Cleaner Settings & version display**: Fixed cropped headers and subtitle text in Settings, and corrected how your installed app version number is shown.
- **In-app updates**: Check for updates inside **Settings → Updates & About** to download, verify, and install new releases directly on your phone.

### Fixed (2.0.7 build 210)
- **Unified Spoken Reminder Pipeline**: Routed routines, to-do reminders, chat-created reminders (`create_reminder`), 10-minute notification snoozes, and test reminders through one native Android pipeline (`setAlarmClock` / exact alarm -> `ReminderAlarmReceiver` -> `ReminderPlaybackService` foreground `mediaPlayback` service with `WakeLock`, simultaneous notification + `MediaPlayer` `USAGE_ALARM`/`CONTENT_TYPE_SPEECH` audio focus, 6s-timeout + 1-retry missing-clip synthesis fallback, per-reminder `FileProvider` custom-sound `NotificationChannel` backup, and default sound + `"Voice couldn't play: ..."` chat fallback), plus boot/app-update rescheduling and `TaskProvider` voice-ready/missing indicators.
- **Reminder Voice Diagnostics**: Expanded **Settings → Notifications & Reminders** with a 9-point **Reminder voice check** (ringer mode, alarm volume, Do Not Disturb, battery optimization, OEM autostart guidance, exact alarms, channel importance, voice key, next clip cache), **Test spoken reminder (30 seconds)**, and **Last reminder** delivery status.

### Fixed (2.0.7 build 209)
- **Fast Cold Start & Visible Intro**: Switched `SecretStoreService` from 14 sequential Keystore reads to a single `readAll()` with a time budget, skipped redundant per-launch DB migrations once verified, ran parallel startup initialization, deferred notification/calendar/WorkManager/updater/model setup until after the first interactive frame, fixed `IkyIntroOverlay` holding visibly until init finishes (never fading to a black screen), and added `StartupTrace` (`IKY_STARTUP` logcat + **Startup report** diagnostic tab).
- **Onboarding Reset & Profile Persistence**: Fixed `SettingsProvider` in `main.dart` skipping disk writes (`skipPlatformInit: true`), added triple-redundant persistence (`SharedPreferences`, atomic `iky_profile_backup.json`, and SQLCipher `meta_flags` mirror) with retry recovery instead of treating read failures as a fresh install, and backed up the encrypted DB to `.bak` before migrations / preserved unreadable DBs as `.corrupt.<ts>` while restoring from `.bak`.
- **Chat, Updater & Settings Fixes**: Fixed duplicate Chat welcome greeting on double/concurrent `initialize()`, normalized ABI-split build numbers (`2209 -> 209`) in About and updater comparisons while blocking `armeabi-v7a` offers on `arm64`, and fixed Settings hub subtitle truncation and large `Settings` header clipping.

## [2.0.7] - 2026-12-13

### Added
- **Non-Blocking Animated App Intro**: Added Android 12+ `AnimatedVectorDrawable` icon splash + cold-start Flutter `IkyIntroOverlay` (<=1.2s mark draw, yellow-dot drop, soft glow pulse, wordmark fade-up, tap-to-skip, reduced-motion aware) running concurrently with startup initialization without delaying launch.
- **In-App Updater & Update Notifications**: Added 12h WorkManager background update checks (`NetworkType.connected`), 6h silent launch checks, a low-importance `App updates` notification channel deduplicated per version, a real APK download progress bar, `SHA256SUMS.txt` digest verification (refusing mismatched installs), `FileProvider` + `REQUEST_INSTALL_PACKAGES` installer launch, `"Remind me later"` / `"Skip this version"`, once-per-version **What's new in 2.0.7** bottom sheet, and first-launch dev-key migration into Keystore without overwriting user-edited or removed keys.
- **Tactile Motion & Sub-Screen Polish**: Grouped **Settings** into 8 lightweight sub-screens with `SliverAppBar.large` headers and `PageStorageKey` scroll memory, spring `Pressable` scaling, first-build `StaggeredOnce`, custom-painted `AnimatedTodoCheck` + completion celebration bursts, parallax Home header, chat `"Latest"` jump pill, and morphing Mic ↔ Send composer action wrapped in `RepaintBoundary` and `TickerMode`.

### Fixed
- **Performance & Frame Pacing**: Eliminated unconditional 60fps blurred `VoiceOrbWidget` shadows, switched `MainNavigation` from rebuilding `AnimatedSwitcher` to `IndexedStack` + `TickerMode` pausing off-screen animations, narrowed root rebuilds with `context.select`, and indexed SQLite queries in DB v8.
- **UI & Data Consistency**: Fixed bottom pill label clipping (`"Home"` / `"Settings"`) across `1.0x`–`1.4x` font scales, fixed `"Save new events to"` calendar picker header overlap and mid-word email wrapping (sectioned by account with single-line ellipsis), paired `Recent Activity` user/assistant message summaries, and added multi-line name error hints in onboarding.

## [2.0.6] - 2026-12-10

### Added
- **Inline Voice Key Setup Sheet & Personal `-Dev` Build**: Tapping **Alice**, **Lily**, **Sarah**, or **Preview** without an ElevenLabs key opens an inline guide sheet (**"To hear Iky, add your free ElevenLabs key"**) that plays the chosen voice immediately after verification, with a neutral **"Needs key"** badge when unlinked. Updated `scripts/release.ps1 -Dev` to build a single fast arm64 APK (`dist-dev/IkyBot-dev-<version>-arm64-v8a.apk`) with baked local keys that connects Gemini/ElevenLabs on first launch and skips the onboarding key-entry prompts cleanly.

### Fixed
- **Key Persistence & Removal Protection**: Added per-key retry with backoff on transient Android Keystore read failures in `SecretStoreService`, preserved cached keys instead of dropping connections on read errors, logged key-removal reasons to the hidden diagnostic log, moved **Remove key** / **Disconnect** behind an overflow menu with confirmation dialogs, and ensured Replay Welcome Guide preserves all keys and shows **Connected** + **Change**.
- **Unlocked Voices & Global Alignment Pass**: Added unified `AppSpacing` and centered button themes, removed all voice lock icons and dimming, tightened the bottom navigation pill bar so **Settings** stays untruncated at `1.3x`, made **Tasks** segmented controls scale cleanly, stacked **Settings → Connections** and **About → App Updates** for up to `1.4x` text scale without letter-by-letter wrapping, merged Home's **Today** and **Today's Routines** sections into one unified **Today** card, wrapped onboarding screens for large-text scrolling, and added tidy Title Case normalization (`ALEX` → `Alex`) while preserving mixed-case names (`McDonald`, `DeShawn`).

## [2.0.5] - 2026-12-09

### Added
- **Real To-Do List (`To-do | Routines`)**: Added a dedicated encrypted `todos` table (`due_date`, `due_time`, optional notes, optional reminder defaulting to **9:00 AM** configurable in **Settings → Profile → Default To-do Reminder**, optional **"Also add to calendar"**), grouped **Today / Upcoming / No date / Done** views with checkbox completion and swipe delete, unified **Today** overview card on Home, and `add_todo` / `list_todos` / `complete_todo` / `update_todo` / `delete_todo` agent tools.
- **Truthful Agent Enforcement & Deterministic Fallback**: Every write tool performs post-write read-back verification (`{ok, id, reason}`), created to-dos display an inline chat confirmation card with **View in Tasks** and **Undo**, a deterministic parser/fallback catches missed tool calls, status checks (`"did you add it?"`, `"where can I see it?"`) verify live DB state in the same turn, and a pending-proposal context resolves `"yes"` / `"do it"` directly.
- **Verified Tool Execution**: Every agent tool (`create_task`, `update_task`, `delete_task`, `create_reminder`, `delete_reminder`, `draft_email`, `send_email`, calendar & memory tools) now returns structured `{ok, id, reason}` results and performs post-write read-back verification so Iky never claims `"Done"` when a write fails.
- **Native Calendar Writing (`device_calendar`)**: Added `create_calendar_event`, `update_calendar_event`, `delete_calendar_event`, and `list_calendar_events` tools supporting local time zones (`TimeZone.getDefault()`), all-day events, default 10-minute reminders, daily/weekly recurrence, and 12-hour AM/PM formatting.
- **Writable Calendar Controls & Chat Undo**: Added **Settings → Calendar → Save new events to** writable-calendar picker (skipping holidays/birthdays/read-only calendars), **Open in Calendar** + **Undo** buttons on created calendar messages, **Also add to my calendar** switch on dated routines in **New Routine**, and a **Calendar** filter on the Tasks screen.
- **Long-Term Memory (Separate from Chat History)**: Encrypted long-term memory (`preference`, `routine`, `person`, `goal`, `fact`) that survives **Clear Chat History**, automatic background fact extraction & rolling summary (~every 6 user turns and on chat end/clear), sensitive-detail filtering/confirmation, keyword/recency/pinned prompt retrieval, **Settings → Memory ("What Iky remembers")** editor with **Learn from my chats** toggle, plus `"what do you remember about me?"` and `"forget <thing>"` commands.

### Fixed
- **UI & Flow Polish**: Clean non-overlapping Fade-Through tab transitions, inline-updating **App Updates** card (browser opens only from **Download update**), non-truncating `Pronunciation (optional)` label at 1.3x scale, **Replay Welcome Guide** prefilling saved name/pronunciation without wiping data, clean 1-line markdown-stripped **Recent Activity** cards, slim `"Iky is speaking..."` pill above the composer, error-tinted failure messages (never green), and once-per-mute volume hint.
- **Task & Database Persistence**: Eliminated destructive DB key rotation when Android Keystore reads throw on locked/background isolates (`SecretStoreService.getOrCreateDatabaseKey` now retries and refuses to overwrite existing keys), synchronized concurrent `_database()` initialization, preserved legacy unencrypted databases if migration defers, and avoided deleting user-created routines by title during v1 cleanup.
- **Email & Delete Confirmation Accuracy**: Propagated real `sendEmailDirect` and DB delete verification status inside `resolveConfirmation` instead of hardcoding `ok: true`.

## [2.0.4] - 2026-12-08

### Added
- **Bring-Your-Own Keys (`build 205`, Public GitHub Release Edition)**: Removed all bundled vendor API keys from public builds. User Gemini and optional ElevenLabs API keys are verified against vendor endpoints (`ListModels` with `x-goog-api-key` header; minimal ElevenLabs `Hi` TTS check) and stored exclusively in Android Keystore via a unified async accessor shared across UI and background/alarm isolates.
- **Required Gemini Onboarding Step & Mid-Use Recovery**: Added 3-step Google AI Studio onboarding screen with paste, show/hide eye, soft `AIza`/`AQ.` format warning, privacy notice, and **Fix AI Key** recovery action in Chat if removed or rejected mid-use.
- **Optional ElevenLabs Voice Key**: Added optional voice key setup with Alice/Lily/Sarah voices locked behind `"Add a voice key to hear Iky"` until verified; text-only mode works quietly with standard notification sounds.
- **Guided Email Without Google Sign-In**: Hid `"Continue with Google"` and `"Use my Google Calendar"` on public builds (`GOOGLE_WEB_CLIENT_ID` empty), added guided 3-step Gmail App Password flow (2-Step Verification link, App Passwords link, IMAP verification with specific plain-language error guidance + Gmail IMAP link), plus `"Other email provider"` custom IMAP/SMTP setup and clickable **Connect Email** prompt in Chat when unlinked.
- **Settings → Connections & Security Hardening**: Unified **Connections** card (AI with masked key + Change/Remove, Voice with masked key + Add/Change/Remove, Email Connect/Disconnect, Calendar Allow/Refresh); SQLCipher database encryption (`sqflite_sqlcipher`), hardened `AndroidManifest.xml` (`allowBackup="false"`, `usesCleartextTraffic="false"`, `exported="false"` on Iky receivers/services), redacting `SafeLogger`, 30s App Lock timeout, `FLAG_SECURE` recent-apps cover, plain-language **What Iky shares** sheet, and **Delete all my data** full wipe.
- **Token-Free GitHub Releases Updater**: Added automatic GitHub Releases check (`bhargavakrishna2607/Iky-Bot`, zero auth tokens, 6h cache, silent 24h launch check), semantic version compare, `device_info_plus` ABI APK matching (`arm64-v8a` / `armeabi-v7a`), `SHA256SUMS.txt` checksum copy, browser download install hint, Home dismissible update banner, and Settings tab indicator dot.
- **Repository & Release Guards**: Added `.gitleaks.toml`, pre-commit hook (`scripts/hooks/pre-commit`), CI `gitleaks` history scan job, `SECURITY.md`, Dependabot, and public-by-default split-ABI build + APK binary secret scanner in `scripts/release.ps1`.

## [2.0.3] - 2026-12-07

### Added
- Editable profile name (`1..24` Unicode characters) and optional spoken pronunciation with live **Hear it** preview and automatic TTS cache invalidation.
- Native `WRITE_CALENDAR` + `READ_CALENDAR` permission flow with permanent-denial detection, resume auto-refresh, and Google Calendar REST fallback.
- SQLite WAL mode, `busy_timeout`, `task_audit_log` mutation auditing, and a **Completed** task filter preserving fired one-time reminders.

### Fixed
- Preserved full Gemini response parts (`thoughtSignature` and `functionCall.id`) on multi-turn tool calls, resolving HTTP 400 errors on email summaries.
- Removed personal defaults so onboarding and Replay Welcome Guide start empty.

## [2.0.2] - 2026-12-06

### Added
- Startup `ListModels` discovery to select and cache the fastest available Flash/Flash-Lite model with `thinkingBudget: 0` and streaming SSE replies.
- Google Sign-In flow alongside App Password support, 12-hour AM/PM default formatting, dark theme, and 7-tap hidden diagnostic log.

## [2.0.1] - 2026-12-06

### Added
- Curated ElevenLabs voice synthesis (`eleven_turbo_v2_5`) with sentence splitting, early playback, speech normalization, and per-sentence MP3 caching.

### Removed
- Removed system/phone TTS fallback (`flutter_tts`).

## [2.0.0] - 2026-12-05

### Changed
- Rebuilt Iky as a 100% standalone Flutter + Dart Android application without requiring a Python backend.

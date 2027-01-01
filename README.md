<p align="center">
  <img src="docs/banner.png" alt="Iky, a private AI assistant for Android" width="100%" />
</p>

<h1 align="center">Iky</h1>

<p align="center">
  <strong>A calm, privacy-first AI assistant for Android. Bring your own keys; your data is stored on your phone.</strong>
</p>

<p align="center">
  <a href="https://github.com/bhargavakrishna2607/Iky-Bot/releases/latest"><b>⬇ Download APK</b></a> ·
  <a href="#screenshots">Screenshots</a> ·
  <a href="#key-features">Features</a> ·
  <a href="#build-from-source">Build</a> ·
  <a href="#credits">Credits</a>
</p>

<p align="center">
  <a href="https://github.com/bhargavakrishna2607/Iky-Bot/actions/workflows/ci.yml"><img src="https://github.com/bhargavakrishna2607/Iky-Bot/actions/workflows/ci.yml/badge.svg" alt="CI" /></a>
  <a href="https://github.com/bhargavakrishna2607/Iky-Bot/releases/latest"><img src="https://img.shields.io/github/v/release/bhargavakrishna2607/Iky-Bot?color=6EE7C8&labelColor=171A21" alt="Latest Release" /></a>
  <img src="https://img.shields.io/badge/platform-Android%207%2B%20(API%2024%2B)-9E8CFC?labelColor=171A21" alt="Platform Android" />
  <img src="https://img.shields.io/badge/storage-SQLCipher%20AES--256-6EE7C8?labelColor=171A21" alt="SQLCipher AES-256" />
  <img src="https://img.shields.io/badge/backend-none%20required-A2A8B6?labelColor=171A21" alt="No mandatory backend" />
</p>

---

Iky runs natively on Android using Flutter, Dart, encrypted SQLite (`SQLCipher`), and Android exact alarms — with **zero mandatory Iky backend**. You supply your own Google Gemini API key (and optional ElevenLabs voice key or Gmail App Password). Everything is stored encrypted inside your phone's Keystore and database, and requests go directly from your device to the providers you choose.

## Why Iky

| Pillar | What It Means |
| :--- | :--- |
| **Privacy-first by architecture** | No ads, no analytics, no telemetry, no account required, no cloud sync of your chats, tasks, or memories. |
| **Bring your own keys (BYOK)** | Your Gemini key, optional ElevenLabs key, and email credentials stay in Android Keystore (`EncryptedSharedPreferences`). |
| **Encrypted local state** | Conversations, to-dos, reminders, routines, and memories live in an AES-256 **SQLCipher** database (`allowBackup="false"`). |
| **Calm, capable intelligence** | Streaming replies, prioritized daily briefings, real tool calling with read-back verification, and confirmations before sends or deletes. |
| **Direct Android integration** | Exact screen-off spoken alarms, calendar read/write, continuous voice dictation, **Iky Live** hands-free mode, and optional `"Hey Iky"` wake word. |

---

## Key Features

- **Stay on top of the day**: Overdue reminders with Done, Snooze and Reschedule, move all overdue to tomorrow with Undo, high-priority to-dos, an evening wrap-up, and search across chat history.
- **Conversational AI with Verified Tools**: Streaming Google Gemini responses with function calling for to-dos, reminders, routines, daily briefings, calendar read/write, email read/search/draft/send, web search, and screen lock (`"lock the screen"`). Every write verifies against storage before claiming success, and sensitive actions always ask for confirmation.
- **Smarter Daily Briefing**: Prioritizes overdue items, urgent unread emails, upcoming calendar events (skipping finished ones), and today's to-dos into both a scannable overview and a concise, natural spoken rundown.
- **Long-Term Memory**: Remembers durable preferences, routines, people, and goals encrypted locally — separate from chat history, toggleable (**Learn from my chats**), editable, and protected against sensitive details (health, finance, IDs, passwords, addresses).
- **Iky Live & Natural Voice (Optional)**: Full-screen hands-free voice mode with an audio-reactive orb, tap-to-interrupt barge-in, 120 s accumulating dictation, silence/language controls (`en_IN` / `en_US`), and curated ElevenLabs voices (**Alice**, **Lily**, **Sarah**) cached locally as MP3s.
- **To-Dos, Reminders & Routines**: Dedicated `To-do | Reminders | Routines` segments with tombstones and fired-occurrence tracking so deleted reminders stay deleted, exact Android alarms (`SCHEDULE_EXACT_ALARM`), `Done` and `Snooze 10 min` actions, and WorkManager safety-net recovery.
- **Email & Calendar (Optional)**: Guided Gmail App Password setup (or any custom IMAP/SMTP provider) plus native Android calendar reading and writing on your chosen writable calendar.
- **Built-in Privacy & Reliability**: Biometric/PIN App Lock (30 s auto-lock), `FLAG_SECURE` recent-apps cover, **What Iky shares** transparency sheet, **Delete all my data** wipe, strict HTTPS (`usesCleartextTraffic="false"`), and ABI-matched in-app updates verified against `SHA256SUMS.txt`.
- **Optional Feedback Inbox**: Users can voluntarily submit bug reports or ideas from **Settings → Help & feedback** (`feedback-worker/`, Cloudflare KV, 180-day expiry). Nothing is sent automatically.

---

## Screenshots

<p align="center">
  <img src="docs/screenshots/home_dark.png" alt="Home" width="19%" />
  <img src="docs/screenshots/chat_dark.png" alt="Chat" width="19%" />
  <img src="docs/screenshots/email_summary_dark.png" alt="Email summary" width="19%" />
  <img src="docs/screenshots/tasks_dark.png" alt="Tasks" width="19%" />
  <img src="docs/screenshots/iky_live_dark.png" alt="Iky Live" width="19%" />
</p>

<p align="center">
  <sub>Rendered from the real app screens in dark mode with sample data only (Alex · example.com).</sub>
</p>

## Install on Android

1. Open the **[Releases page](https://github.com/bhargavakrishna2607/Iky-Bot/releases/latest)** on your Android phone.
2. Download the APK matching your device:
   - **Modern phones (2018+)**: `IkyBot-<version>-arm64-v8a.apk` *(recommended, under 32 MB)*
   - **Older 32-bit phones**: `IkyBot-<version>-armeabi-v7a.apk`
   - Optional: verify its SHA-256 digest against `SHA256SUMS.txt`.
3. Open the downloaded APK and tap **Install** (allow installs from your browser once if prompted).
4. Complete the guided first-run setup: name → Gemini API key ([Google AI Studio](https://aistudio.google.com/apikey)) → optional Calendar, Email, Voice, and Permissions.

For updates later, open **Settings → Updates & About → Check for updates**. Builds share the same signing certificate so updates install directly over your existing data.

> **OEM Battery Tip**: On Xiaomi, Oppo, Realme, Vivo, OnePlus, or Samsung phones, allow **Unrestricted** battery usage (and **Autostart** where offered) so locked-screen spoken reminders fire reliably. See [Troubleshooting](docs/troubleshooting.md).

---

## Architecture at a Glance

```text
Flutter UI (Home · Chat · Iky Live · Tasks · Settings · Onboarding)
        │
        ▼
Provider State (ChatProvider · TaskProvider · SettingsProvider)
        │
        ▼
On-Device Services (GeminiAgent · Briefing · Memory · Voice · Email · Calendar · Updater)
        │
        ├──► SQLCipher (AES-256) + Android Keystore (flutter_secure_storage)
        ├──► Android Exact Alarms + Foreground Media Playback + WorkManager
        └──► Direct HTTPS → Gemini · ElevenLabs · Your IMAP/SMTP Server
```

For full subsystem details, see [docs/architecture.md](docs/architecture.md).

---

## Privacy Summary

- **Direct provider calls**: Messages go directly from your phone to Google Gemini using your key; spoken replies go to ElevenLabs only when you add a voice key.
- **No stored email content**: Inbox reads happen on demand on your device. Bodies, senders, and subjects are never written to Iky's database.
- **Encrypted local storage**: SQLite is encrypted with **SQLCipher** (AES-256); keys and credentials live in Android Keystore; cloud/ADB backups are disabled (`allowBackup="false"`).
- **Zero hidden telemetry**: The only data ever sent to the developer is a report you explicitly tap **Send** on in **Settings → Help & feedback** (with an opt-in toggle for diagnostics).

Read the full breakdown in [docs/privacy.md](docs/privacy.md) and [SECURITY.md](SECURITY.md).

---

## Build from Source

Prerequisites: **Flutter 3.x**, **Android SDK (API 24+)**, **JDK 17+**, **PowerShell 5.1+**.

```powershell
# 1. Install pre-commit secret guard
.\scripts\install-hooks.ps1

# 2. Fetch packages, analyze, and run tests
cd app
flutter pub get
flutter analyze --no-fatal-infos
flutter test --reporter expanded
```

Configure local signing (`app/android/key.properties` from [app/android/key.properties.example](app/android/key.properties.example)) and build signed public split-ABI APKs:

```powershell
.\scripts\release.ps1 -Version 2.2.6 -BuildNumber 226 -SkipUpload
```

See [docs/setup.md](docs/setup.md) and [docs/release-process.md](docs/release-process.md) for local dev builds (`-Dev`) and publishing steps.

---

## Repository Layout

```text
app/               Flutter Android application (lib/, test/, android/, assets/)
design/            Logo SVG master
docs/              Architecture, privacy, setup, security, release & troubleshooting guides
feedback-worker/   Optional Cloudflare Worker + KV inbox for user-submitted feedback
proxy/             Optional Cloudflare Worker proxy to isolate vendor keys server-side
scripts/           Build, release, hook, logo generator/switcher, and feedback reader scripts
```

---

## Documentation

- [Setup & Local Development](docs/setup.md)
- [Architecture Overview](docs/architecture.md)
- [Privacy Policy & Data Flow](docs/privacy.md)
- [Security Architecture](docs/security.md) & [Security Policy](SECURITY.md)
- [Release Process](docs/release-process.md)
- [Feedback Inbox Guide](docs/feedback-inbox.md) *(developer command: `Run scripts\read_feedback.ps1 -New and summarize the issues`)*
- [Troubleshooting](docs/troubleshooting.md)

---

## Tech Stack

| Area | Used |
| :--- | :--- |
| App | Flutter, Dart, Provider |
| Storage | SQLCipher (SQLite), Android Keystore |
| AI and voice | Google Gemini, ElevenLabs (optional) |
| Background | Android exact alarms, WorkManager |
| Optional services | Cloudflare Workers and KV |

---

## Contributing & Community

Contributions, bug reports, and documentation fixes are welcome!

- Read [CONTRIBUTING.md](CONTRIBUTING.md) before opening a pull request.
- Please follow our [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md).
- Report vulnerabilities privately using [SECURITY.md](SECURITY.md).
- Track releases in [CHANGELOG.md](CHANGELOG.md).

---

## Credits

- **Bhargava Krishna**: creator and developer ([@bhargavakrishna2607](https://github.com/bhargavakrishna2607))
- **Claude by Anthropic**: AI assistance with bug review, feature planning and documentation

---

## License

© 2026 Bhargava Krishna. All rights reserved. Personal, non-commercial use only, with **no warranty**. See [LICENSE](LICENSE) for details.

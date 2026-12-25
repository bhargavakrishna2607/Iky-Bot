![Iky](docs/screenshots/iky_header.png)

# Iky — Personal AI Assistant for Android

[![CI](https://github.com/bhargavakrishna2607/Iky-Bot/actions/workflows/ci.yml/badge.svg)](https://github.com/bhargavakrishna2607/Iky-Bot/actions/workflows/ci.yml)

**Iky** is a standalone, privacy-first Android personal assistant built with Flutter and Dart. It runs entirely on your phone with zero Python or remote Iky backend: bring your own free Google Gemini API key (and optional ElevenLabs voice key and Gmail App Password) stored encrypted on your device.

> **Personal project, no warranty.** All rights reserved.

---

## Features

- **Conversational AI on Your Terms**: Streaming Google Gemini replies with function calling for tasks, reminders, daily briefings, calendar agenda, email summaries, web search, and screen lock (`"lock the screen"`), plus message **Edit & resend**, **Regenerate**, clickable links/emails/phones, and code blocks with **Copy code**, using **your own API key** stored encrypted in Android Keystore.
- **Iky Live & Natural Spoken Voice (Optional)**: Full-screen **Iky Live** hands-free mode with audio-reactive orb, tap-to-interrupt barge-in, continuous 120s accumulating microphone, and configurable silence wait & language (`en_IN` / `en_US`). Choose freely between **Alice**, **Lily**, and **Sarah** with concise spoken summaries (`~20s` default + **Read full answer**).
- **Optional "Hey Iky" Wake Word (OFF by Default)**: Under **Settings → Hey Iky wake word**, paste your own Picovoice AccessKey and custom Android `.ppn` file from [Picovoice Console](https://console.picovoice.ai/). Wake detection runs 100% on-device inside an Android 14+ microphone foreground service with a persistent notification and zero audio recorded or sent beforehand.
- **To-Dos, Reminders, Routines & Daily Briefings**: Separate **To-do**, **Reminders**, and **Routines** segments (`To-do | Reminders | Routines`) backed by tombstones and fired-occurrence tracking so deleted reminders never return, exact Android alarms (`SCHEDULE_EXACT_ALARM`), WorkManager safety-net recovery, `Done` and `Snooze 10 min` notification actions, and local SQLCipher encryption (`AES-256`).
- **Guided Email Setup (Optional)**: Works out-of-the-box with Gmail via guided 2-Step Verification + 16-letter App Password, **or** any custom IMAP/SMTP provider (**Other email provider**). Sending email always asks for explicit confirmation first.
- **Calendar Access (Read & Write)**: Reads across all synced Android calendars and creates, updates, or undoes events directly on your chosen writable calendar (`Settings → Connections → Calendar → Save new events to`), with native Android timezone support.
- **Long-Term Memory (Separate from Chat History)**: Remembers durable preferences, routines, people, and goals encrypted in your local database (**Settings → Memory**), surviving **Clear Chat History**. Automatically skips sensitive data (health, finances, IDs, passwords, addresses) and can be toggled off anytime (**Learn from my chats**).
- **On-Device Privacy Controls**: Encrypted SQLCipher database, Android Keystore key storage, `allowBackup="false"`, strict HTTPS, 30-second App Lock biometric/PIN timeout, `FLAG_SECURE` screen-capture protection (**Hide content in recent apps**), **What Iky shares** breakdown, and **Delete all my data** full wipe.
- **Automatic Update Check & In-App Installer**: Token-free check every 12h against GitHub Releases matching your phone's CPU architecture (`arm64-v8a` / `armeabi-v7a`), with progress indicator, `SHA256SUMS.txt` verification before launch, and one-tap **Install update** via Android package installer.

---

## Install on Android

1. Open the **[Releases page](https://github.com/bhargavakrishna2607/Iky-Bot/releases/latest)** on your phone.
2. Download the `.apk` for your phone:
   - Most modern Android phones (2018+): pick **`IkyBot-<version>-arm64-v8a.apk`** (recommended).
   - Older 32-bit Android phones: pick **`IkyBot-<version>-armeabi-v7a.apk`**.
   - Optional: verify the SHA-256 hash against `SHA256SUMS.txt`.
3. Open the downloaded `.apk` file from your Downloads or browser notification and tap **Install**. If Android prompts, enable **Allow from this source** for your browser.

---

## First-Run Setup

1. **Name & Pronunciation (optional)**: Enter what Iky should call you and optionally how to pronounce it.
2. **Connect your AI (required)**:
   - Open [Google AI Studio](https://aistudio.google.com/apikey), sign in, tap **Create API key**, copy it, paste into Iky, and tap **Verify**.
   - Free Google AI keys have daily quota limits that reset automatically. Your key stays in Android Keystore and requests go directly from your phone to Google.
3. **Calendar (optional)**: Tap **Allow Calendar Access** to let Iky read today's synced phone events.
4. **Email (optional)**:
   - For Gmail: follow the 3-step guide in onboarding (**Turn on 2-Step Verification** → **Create an App Password** → paste your Gmail address + 16-letter code and tap **Verify**).
   - For non-Gmail accounts: select **Other email provider** and enter your IMAP host, port, SSL setting, username, and password.
5. **Voice (optional)**:
   - Sign in at [ElevenLabs](https://elevenlabs.io) → Profile → API keys → create a key with **Text to Speech** permission, paste and **Verify** — or tap **Skip for now** for text-only mode.
6. **Permissions & Done**: Grant Notifications, Exact Reminders, Microphone, and Unrestricted Battery if you want screen-off reminders.

---

## Battery & Autostart Tips for Reliable Reminders

Some Android manufacturers aggressively freeze background apps when the screen turns off. To ensure spoken alarms and reminders fire on time:

- **Xiaomi / MIUI / HyperOS**: Settings → Apps → Manage apps → Iky → turn ON **Autostart**; set **Battery saver** to **No restrictions**.
- **Oppo / ColorOS & Realme UI**: Settings → Battery → App battery management → Iky → enable **Allow background activity** and **Allow auto launch**.
- **Vivo / Funtouch OS**: Settings → Battery → High background power consumption → enable **Iky**; enable Autostart under **iManager → App manager → Autostart**.
- **Samsung / One UI**: Settings → Apps → Iky → Battery → select **Unrestricted**; also check **Settings → Battery → Background usage limits** so Iky isn't placed in *Sleeping apps*.
- **OnePlus / OxygenOS**: Settings → Battery → Battery optimization → find **Iky** → choose **Don't optimize**; also check **Allow background activity**.

---

## How to Update

- **Inside the app**: Open **Settings → Updates & About → Check for updates**. When a newer release exists on GitHub, tap **Download update** (Iky matches your phone's ABI, verifies the download against `SHA256SUMS.txt`, and opens the Android installer right inside the app).
- Iky keeps the same release signing certificate and build numbers strictly increasing so newer releases install right over your existing data.

---

## Privacy Summary

- **AI requests**: Your messages go directly from your phone to Google Gemini using your own API key.
- **Voice replies (optional)**: Only reply text goes to ElevenLabs, and only if you added your own voice key.
- **Email & calendar**: Read locally on your phone and sent to Gemini only when you explicitly ask about your inbox or schedule. Email bodies, senders, and subjects are never written to Iky's database.
- **Long-term memory**: Stays encrypted on your phone and survives **Clear Chat History**; short relevant snippets are included with your Gemini question so Iky can personalize answers. **Delete all my data** erases everything including memories.
- **On-device encryption**: SQLite database encrypted with AES-256 (SQLCipher); API keys and email credentials encrypted inside Android Keystore.
- **Zero telemetry**: No analytics, no ads, and no automatic crash tracking. The only time data leaves your device to the developer is when you explicitly tap **Send** inside **Settings → Help & feedback**.

---

## Build from Source

Prerequisites: Flutter SDK (`>= 3.x`), Android SDK, Java 17+.

```powershell
cd app
flutter pub get
flutter analyze --no-fatal-infos
flutter test --reporter expanded
```

Sign your own builds using a local gitignored `app/android/key.properties` (see [app/android/key.properties.example](app/android/key.properties.example)), then build split public APKs with zero bundled keys:

```powershell
.\scripts\release.ps1 -Version 2.2.0 -BuildNumber 218 -SkipUpload
```

For personal local testing with your own gitignored `app/env.json` keys baked in as defaults (`dist-dev/`, never committed or uploaded):

```powershell
.\scripts\release.ps1 -Version 2.2.0 -BuildNumber 218 -Dev
```

See [docs/](docs/setup.md) for architecture, release signing, and troubleshooting guides.

---

## Feedback Inbox

Users send bugs and suggestions from **Settings → Help & feedback** straight into a Cloudflare KV-backed inbox (`feedback-worker/`, 180-day expiry). See [docs/feedback-inbox.md](docs/feedback-inbox.md) for admin commands.

To review incoming reports with Antigravity:

> `Run scripts\read_feedback.ps1 -New and summarize the issues`

---

## FAQ

**Does Iky cost anything?**  
Iky itself is free and has no backend server. Google AI Studio offers a generous free Gemini API tier (with daily rate limits). ElevenLabs voice is optional.

**Why did my phone say "Allow installs from this source"?**  
Because Iky is distributed directly via GitHub Releases rather than the Google Play Store, Android asks once per browser to permit installing downloaded `.apk` files.

**How do I delete everything Iky stored?**  
Go to **Settings → Privacy → Delete all my data**. This wipes the encrypted database, Android Keystore keys/credentials, cached audio, notifications, alarms, and preferences, and resets Iky to fresh onboarding.

# Setup & Local Development

## Prerequisites

- **Flutter SDK**: 3.x stable (`flutter doctor` clean for Android)
- **Android SDK**: API 24+ (`minSdk = 24`, compile/target managed by Flutter)
- **Java**: JDK 17 (`JavaVersion.VERSION_17`)
- **PowerShell**: Windows PowerShell 5.1+ (for helper scripts in `scripts/`)

---

## 1. Environment Configuration (Secrets Stay Local)

Compile-time keys are passed via `--dart-define-from-file=env.json` inside `app/` and are excluded from Git via `.gitignore`.

Choose one option:

### Option A: Using `app/env.json` directly
```powershell
Copy-Item app\env.example.json app\env.json
```
Edit `app\env.json` with your local keys:
- `GEMINI_API_KEY`: Google AI Studio / Gemini API key
- `GEMINI_MODEL`: Default model hint (startup `ListModels` selects the fastest Flash model)
- `ELEVENLABS_API_KEY`: ElevenLabs text-to-speech key
- `GMAIL_ADDRESS` / `GMAIL_APP_PASSWORD` *(optional)*: Can also be configured inside the app UI
- `CALENDAR_ICAL_URL` *(optional)*: Public/private `.ics` URL fallback
- `GOOGLE_WEB_CLIENT_ID` *(optional)*: Web OAuth Client ID (`serverClientId`) if using Google Sign-In
- `FEEDBACK_ENDPOINT` *(public builds)*: Non-secret HTTPS URL for the optional `feedback-worker/` inbox

> Public release builds (`scripts\release.ps1` without `-Dev`) pass **only** `FEEDBACK_ENDPOINT` — never vendor API keys.

### Option B: Generating `app/env.json` from a root `.env`
Create `.env` in the repository root (gitignored) with `KEY=value` lines and run:
```powershell
.\scripts\make_env_json.ps1
```

---

## 2. Android Signing Setup (Release Builds)

Debug builds work without extra setup. For release APKs signed with your upload/release keystore:

1. Copy the template:
   ```powershell
   Copy-Item app\android\key.properties.example app\android\key.properties
   ```
2. Place your `.jks` keystore in `keys/` (gitignored) and update `app/android/key.properties` with your `storePassword`, `keyPassword`, `keyAlias`, and `storeFile`.
3. Never commit `key.properties` or `*.jks`.

---

## 3. Analyze, Test & Run

```powershell
cd app
flutter pub get
flutter analyze --no-fatal-infos
flutter test --reporter expanded
flutter run --dart-define-from-file=env.json
```

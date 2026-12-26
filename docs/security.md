# Security Architecture & Hardening

Iky follows defense-in-depth across repository hygiene, Android build hardening, on-device encrypted storage, and optional server-side vendor key isolation.

---

## 1. Repository & Secret Protection
- **Pre-Commit Guard**: Run `.\scripts\install-hooks.ps1` to install `scripts/hooks/pre-commit`. It blocks `.env`, `env.json`, `key.properties`, `*.jks`, `*.apk`, `*.db`, `credentials.json`, and inline key patterns (`AIza...`, `sk_...`, `github_pat_`, `ghp_`, `GOCSPX-`, and PEM private key headers).
- **Continuous Integration**: `.github/workflows/ci.yml` runs `gitleaks` against full commit history on every `push` and `pull_request` to `main`, alongside `flutter analyze` and `flutter test`.
- **Signing Secrets**: Release keystore credentials live strictly in gitignored `app/android/key.properties` (never hardcoded in Gradle files).

---

## 2. Android Manifest & Network Security
- **Zero Cloud/ADB Backups**: `android:allowBackup="false"` paired with `data_extraction_rules.xml` and `backup_rules.xml` excludes all databases, files, and SharedPreferences.
- **Strict HTTPS Transport**: `android:usesCleartextTraffic="false"` paired with `network_security_config.xml` restricts network calls to TLS with system trusted CAs only (user-installed CAs are not trusted).
- **Minimal Exported Surface**: Only `.MainActivity` (`LAUNCHER`) is exported by the app; alarm and notification receivers are explicitly `android:exported="false"`. Release APKs have `android:debuggable` absent (`adb run-as` disabled) and no `WebView`.

---

## 3. Data at Rest, Privacy & App Lock
- **Keystore & SQLCipher**:
  - User OAuth tokens, Gmail App Passwords, iCal URLs, and a 32-byte random SQLite encryption key live inside Android Keystore (`flutter_secure_storage` with `EncryptedSharedPreferences`).
  - The SQLite database (`iky_bot_encrypted.db`) is encrypted via **SQLCipher** (`sqflite_sqlcipher`). Existing unencrypted databases migrate seamlessly and are deleted.
  - Email message bodies, senders, and subjects are never persisted to the database (only deduplication message IDs are stored transiently).
- **Redacting Release Logging**: `SafeLogger` is disabled by default in release builds and redacts keys, tokens, emails, passwords, and active usernames in both logs and the hidden 7-tap Diagnostic Log (**Clear log** resets logs anytime).
- **App Lock & Recent-Apps Privacy**: When enabled, App Lock prompts for biometrics/PIN on launch and automatically locks after **30 seconds** in background. Enabling App Lock (or the standalone **"Hide content in recent apps"** toggle) applies Android `WindowManager.LayoutParams.FLAG_SECURE` and overlays a lifecycle privacy cover.
- **Delete All My Data**: **Settings → Privacy → Delete all my data** cancels all alarms/WorkManager jobs/notifications, deletes cached TTS MP3s (`tts_cache/`), signs out Google, clears Android Keystore, deletes encrypted SQLite DBs, clears SharedPreferences/logs, and resets cleanly to Onboarding.

---

## 4. Public BYOK Builds vs. Optional Proxy Mode
- **Public BYOK Builds (default)**: Public release APKs contain **zero** Gemini, ElevenLabs, OAuth, or Telegram keys (only the optional non-secret `FEEDBACK_ENDPOINT`). Users verify their own keys inside onboarding; requests include `X-Android-Package: <package>` and `X-Android-Cert: <release-sha1-uppercase-no-colons>` headers so keys can be restricted to Android apps in Google Cloud Console.
- **Personal `-Dev` Builds (local only)**: Built into gitignored `dist-dev/` and never uploaded or shared.
- **Proxy Mode (`PROXY_URL` + `PROXY_APP_TOKEN` set)**: Optional Cloudflare Worker (`proxy/`) for custom deployments that hold vendor keys server-side; see [Proxy Setup](proxy-setup.md).

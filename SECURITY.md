# Security Policy

## Supported Versions

| Version | Supported |
| :--- | :---: |
| `2.2.x` (`app/`) | ✅ |
| `2.1.x` | Security fixes only |
| `2.0.x` and older *(including removed `1.x` backend)* | ❌ *(upgrade to latest)* |

---

## Security Model Summary

- **Zero Bundled Vendor Keys**: Public release APKs contain **no** Gemini, ElevenLabs, OAuth, or Telegram secrets. Users bring their own keys, stored inside Android Keystore (`flutter_secure_storage` with `EncryptedSharedPreferences`).
- **Encrypted Database at Rest**: All local chats, to-dos, reminders, routines, and memories are stored in an AES-256 **SQLCipher** database (`iky_bot_encrypted.db`) unlocked by a 32-byte random key stored in Android Keystore.
- **Transport Hardening**: `usesCleartextTraffic="false"` paired with `network_security_config.xml` enforces HTTPS with system trusted CAs only (user CAs are rejected).
- **Backup Isolation**: `android:allowBackup="false"` plus `data_extraction_rules.xml` and `backup_rules.xml` prevent cloud and ADB backups of app data.
- **Minimal Attack Surface**: Only `.MainActivity` is exported; alarm and playback receivers are `android:exported="false"`. Release builds omit `android:debuggable` and contain no `WebView`.
- **Feedback Inbox Isolation (`feedback-worker/`)**: Public APK builds embed only the non-secret `FEEDBACK_ENDPOINT` URL. `ADMIN_TOKEN` and optional Telegram credentials live exclusively as Cloudflare Worker secrets and are scanned out of APKs by `scripts/release.ps1`.
- **Optional Proxy Mode (`proxy/`)**: Operators building custom distributions can hold vendor API keys server-side inside a Cloudflare Worker so keys never enter devices.

For deeper technical details, see [docs/security.md](docs/security.md) and [docs/privacy.md](docs/privacy.md).

---

## Reporting a Vulnerability

If you discover a security vulnerability, privacy leak, or credential exposure:

1. **Do not** open a public issue containing keys, tokens, stack traces with secrets, or exploit payloads.
2. Open a private advisory under **Security → Advisories → New draft security advisory** on GitHub.
3. Include the affected component (`app/`, `feedback-worker/`, `proxy/`, or `scripts/`), app version/build, and minimal reproduction steps.

Expect an initial acknowledgement within **72 hours**, followed by severity triage and remediation guidance.

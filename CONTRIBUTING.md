# Contributing to Iky

Thank you for helping make **Iky** calmer, safer, and more capable!

## Guiding Principles

1. **Privacy first**: Never add analytics, ad SDKs, hidden telemetry, or mandatory remote servers.
2. **Bring your own keys**: Never commit, log, or embed API keys, tokens, keystores, `.env`, or `env.json` files.
3. **Calm UX**: Prefer clarity, restraint, and accessibility (WCAG AA contrast, 48 dp touch targets, `1.0x`–`1.3x` font scaling) over visual clutter.
4. **Truthful actions**: Assistant writes must verify against storage before reporting success; destructive or external actions must ask for confirmation.

---

## Local Setup

1. Install **Flutter 3.x**, **Android SDK (API 24+)**, and **JDK 17+**.
2. Install the repository's pre-commit secret guard:
   ```powershell
   .\scripts\install-hooks.ps1
   ```
3. Run checks before making changes:
   ```powershell
   cd app
   flutter pub get
   flutter analyze --no-fatal-infos
   flutter test
   ```
   See [docs/setup.md](docs/setup.md) for full instructions.

---

## Pull Request Checklist

- [ ] Keep changes focused and minimal — avoid unrelated formatting churn.
- [ ] Use [Conventional Commits](https://www.conventionalcommits.org/) (`feat:`, `fix:`, `docs:`, `refactor:`, `chore:`, `test:`).
- [ ] Update tests for behavior changes (`app/test/` and/or `feedback-worker/test/worker.test.mjs`).
- [ ] Ensure `flutter analyze --no-fatal-infos` shows **0 errors** and `flutter test` passes offline without `env.json`.
- [ ] Verify no secrets, APKs, databases, screenshots with personal data, or local paths are staged.
- [ ] Keep the `arm64-v8a` public APK size budget under **32 MB**.
- [ ] Update `CHANGELOG.md` and relevant `docs/` if user-facing behavior changes.

---

## Reporting Bugs or Suggesting Features

- Use the GitHub issue templates under `.github/ISSUE_TEMPLATE/` for bugs and feature ideas.
- For security issues or exposed secrets, follow [SECURITY.md](SECURITY.md) privately instead of opening a public issue.

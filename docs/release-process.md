# Release Process

Iky uses semantic versioning (`X.Y.Z`) paired with an integer Android `versionCode` (`X*100 + Y*10 + Z`, e.g., `2.0.4+204`). Releases are distributed via **GitHub Releases** as signed `arm64-v8a` APKs.

---

## 1. Automated Build, Test & Package

Run `scripts/release.ps1` from the repository root:

```powershell
# Builds, tests, updates pubspec + CHANGELOG, commits, tags, and skips gh upload
.\scripts\release.ps1 -Version 2.0.4 -Notes "Summary of changes" -SkipUpload
```

What the script performs:
1. Bumps `version:` in `app/pubspec.yaml`.
2. Ensures `CHANGELOG.md` has a heading for the target version.
3. Generates `app/env.json` from local `.env` (or falls back to `app/env.example.json` if `.env` is absent).
4. Runs `flutter pub get`, `flutter analyze --no-fatal-infos`, and `flutter test --reporter expanded`.
5. Builds obfuscated split-per-ABI release APKs and copies the signed `arm64-v8a` (< 30 MB budget) and `armeabi-v7a` builds to `IkyBot-<version>-arm64-v8a.apk` and `IkyBot-<version>-armeabi-v7a.apk` in the repo root, plus `SHA256SUMS.txt` with their **SHA-256** checksums.
6. Commits `app/pubspec.yaml` + `CHANGELOG.md`, tags `v<version>`, pushes `HEAD` and the tag (`-SkipCommit` / `-SkipPush` / `-DryRun` available).
7. Optionally uploads all 3 release assets (`arm64-v8a` APK, `armeabi-v7a` APK, and `SHA256SUMS.txt`) with notes extracted from `CHANGELOG.md` via `gh release create` if GitHub CLI is installed and `-SkipUpload` is not passed.

---

## 2. Manual Upload on GitHub Website (No Tokens Needed)

1. Open [bhargavakrishna2607/Iky-Bot on GitHub](https://github.com/bhargavakrishna2607/Iky-Bot/releases) and click **Draft a new release**.
2. Choose or create a tag matching `v<version>` on `main` (for example `v2.0.9`).
3. Under **Choose a tag**, select the pushed tag (e.g., `v2.0.7`) or create it on `main`.
4. Set **Release title** (e.g., `Iky v2.0.7`) and paste the matching section from `CHANGELOG.md` (do not use GitHub's "Generate release notes" Full Changelog link).
5. Drag and drop `IkyBot-<version>-arm64-v8a.apk`, `IkyBot-<version>-armeabi-v7a.apk`, and `SHA256SUMS.txt` into the **Attach binaries** dropzone.
6. Click **Publish release**.

Once published, tapping **Settings → Updates & About → Check for updates** inside the app detects the latest release automatically, downloads the matching ABI APK, verifies `SHA256SUMS.txt`, and launches the Android installer.

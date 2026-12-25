param(
    [Parameter(Mandatory = $true)]
    [string]$Version,
    [int]$BuildNumber = 0,
    [string]$Notes = "",
    [switch]$Dev,
    [switch]$DryRun,
    [switch]$SkipChecks,
    [switch]$SkipCommit,
    [switch]$SkipPush,
    [switch]$SkipUpload,
    [switch]$AllowEmptyFeedbackEndpoint,
    [string]$OutputDir = ""
)

$ErrorActionPreference = "Stop"

$RootDir = Split-Path -Parent $PSScriptRoot
$AppDir = Join-Path $RootDir "app"
$PubspecPath = Join-Path $AppDir "pubspec.yaml"
$ChangelogPath = Join-Path $RootDir "CHANGELOG.md"
$MakeEnvScript = Join-Path $PSScriptRoot "make_env_json.ps1"

# 1. Normalize semantic version (e.g. 2.0.4 or v2.0.4) and preserve higher build number if already bumped
$CleanVer = $Version.Trim().TrimStart("v", "V")
$Parts = $CleanVer.Split(".")
if ($Parts.Length -lt 3) {
    throw "Version must be semantic X.Y.Z (e.g. 2.0.4)"
}
$PubspecContent = Get-Content -Path $PubspecPath -Raw -Encoding UTF8
$ComputedBuild = ([int]$Parts[0] * 100) + ([int]$Parts[1] * 10) + [int]$Parts[2]
if ($BuildNumber -le 0) {
    if ($PubspecContent -match "(?m)^version:\s*$([regex]::Escape($CleanVer))\+(\d+)\s*$") {
        $ExistingBuild = [int]$Matches[1]
        $BuildNumber = [Math]::Max($ComputedBuild, $ExistingBuild)
    } else {
        $BuildNumber = $ComputedBuild
    }
}
$FullPubspecVersion = "${CleanVer}+${BuildNumber}"
$TagName = "v$CleanVer"
$Today = (Get-Date).ToString("yyyy-MM-dd")
$ModeLabel = if ($Dev) { "DEV (personal key defines)" } else { "PUBLIC (zero keys)" }

Write-Host "==> Preparing Iky release $TagName ($FullPubspecVersion) [$ModeLabel]"
if ($Dev) {
    Write-Host "================================================================" -ForegroundColor Red
    Write-Host "  DEV BUILD CONTAINS KEYS - NEVER SHARE                         " -ForegroundColor Red
    Write-Host "================================================================" -ForegroundColor Red
}

# 2. Update version in app/pubspec.yaml
$UpdatedPubspec = $PubspecContent -replace "(?m)^version:\s*.*$", "version: $FullPubspecVersion"
if (-not $DryRun) {
    [System.IO.File]::WriteAllText($PubspecPath, $UpdatedPubspec, (New-Object System.Text.UTF8Encoding($false)))
}

# 3. Ensure CHANGELOG.md has an entry for this version
if ((Test-Path $ChangelogPath) -and (-not $DryRun)) {
    $ChContent = Get-Content -Path $ChangelogPath -Raw -Encoding UTF8
    if ($ChContent -notmatch [regex]::Escape("## [$CleanVer]")) {
        $NoteLine = if ([string]::IsNullOrWhiteSpace($Notes)) { "- Release $CleanVer." } else { "- $Notes" }
        $Entry = "## [$CleanVer] - $Today`n`n$NoteLine`n"
        if ($ChContent -match "## \[Unreleased\]") {
            $ChContent = $ChContent -replace "(?m)(## \[Unreleased\]\r?\n(?:\s*\r?\n)?)", "`$1$Entry`n"
        } else {
            $ChContent = $ChContent.TrimEnd() + "`n`n$Entry"
        }
        [System.IO.File]::WriteAllText($ChangelogPath, $ChContent, (New-Object System.Text.UTF8Encoding($false)))
    }
}

# 4. Build configuration:
#    - PUBLIC mode passes ONLY non-secret FEEDBACK_ENDPOINT (never vendor keys or --dart-define-from-file).
#    - -Dev reads local gitignored keys via env.json.
$DartDefineArgs = @()
$PublicFeedbackEndpoint = ""
$AppEnvJson = Join-Path $AppDir "env.json"
if ($Dev) {
    $RootEnv = Join-Path $RootDir ".env"
    $AppEnv = Join-Path $AppDir ".env"
    $needGenerate = $true
    if (Test-Path $AppEnvJson) {
        try {
            $parsed = Get-Content -Path $AppEnvJson -Raw -Encoding UTF8 | ConvertFrom-Json
            if (-not [string]::IsNullOrWhiteSpace($parsed.GEMINI_API_KEY) -and
                -not [string]::IsNullOrWhiteSpace($parsed.ELEVENLABS_API_KEY)) {
                $needGenerate = $false
            }
        } catch {
            $needGenerate = $true
        }
    }
    if ($needGenerate -and ((Test-Path $RootEnv) -or (Test-Path $AppEnv))) {
        & $MakeEnvScript
    }
    if (-not (Test-Path $AppEnvJson)) {
        throw "DEV build requires gitignored app\env.json (or .env) with GEMINI_API_KEY and ELEVENLABS_API_KEY."
    }
    $devEnvObj = Get-Content -Path $AppEnvJson -Raw -Encoding UTF8 | ConvertFrom-Json
    if ([string]::IsNullOrWhiteSpace($devEnvObj.GEMINI_API_KEY) -or
        [string]::IsNullOrWhiteSpace($devEnvObj.ELEVENLABS_API_KEY)) {
        throw "DEV build requires non-empty GEMINI_API_KEY and ELEVENLABS_API_KEY in local gitignored env files."
    }
    $DartDefineArgs += "--dart-define-from-file=env.json"
} else {
    if (Test-Path $AppEnvJson) {
        try {
            $pubEnvObj = Get-Content -Path $AppEnvJson -Raw -Encoding UTF8 | ConvertFrom-Json
            $rawEp = if ($null -ne $pubEnvObj.FEEDBACK_ENDPOINT) { $pubEnvObj.FEEDBACK_ENDPOINT.ToString().Trim() } else { "" }
            if (-not [string]::IsNullOrWhiteSpace($rawEp)) {
                if (-not $rawEp.StartsWith("https://")) {
                    throw "FEEDBACK_ENDPOINT must start with https:// for PUBLIC builds."
                }
                if ($rawEp -match 'AIza[0-9A-Za-z_-]{20,}|AQ\.[0-9A-Za-z_-]{20,}|sk_[0-9A-Za-z]{20,}|(github_pat_|ghp_)[0-9A-Za-z_]{10,}|\d{8,11}:[A-Za-z0-9_-]{35}') {
                    throw "FEEDBACK_ENDPOINT failed secret pattern safety check."
                }
                $PublicFeedbackEndpoint = $rawEp
                $DartDefineArgs += "--dart-define=FEEDBACK_ENDPOINT=$PublicFeedbackEndpoint"
                Write-Host "==> PUBLIC build includes non-secret FEEDBACK_ENDPOINT (zero vendor keys)." -ForegroundColor Cyan
            }
        } catch {
            if ($_.Exception.Message -match '^FEEDBACK_ENDPOINT ') { throw }
        }
    }
    if ([string]::IsNullOrWhiteSpace($PublicFeedbackEndpoint) -and (-not $AllowEmptyFeedbackEndpoint)) {
        throw "PUBLIC build requires non-empty FEEDBACK_ENDPOINT in app\env.json (deploy feedback-worker first, or pass -AllowEmptyFeedbackEndpoint only for local testing)."
    }
}

# 5. Run static analysis, unit/widget tests, and signed release build
Push-Location $AppDir
try {
    if (-not $SkipChecks) {
        flutter pub get
        if ($LASTEXITCODE -ne 0) { throw "flutter pub get failed" }

        flutter analyze --no-fatal-infos
        if ($LASTEXITCODE -ne 0) { throw "flutter analyze failed" }

        flutter test --reporter expanded
        if ($LASTEXITCODE -ne 0) { throw "flutter test failed" }
    }

    if ($Dev) {
        # Dev mode: single arm64 release APK (no split-per-abi, no x86/armv7, no obfuscate, no APK scan)
        $env:IKY_ARM64_ONLY = "1"
        try {
            flutter build apk --release --target-platform android-arm64 @DartDefineArgs
            if ($LASTEXITCODE -ne 0) { throw "flutter build apk failed" }
        } finally {
            Remove-Item Env:IKY_ARM64_ONLY -ErrorAction SilentlyContinue
        }
    } else {
        flutter build apk --release --split-per-abi --obfuscate --split-debug-info=build/app/outputs/symbols @DartDefineArgs
        if ($LASTEXITCODE -ne 0) { throw "flutter build apk failed" }
    }
} finally {
    Pop-Location
}

if ($Dev) {
    $DevBuilt = Join-Path $AppDir "build\app\outputs\flutter-apk\app-release.apk"
    if (-not (Test-Path $DevBuilt)) {
        throw "Expected arm64 release APK not found at $DevBuilt"
    }
    $DevBytes = (Get-Item $DevBuilt).Length
    if ($DevBytes -gt 33554432) {
        throw "Dev arm64 APK exceeds 32 MB budget ($DevBytes bytes)"
    }
    $DevDir = Join-Path $RootDir "dist-dev"
    New-Item -ItemType Directory -Path $DevDir -Force | Out-Null
    $DevArm64 = Join-Path $DevDir "IkyBot-dev-$CleanVer-arm64-v8a.apk"
    Copy-Item -Path $DevBuilt -Destination $DevArm64 -Force
    $DevMb = [Math]::Round($DevBytes / 1MB, 2)
    Write-Host "==> Built DEV APK: $DevArm64 (${DevMb} MB)"
    Write-Host "DEV BUILD CONTAINS KEYS - NEVER SHARE" -ForegroundColor Red
    Write-Host "==> Refusing commit, tag, push, and GitHub upload in -Dev mode."
    exit 0
}

$Arm64Built = Join-Path $AppDir "build\app\outputs\flutter-apk\app-arm64-v8a-release.apk"
$Armv7Built = Join-Path $AppDir "build\app\outputs\flutter-apk\app-armeabi-v7a-release.apk"
if (-not (Test-Path $Arm64Built) -or -not (Test-Path $Armv7Built)) {
    throw "Expected split-ABI release APKs not found under build\app\outputs\flutter-apk"
}

$Arm64Bytes = (Get-Item $Arm64Built).Length
if ($Arm64Bytes -gt 33554432) {
    throw "arm64-v8a APK exceeds 32 MB budget ($Arm64Bytes bytes)"
}

# 6. Write public release artifacts & SHA256SUMS.txt
$ArtifactDir = if ([string]::IsNullOrWhiteSpace($OutputDir)) { $RootDir } else { $OutputDir }
if (-not (Test-Path $ArtifactDir)) {
    New-Item -ItemType Directory -Path $ArtifactDir -Force | Out-Null
}
if ([string]::IsNullOrWhiteSpace($OutputDir)) {
    Get-ChildItem -Path $ArtifactDir -Filter "IkyBot-*.apk" | Remove-Item -Force
}
$Arm64Name = "IkyBot-$CleanVer-arm64-v8a.apk"
$Armv7Name = "IkyBot-$CleanVer-armeabi-v7a.apk"
$Arm64Out = Join-Path $ArtifactDir $Arm64Name
$Armv7Out = Join-Path $ArtifactDir $Armv7Name
$SumsOut = Join-Path $ArtifactDir "SHA256SUMS.txt"
$LatestJsonOut = Join-Path $ArtifactDir "latest.json"

Copy-Item -Path $Arm64Built -Destination $Arm64Out -Force
Copy-Item -Path $Armv7Built -Destination $Armv7Out -Force

# 7. Unzip and scan EVERY public APK binary & entry for secrets, emails, or personal data
Add-Type -AssemblyName System.IO.Compression.FileSystem
function Test-PublicApkClean {
    param(
        [string]$ApkPath,
        [string]$ExpectedFeedbackEndpoint = ""
    )
    $apkFile = Split-Path -Leaf $ApkPath
    $hits = New-Object System.Collections.Generic.List[string]
    $placeholders = @("you@gmail.com", "your.email@gmail.com", "example@gmail.com")
    $allowedFeedbackEmail = ""
    $adminTokenPath = Join-Path $RootDir ".secrets\feedback_admin_token"
    $forbiddenAdminToken = ""
    if (Test-Path $adminTokenPath) {
        try {
            $forbiddenAdminToken = (Get-Content -Path $adminTokenPath -Raw -Encoding UTF8).Trim()
        } catch {}
    }
    $appEnvPath = Join-Path $AppDir "env.json"
    if (Test-Path $appEnvPath) {
        try {
            $envObj = Get-Content -Path $appEnvPath -Raw -Encoding UTF8 | ConvertFrom-Json
            if (-not [string]::IsNullOrWhiteSpace($envObj.FEEDBACK_EMAIL)) {
                $allowedFeedbackEmail = $envObj.FEEDBACK_EMAIL.Trim().ToLowerInvariant()
            }
        } catch {}
    }
    $rxAiza = [regex]'AIza[0-9A-Za-z_-]{30,}'
    $rxAq = [regex]'AQ\.[0-9A-Za-z_-]{30,}'
    $rxSk = [regex]'sk_[0-9A-Za-z]{24,}'
    $rxGh = [regex]'(github_pat_[0-9A-Za-z_]{10,}|ghp_[0-9A-Za-z]{20,})'
    $rxTg = [regex]'\b\d{8,11}:[A-Za-z0-9_-]{35}\b'
    $rxPriv = [regex]'-----BEGIN[^-]*PRIVATE KEY-----'
    $rxGmail = [regex]'(?i)[A-Za-z0-9._%+-]+@gmail\.com'
    $localUser = ($env:USERNAME -replace '[^A-Za-z0-9]', '')
    $rxName = if ($localUser.Length -ge 4) { [regex]("(?i)" + [regex]::Escape($localUser)) } else { $null }
    $foundExpectedEndpoint = $false

    $zip = [System.IO.Compression.ZipFile]::OpenRead($ApkPath)
    try {
        foreach ($entry in $zip.Entries) {
            if ($entry.FullName -match '^META-INF/.*\.(RSA|DSA|EC)$') { continue }
            $ms = New-Object System.IO.MemoryStream
            $stream = $entry.Open()
            try { $stream.CopyTo($ms) } finally { $stream.Dispose() }
            $rawBytes = $ms.ToArray()
            $ms.Dispose()
            $text = [System.Text.Encoding]::UTF8.GetString($rawBytes)

            if ($ExpectedFeedbackEndpoint -ne "" -and $entry.FullName -match '^lib/.+/libapp\.so$') {
                $ascii = [System.Text.Encoding]::ASCII.GetString($rawBytes)
                $utf16 = [System.Text.Encoding]::Unicode.GetString($rawBytes)
                if ($ascii.Contains($ExpectedFeedbackEndpoint) -or $utf16.Contains($ExpectedFeedbackEndpoint)) {
                    $foundExpectedEndpoint = $true
                }
            }

            if ($rxAiza.IsMatch($text)) { $hits.Add("$($entry.FullName): AIza key pattern") }
            if ($rxAq.IsMatch($text)) { $hits.Add("$($entry.FullName): AQ. key pattern") }
            foreach ($m in $rxSk.Matches($text)) {
                if ($m.Value -ne "sk_LocalInvocationIndex") {
                    $hits.Add("$($entry.FullName): sk_ key pattern")
                }
            }
            if ($rxGh.IsMatch($text)) { $hits.Add("$($entry.FullName): GitHub token pattern") }
            if ($rxTg.IsMatch($text)) { $hits.Add("$($entry.FullName): Telegram bot token pattern") }
            if ($rxPriv.IsMatch($text)) { $hits.Add("$($entry.FullName): PEM private key header") }
            if ($forbiddenAdminToken.Length -ge 16 -and $text.Contains($forbiddenAdminToken)) {
                $hits.Add("$($entry.FullName): feedback ADMIN_TOKEN leak")
            }
            foreach ($m in $rxGmail.Matches($text)) {
                $valLower = $m.Value.ToLowerInvariant()
                if (($placeholders -notcontains $valLower) -and ($valLower -ne $allowedFeedbackEmail)) {
                    $hits.Add("$($entry.FullName): non-placeholder gmail address")
                }
            }
            $scrubbed = ($text -replace '(?i)com[./][a-z0-9_]+[./]iky', '') -replace '(?i)bhargavakrishna2607/Iky-Bot', ''
            if ($allowedFeedbackEmail -ne "") {
                $scrubbed = $scrubbed -replace [regex]::Escape($allowedFeedbackEmail), ''
            }
            if ($null -ne $rxName -and $rxName.IsMatch($scrubbed)) {
                $hits.Add("$($entry.FullName): local username pattern outside package id")
            }
        }
    } finally {
        $zip.Dispose()
    }

    if ($hits.Count -gt 0) {
        $detail = ($hits | Select-Object -Unique) -join "; "
        throw "PUBLIC APK SECURITY SCAN FAILED for ${apkFile}: $detail"
    }
    if ($ExpectedFeedbackEndpoint -ne "" -and (-not $foundExpectedEndpoint)) {
        throw "PUBLIC APK ENDPOINT CHECK FAILED for ${apkFile}: configured FEEDBACK_ENDPOINT not detected in libapp.so"
    }
    $mb = [Math]::Round(((Get-Item $ApkPath).Length) / 1MB, 2)
    $epNote = if ($ExpectedFeedbackEndpoint -ne "") { "; FEEDBACK_ENDPOINT verified" } else { "" }
    Write-Host "==> APK scan PASSED ($apkFile, ${mb} MB): 0 secret/PII hits$epNote" -ForegroundColor Green
}

Test-PublicApkClean -ApkPath $Arm64Out -ExpectedFeedbackEndpoint $PublicFeedbackEndpoint
Test-PublicApkClean -ApkPath $Armv7Out -ExpectedFeedbackEndpoint $PublicFeedbackEndpoint

$ShaArm64 = (Get-FileHash -Path $Arm64Out -Algorithm SHA256).Hash.ToLowerInvariant()
$ShaArmv7 = (Get-FileHash -Path $Armv7Out -Algorithm SHA256).Hash.ToLowerInvariant()
$SumsContent = "$ShaArm64  $Arm64Name`n$ShaArmv7  $Armv7Name`n"
[System.IO.File]::WriteAllText($SumsOut, $SumsContent, (New-Object System.Text.UTF8Encoding($false)))

# Generate latest.json manifest for API-free update checks
$WhatsNewPath = Join-Path $AppDir "assets\whats_new.json"
$NotesBullets = @()
if (Test-Path $WhatsNewPath) {
    $WnObj = Get-Content -Path $WhatsNewPath -Raw -Encoding UTF8 | ConvertFrom-Json
    foreach ($h in $WnObj.highlights) {
        if ($h.title) {
            $NotesBullets += "- $($h.title): $($h.description)"
        }
    }
}
$LatestNotes = if ($NotesBullets.Count -gt 0) { $NotesBullets -join "`n" } else { "Bug fixes and improvements." }
$LatestObj = [ordered]@{
    versionName = $CleanVer
    build = $BuildNumber
    notes = $LatestNotes
    apks = [ordered]@{
        "arm64-v8a" = [ordered]@{
            name = $Arm64Name
            sha256 = $ShaArm64
        }
        "armeabi-v7a" = [ordered]@{
            name = $Armv7Name
            sha256 = $ShaArmv7
        }
    }
}
$LatestJsonContent = $LatestObj | ConvertTo-Json -Depth 5
[System.IO.File]::WriteAllText($LatestJsonOut, $LatestJsonContent + "`n", (New-Object System.Text.UTF8Encoding($false)))
if (-not (Test-Path $LatestJsonOut) -or ((Get-Item $LatestJsonOut).Length -lt 20)) {
    throw "latest.json verification failed: file missing or empty at $LatestJsonOut"
}

$Arm64Mb = [Math]::Round(((Get-Item $Arm64Out).Length) / 1MB, 2)
$Armv7Mb = [Math]::Round(((Get-Item $Armv7Out).Length) / 1MB, 2)
Write-Host "==> Public artifacts ready:"
Write-Host "    $Arm64Name (${Arm64Mb} MB) SHA-256: $ShaArm64"
Write-Host "    $Armv7Name (${Armv7Mb} MB) SHA-256: $ShaArmv7"
Write-Host "    SHA256SUMS.txt & latest.json written cleanly."

if ($DryRun) {
    Write-Host "==> DryRun enabled: skipping git commit, tag, push, and optional upload"
    exit 0
}

# 8. Commit version/changelog changes, tag, and push (never force-push)
if (-not $SkipCommit) {
    $Changed = git status --porcelain -- app/pubspec.yaml CHANGELOG.md
    if ($Changed) {
        git add app/pubspec.yaml CHANGELOG.md
        git commit -m "chore(release): prepare $TagName"
        if ($LASTEXITCODE -ne 0) { throw "git commit failed" }
    }
    $TagExists = git tag -l $TagName
    if (-not $TagExists) {
        git tag -a $TagName -m "Release $TagName"
        if ($LASTEXITCODE -ne 0) { throw "git tag failed" }
    }
    if (-not $SkipPush) {
        git push origin HEAD
        if ($LASTEXITCODE -ne 0) { throw "git push HEAD failed" }
        git push origin $TagName
        if ($LASTEXITCODE -ne 0) { throw "git push $TagName failed" }
    }
}

function Get-ChangelogReleaseNotes {
    param(
        [string]$Path,
        [string]$Version,
        [string]$FallbackNotes = ""
    )
    if (Test-Path $Path) {
        $raw = Get-Content -Path $Path -Raw -Encoding UTF8
        $escaped = [regex]::Escape($Version)
        $m = [regex]::Match($raw, "(?ms)^## \[$escaped\][^\r\n]*\r?\n(.*?)(?=^## \[|\z)")
        if ($m.Success) {
            $lines = $m.Groups[1].Value -split "`r?`n" | Where-Object {
                $_ -notmatch '(?i)full\s+changelog'
            }
            $section = ($lines -join "`n").Trim()
            if (-not [string]::IsNullOrWhiteSpace($section)) {
                return $section
            }
        }
    }
    if (-not [string]::IsNullOrWhiteSpace($FallbackNotes)) {
        return $FallbackNotes.Trim()
    }
    return "Bug fixes and improvements."
}

$SummaryNotes = Get-ChangelogReleaseNotes -Path $ChangelogPath -Version $CleanVer -FallbackNotes $Notes
$ReleaseBody = @"
$SummaryNotes

### Checksums & Downloads
- ``$Arm64Name`` (${Arm64Mb} MB, SHA-256: ``$ShaArm64``)
- ``$Armv7Name`` (${Armv7Mb} MB, SHA-256: ``$ShaArmv7``)
"@

$RepoSlug = "bhargavakrishna2607/Iky-Bot"
$ReleasesUrl = "https://github.com/$RepoSlug/releases"

# 9. Optional GitHub Release upload via gh CLI
if ($SkipUpload) {
    Write-Host "==> -SkipUpload set. Attach $Arm64Name, $Armv7Name, SHA256SUMS.txt, and latest.json manually at $ReleasesUrl"
    exit 0
}

$GhCmd = Get-Command gh -ErrorAction SilentlyContinue
if (-not $GhCmd) {
    Write-Host "==> GitHub CLI (gh) not installed — attach $Arm64Name, $Armv7Name, SHA256SUMS.txt, and latest.json manually at $ReleasesUrl"
    exit 0
}

$ReleaseUrl = gh release create $TagName "$Arm64Out" "$Armv7Out" "$SumsOut" "$LatestJsonOut" --repo $RepoSlug --title "Iky $TagName" --notes $ReleaseBody
if ($LASTEXITCODE -ne 0) { throw "gh release create failed" }
Write-Host "==> Published release: $ReleaseUrl"

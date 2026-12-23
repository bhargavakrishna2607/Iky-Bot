param(
    [string]$EnvPath = "",
    [string]$OutPath = (Join-Path (Split-Path -Parent $PSScriptRoot) "app\env.json"),
    [switch]$ProxyOnly
)

$ErrorActionPreference = "Stop"

$RootDir = Split-Path -Parent $PSScriptRoot
if ([string]::IsNullOrWhiteSpace($EnvPath)) {
    $Candidates = @(
        (Join-Path $RootDir ".env"),
        (Join-Path $RootDir "app\.env")
    )
    foreach ($c in $Candidates) {
        if (Test-Path $c) {
            $EnvPath = $c
            break
        }
    }
}

$keys = @(
    "GEMINI_API_KEY",
    "GEMINI_MODEL",
    "ELEVENLABS_API_KEY",
    "PROXY_URL",
    "PROXY_APP_TOKEN",
    "GMAIL_ADDRESS",
    "GMAIL_APP_PASSWORD",
    "CALENDAR_ICAL_URL",
    "GOOGLE_WEB_CLIENT_ID",
    "FEEDBACK_ENDPOINT",
    "FEEDBACK_EMAIL"
)

$map = @{}
foreach ($k in $keys) {
    $map[$k] = ""
}

if (-not [string]::IsNullOrWhiteSpace($EnvPath) -and (Test-Path $EnvPath)) {
    Get-Content -Path $EnvPath -Encoding UTF8 | ForEach-Object {
        $line = $_.Trim()
        if ($line -eq "" -or $line.StartsWith("#")) { return }
        $idx = $line.IndexOf("=")
        if ($idx -lt 1) { return }
        $k = $line.Substring(0, $idx).Trim()
        if ($map.ContainsKey($k)) {
            $v = $line.Substring($idx + 1).Trim()
            if (($v.StartsWith('"') -and $v.EndsWith('"')) -or ($v.StartsWith("'") -and $v.EndsWith("'"))) {
                if ($v.Length -ge 2) {
                    $v = $v.Substring(1, $v.Length - 2)
                }
            }
            $map[$k] = $v
        }
    }
}

# When proxy mode is active (PROXY_URL + PROXY_APP_TOKEN configured, or -ProxyOnly),
# strip vendor API keys so zero vendor secrets get compiled into the APK.
$hasProxy = (-not [string]::IsNullOrWhiteSpace($map["PROXY_URL"])) -and (-not [string]::IsNullOrWhiteSpace($map["PROXY_APP_TOKEN"]))
if ($ProxyOnly -or $hasProxy) {
    $map["GEMINI_API_KEY"] = ""
    $map["ELEVENLABS_API_KEY"] = ""
}

if ([string]::IsNullOrWhiteSpace($map["GEMINI_MODEL"])) {
    $map["GEMINI_MODEL"] = "gemini-3.1-flash-lite"
}

$json = $map | ConvertTo-Json -Depth 2
$outDir = Split-Path -Parent $OutPath
if (-not (Test-Path $outDir)) {
    New-Item -ItemType Directory -Path $outDir -Force | Out-Null
}
[System.IO.File]::WriteAllText($OutPath, $json + "`n", (New-Object System.Text.UTF8Encoding($false)))

$modeLabel = if ($ProxyOnly -or $hasProxy) { "proxy mode (vendor keys stripped)" } else { "direct mode" }
Write-Host "Generated $OutPath with $($map.Keys.Count) keys [$modeLabel] (values kept private)." -ForegroundColor Green

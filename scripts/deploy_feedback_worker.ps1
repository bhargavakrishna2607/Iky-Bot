param(
    [switch]$SkipSmokeTest,
    [string]$EndpointUrl = ""
)

$ErrorActionPreference = "Stop"

$RootDir = Split-Path -Parent $PSScriptRoot
$WorkerDir = Join-Path $RootDir "feedback-worker"

if (-not (Test-Path $WorkerDir)) {
    throw "feedback-worker directory not found at $WorkerDir"
}

$Wrangler = Get-Command wrangler -ErrorAction SilentlyContinue
if (-not $Wrangler) {
    throw "wrangler CLI not found. Install it first: npm install -g wrangler"
}

Write-Host "==> Deploying Iky Feedback Worker from $WorkerDir"
Push-Location $WorkerDir
try {
    wrangler whoami
    if ($LASTEXITCODE -ne 0) {
        throw "Not logged in to Cloudflare. Run: wrangler login"
    }

    Write-Host "==> Ensure secrets are configured (values are never printed):"
    Write-Host "    wrangler secret put TELEGRAM_BOT_TOKEN"
    Write-Host "    wrangler secret put TELEGRAM_CHAT_ID"

    $deployOut = wrangler deploy 2>&1 | Out-String
    Write-Host $deployOut
    if ($LASTEXITCODE -ne 0) {
        throw "wrangler deploy failed"
    }

    if ([string]::IsNullOrWhiteSpace($EndpointUrl)) {
        if ($deployOut -match '(https://[a-zA-Z0-9._-]+\.workers\.dev)') {
            $EndpointUrl = $Matches[1]
        }
    }
} finally {
    Pop-Location
}

if ([string]::IsNullOrWhiteSpace($EndpointUrl)) {
    Write-Host "==> Deploy finished. Copy the workers.dev URL into app/env.json as FEEDBACK_ENDPOINT." -ForegroundColor Yellow
    exit 0
}

Write-Host "==> Deployed Worker URL: $EndpointUrl" -ForegroundColor Green

if (-not $SkipSmokeTest) {
    Write-Host "==> Running curl smoke test against $EndpointUrl..."
    $payload = @{
        reference_id = "IKY-TEST"
        type = "bug"
        type_label = "Bug"
        message = "Smoke test from deploy_feedback_worker.ps1"
        diagnostics = @{
            app = @{ version = "2.1.2"; build = "217"; version_code = 2217 }
            device = @{
                brand = "CLI"
                model = "SmokeTest"
                android_version = "14"
                abi = "arm64-v8a"
                network_type = "wifi"
                free_storage_band = "16-64GB"
                battery_saver = $false
            }
        }
    } | ConvertTo-Json -Depth 5 -Compress

    try {
        $resp = Invoke-RestMethod -Uri $EndpointUrl -Method Post -ContentType "application/json" -Body $payload -TimeoutSec 15
        Write-Host "==> Smoke test response: $($resp | ConvertTo-Json -Compress)" -ForegroundColor Green
    } catch {
        Write-Host "==> Smoke test failed: $($_.Exception.Message)" -ForegroundColor Red
        throw
    }
}

Write-Host "==> Next step: put `"FEEDBACK_ENDPOINT`": `"$EndpointUrl`" in app/env.json (never commit secrets)."

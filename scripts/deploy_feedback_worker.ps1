param(
    [switch]$SkipSmokeTest,
    [string]$EndpointUrl = ""
)

$ErrorActionPreference = "Stop"

$RootDir = Split-Path -Parent $PSScriptRoot
$WorkerDir = Join-Path $RootDir "feedback-worker"
$LocalWrangler = Join-Path $RootDir "proxy\node_modules\.bin\wrangler.cmd"

if (-not (Test-Path $WorkerDir)) {
    throw "feedback-worker directory not found at $WorkerDir"
}

$WranglerExe = $null
$WranglerArgsPrefix = @()
$GlobalWrangler = Get-Command wrangler -ErrorAction SilentlyContinue
if ($GlobalWrangler) {
    $WranglerExe = $GlobalWrangler.Source
} elseif (Test-Path $LocalWrangler) {
    $WranglerExe = $LocalWrangler
} else {
    $NpxCmd = Get-Command npx -ErrorAction SilentlyContinue
    if ($NpxCmd) {
        $WranglerExe = $NpxCmd.Source
        $WranglerArgsPrefix = @("wrangler")
    } else {
        throw "wrangler CLI not found globally, in proxy\node_modules\.bin, or via npx. Install it first: npm install -g wrangler"
    }
}

Write-Host "==> Using Wrangler: $WranglerExe $($WranglerArgsPrefix -join ' ')"
Write-Host "==> Deploying Iky Feedback Worker from $WorkerDir"
Push-Location $WorkerDir
try {
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        & $WranglerExe @WranglerArgsPrefix whoami 2>&1 | Out-Host
        $whoamiExit = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $prevEap
    }
    if ($whoamiExit -ne 0) {
        throw "Not logged in to Cloudflare. Run: $WranglerExe $($WranglerArgsPrefix -join ' ') login"
    }

    Write-Host "==> Ensure secrets are configured (values are never printed):"
    Write-Host "    $WranglerExe $($WranglerArgsPrefix -join ' ') secret put TELEGRAM_BOT_TOKEN"
    Write-Host "    $WranglerExe $($WranglerArgsPrefix -join ' ') secret put TELEGRAM_CHAT_ID"

    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        $deployOut = (& $WranglerExe @WranglerArgsPrefix deploy 2>&1 | Out-String)
        $deployExit = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $prevEap
    }
    Write-Host $deployOut
    if ($deployExit -ne 0) {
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
    Write-Host "==> Deploy finished. Copy the workers.dev URL into gitignored .env / app/env.json as FEEDBACK_ENDPOINT." -ForegroundColor Yellow
    exit 0
}

Write-Host "==> Deployed Worker URL: $EndpointUrl" -ForegroundColor Green

if (-not $SkipSmokeTest) {
    Write-Host "==> Running synthetic smoke test (plus idempotent duplicate retry) against $EndpointUrl..."
    $refId = "IKY-TEST" + (Get-Random -Minimum 10 -Maximum 99)
    $payload = @{
        reference_id = $refId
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
        try {
            Invoke-WebRequest -Uri $EndpointUrl -Method Get -TimeoutSec 10 | Out-Null
            throw "Expected GET to return 405, got 200"
        } catch {
            if ($_.Exception.Response -and [int]$_.Exception.Response.StatusCode -eq 405) {
                Write-Host "==> GET rejection check: HTTP 405 OK" -ForegroundColor Green
            } else {
                throw
            }
        }
        try {
            Invoke-WebRequest -Uri $EndpointUrl -Method Post -ContentType "application/json" -Body "{bad" -TimeoutSec 10 | Out-Null
            throw "Expected malformed JSON to return 400, got 200"
        } catch {
            if ($_.Exception.Response -and [int]$_.Exception.Response.StatusCode -eq 400) {
                Write-Host "==> Invalid JSON rejection check: HTTP 400 OK" -ForegroundColor Green
            } else {
                throw
            }
        }
        $resp1 = Invoke-RestMethod -Uri $EndpointUrl -Method Post -ContentType "application/json" -Body $payload -TimeoutSec 15
        Write-Host "==> First POST ($refId): $($resp1 | ConvertTo-Json -Compress)" -ForegroundColor Green
        $resp2 = Invoke-RestMethod -Uri $EndpointUrl -Method Post -ContentType "application/json" -Body $payload -TimeoutSec 15
        Write-Host "==> Duplicate retry ($refId): $($resp2 | ConvertTo-Json -Compress)" -ForegroundColor Green
        if (-not $resp2.duplicate) {
            Write-Host "WARNING: Duplicate retry did not return duplicate=true!" -ForegroundColor Yellow
        }
        $conflictPayload = ($payload | ConvertFrom-Json)
        $conflictPayload.message = "Different payload for conflict check"
        $conflictBody = $conflictPayload | ConvertTo-Json -Depth 5 -Compress
        try {
            Invoke-WebRequest -Uri $EndpointUrl -Method Post -ContentType "application/json" -Body $conflictBody -TimeoutSec 15 | Out-Null
            throw "Expected conflict retry to return 409, got 200"
        } catch {
            if ($_.Exception.Response -and [int]$_.Exception.Response.StatusCode -eq 409) {
                Write-Host "==> Conflict check ($refId): HTTP 409 OK" -ForegroundColor Green
            } else {
                throw
            }
        }
    } catch {
        Write-Host "==> Smoke test failed: $($_.Exception.Message)" -ForegroundColor Red
        throw
    }
}

Write-Host "==> Next step: put `"FEEDBACK_ENDPOINT`": `"$EndpointUrl`" in gitignored .env / app/env.json (never commit secrets)."

param(
    [switch]$New,
    [string]$Since = "",
    [string]$Id = "",
    [string]$Type = "",
    [string]$Version = "",
    [switch]$Export,
    [switch]$MarkSeen,
    [string]$SetStatus = "",
    [string]$Note = "",
    [switch]$Delete,
    [string]$EndpointUrl = ""
)

$ErrorActionPreference = "Stop"

$RootDir = Split-Path -Parent $PSScriptRoot
$TokenFile = Join-Path $RootDir ".secrets\feedback_admin_token"
$EnvJsonPath = Join-Path $RootDir "app\env.json"
$InboxDir = Join-Path $RootDir "feedback-inbox"

if (-not (Test-Path $TokenFile)) {
    throw "Admin token file not found at $TokenFile (gitignored). Deploy the feedback worker first."
}
$AdminToken = (Get-Content -Path $TokenFile -Raw -Encoding UTF8).Trim()
if ([string]::IsNullOrWhiteSpace($AdminToken)) {
    throw "Admin token file is empty."
}

if ([string]::IsNullOrWhiteSpace($EndpointUrl) -and (Test-Path $EnvJsonPath)) {
    $envObj = Get-Content -Path $EnvJsonPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $EndpointUrl = [string]$envObj.FEEDBACK_ENDPOINT
}
$EndpointUrl = $EndpointUrl.Trim().TrimEnd("/")
if ([string]::IsNullOrWhiteSpace($EndpointUrl) -or -not $EndpointUrl.StartsWith("https://")) {
    throw "FEEDBACK_ENDPOINT is missing or not HTTPS. Pass -EndpointUrl or set FEEDBACK_ENDPOINT in app\env.json."
}

$Headers = @{
    "Authorization" = "Bearer $AdminToken"
    "Accept" = "application/json"
}

if (-not [string]::IsNullOrWhiteSpace($Id)) {
    $CleanId = $Id.Trim().ToUpperInvariant()
    if ($Delete) {
        $del = Invoke-RestMethod -Uri "$EndpointUrl/v1/reports/$CleanId" -Method Delete -Headers $Headers -TimeoutSec 15
        Write-Host "Deleted report $CleanId (ok=$($del.ok))" -ForegroundColor Yellow
        exit 0
    }
    if ($MarkSeen -or -not [string]::IsNullOrWhiteSpace($SetStatus) -or -not [string]::IsNullOrWhiteSpace($Note)) {
        $patchObj = @{}
        if ($MarkSeen) { $patchObj["status"] = "seen" }
        if (-not [string]::IsNullOrWhiteSpace($SetStatus)) { $patchObj["status"] = $SetStatus.Trim().ToLowerInvariant() }
        if (-not [string]::IsNullOrWhiteSpace($Note)) { $patchObj["note"] = $Note }
        $patchJson = $patchObj | ConvertTo-Json -Compress
        $updated = Invoke-RestMethod -Uri "$EndpointUrl/v1/reports/$CleanId" -Method Patch -Headers $Headers -ContentType "application/json" -Body $patchJson -TimeoutSec 15
        Write-Host "Updated $CleanId -> status=$($updated.report.status)" -ForegroundColor Green
    }

    $resp = Invoke-RestMethod -Uri "$EndpointUrl/v1/reports/$CleanId" -Method Get -Headers $Headers -TimeoutSec 15
    $r = $resp.report
    Write-Host "ID:      $($r.id)"
    Write-Host "Time:    $($r.created_at)"
    Write-Host "Status:  $($r.status)"
    Write-Host "Type:    $($r.type)"
    Write-Host "Message: $($r.message)"
    if ($r.note) { Write-Host "Note:    $($r.note)" }
    if ($r.reported_reply) { Write-Host "Reply:   $($r.reported_reply)" }
    if ($r.diagnostics) {
        Write-Host "Diagnostics:"
        Write-Host ($r.diagnostics | ConvertTo-Json -Depth 6)
    }

    if ($Export) {
        New-Item -ItemType Directory -Path $InboxDir -Force | Out-Null
        $mdPath = Join-Path $InboxDir "$CleanId.md"
        $md = @()
        $md += "# Report $($r.id)"
        $md += "- **Time:** $($r.created_at)"
        $md += "- **Status:** $($r.status)"
        $md += "- **Type:** $($r.type)"
        $md += ""
        $md += "## Message"
        $md += $r.message
        if ($r.reported_reply) {
            $md += ""
            $md += "## Reported Reply"
            $md += $r.reported_reply
        }
        if ($r.diagnostics) {
            $md += ""
            $md += "## Diagnostics Summary"
            $md += '```json'
            $md += ($r.diagnostics | ConvertTo-Json -Depth 6)
            $md += '```'
        }
        if ($r.has_screenshot) {
            $shotPath = Join-Path $InboxDir "$CleanId.jpg"
            Invoke-WebRequest -Uri "$EndpointUrl/v1/reports/$CleanId/screenshot" -Headers $Headers -OutFile $shotPath -TimeoutSec 30 | Out-Null
            $md += ""
            $md += "## Screenshot"
            $md += "![Screenshot]($CleanId.jpg)"
        }
        [System.IO.File]::WriteAllText($mdPath, ($md -join "`n") + "`n", (New-Object System.Text.UTF8Encoding($false)))
        Write-Host "Exported to $mdPath" -ForegroundColor Green
    }
    exit 0
}

$Query = @()
if ($New) { $Query += "status=new" }
if (-not [string]::IsNullOrWhiteSpace($Type)) { $Query += "type=$([System.Uri]::EscapeDataString($Type.Trim()))" }
if (-not [string]::IsNullOrWhiteSpace($Version)) { $Query += "version=$([System.Uri]::EscapeDataString($Version.Trim()))" }
if (-not [string]::IsNullOrWhiteSpace($Since)) { $Query += "since=$([System.Uri]::EscapeDataString($Since.Trim()))" }
$Qs = if ($Query.Count -gt 0) { "?" + ($Query -join "&") } else { "" }

$list = Invoke-RestMethod -Uri "$EndpointUrl/v1/reports$Qs" -Method Get -Headers $Headers -TimeoutSec 20
$reports = @($list.reports)
if ($reports.Count -eq 0) {
    Write-Host "No feedback reports found." -ForegroundColor Gray
    exit 0
}

$reports | Select-Object id, created_at, type, version, device, status, has_screenshot, short_message | Format-Table -AutoSize

if ($Export) {
    New-Item -ItemType Directory -Path $InboxDir -Force | Out-Null
    $summaryPath = Join-Path $InboxDir "summary-$(Get-Date -Format 'yyyyMMdd-HHmmss').md"
    $lines = @("# Iky Feedback Export", "", "Count: $($reports.Count)", "")
    foreach ($item in $reports) {
        $full = (Invoke-RestMethod -Uri "$EndpointUrl/v1/reports/$($item.id)" -Method Get -Headers $Headers -TimeoutSec 15).report
        $lines += "## $($full.id) ($($full.type) · $($full.status))"
        $lines += "- **Time:** $($full.created_at)"
        $lines += "- **Version:** $($item.version)"
        $lines += "- **Device:** $($item.device)"
        $lines += ""
        $lines += $full.message
        if ($full.diagnostics) {
            $d = $full.diagnostics
            $lines += ""
            $lines += '```json'
            $lines += ($d | ConvertTo-Json -Depth 5)
            $lines += '```'
        }
        if ($full.has_screenshot) {
            $shotFile = "$($full.id).jpg"
            Invoke-WebRequest -Uri "$EndpointUrl/v1/reports/$($full.id)/screenshot" -Headers $Headers -OutFile (Join-Path $InboxDir $shotFile) -TimeoutSec 30 | Out-Null
            $lines += ""
            $lines += "![Screenshot]($shotFile)"
        }
        $lines += ""
        if ($MarkSeen -and $full.status -eq "new") {
            $patchBody = '{"status":"seen"}'
            Invoke-RestMethod -Uri "$EndpointUrl/v1/reports/$($full.id)" -Method Patch -Headers $Headers -ContentType "application/json" -Body $patchBody -TimeoutSec 15 | Out-Null
        }
    }
    [System.IO.File]::WriteAllText($summaryPath, ($lines -join "`n") + "`n", (New-Object System.Text.UTF8Encoding($false)))
    Write-Host "Exported $($reports.Count) report(s) to $summaryPath" -ForegroundColor Green
} elseif ($MarkSeen) {
    foreach ($item in $reports) {
        if ($item.status -eq "new") {
            $patchBody = '{"status":"seen"}'
            Invoke-RestMethod -Uri "$EndpointUrl/v1/reports/$($item.id)" -Method Patch -Headers $Headers -ContentType "application/json" -Body $patchBody -TimeoutSec 15 | Out-Null
        }
    }
    Write-Host "Marked matching new reports as seen." -ForegroundColor Green
}

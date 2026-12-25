param(
    [Parameter(Mandatory = $true)]
    [ValidateSet("orb-i", "wave-i", "halo-i")]
    [string]$Concept
)

$ErrorActionPreference = "Stop"
$Script = Join-Path $PSScriptRoot "generate_logo_assets.py"
python $Script --concept $Concept
if ($LASTEXITCODE -ne 0) {
    throw "Logo switch failed for concept '$Concept'"
}
Write-Host "Switched Iky Android & README logo assets to '$Concept'." -ForegroundColor Green

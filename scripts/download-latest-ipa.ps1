<#
.SYNOPSIS
  Download the latest TVBrowserPro.ipa from public GitHub Releases (hongson117/TVBrowserPro) for sideloading.

.EXAMPLE
  .\scripts\download-latest-ipa.ps1
#>

param(
    [string]$Repo = "hongson117/TVBrowserPro",
    [string]$OutDir = ".\build",
    [string]$OneDriveAppleTVDir = "$env:OneDrive\Apple tv"
)

$api = "https://api.github.com/repos/$Repo/releases/latest"
Write-Host "==> Checking latest release at $api" -ForegroundColor Cyan
$rel = Invoke-RestMethod -Uri $api -Headers @{ "Accept" = "application/vnd.github+json"; "User-Agent" = "TVBrowserPro-Updater" }

$ipaAsset = $rel.assets | Where-Object { $_.name -like "*.ipa" } | Select-Object -First 1
if (-not $ipaAsset) {
    Write-Error "No .ipa asset found in release $($rel.tag_name)"
    exit 1
}

New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$dest = Join-Path $OutDir $ipaAsset.name
Write-Host "==> Downloading $($rel.tag_name): $($ipaAsset.name) ($([math]::Round($ipaAsset.size / 1MB, 2)) MB)..." -ForegroundColor Green
Invoke-WebRequest -Uri $ipaAsset.browser_download_url -OutFile $dest
Write-Host "==> Saved to: $dest" -ForegroundColor Green

if ($OneDriveAppleTVDir -and (Test-Path $OneDriveAppleTVDir)) {
    $odDest = Join-Path $OneDriveAppleTVDir $ipaAsset.name
    Copy-Item -Path $dest -Destination $odDest -Force
    Write-Host "==> Mirrored to OneDrive: $odDest" -ForegroundColor Cyan
}

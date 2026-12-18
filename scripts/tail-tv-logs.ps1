<#
.SYNOPSIS
  Read live logs, runtime health, or crash reports from TV Browser Pro on Apple TV (Diagnostic Log Port :8090).

.EXAMPLE
  .\scripts\tail-tv-logs.ps1 -AppleTVIP 192.168.1.50
  .\scripts\tail-tv-logs.ps1 -AppleTVIP 192.168.1.50 -Mode health
  .\scripts\tail-tv-logs.ps1 -AppleTVIP 192.168.1.50 -Mode crash
  .\scripts\tail-tv-logs.ps1 -AppleTVIP 192.168.1.50 -Mode snapshot -Level ERROR
#>

param(
    [Parameter(Mandatory = $true)]
    [string]$AppleTVIP,

    [int]$Port = 8090,

    [ValidateSet("stream", "snapshot", "health", "crash")]
    [string]$Mode = "stream",

    [ValidateSet("", "DEBUG", "INFO", "WARN", "ERROR")]
    [string]$Level = "",

    [string]$Category = ""
)

$base = "http://${AppleTVIP}:${Port}"

switch ($Mode) {
    "health" {
        Write-Host "==> Fetching Apple TV runtime health from $base/health" -ForegroundColor Cyan
        $resp = Invoke-RestMethod -Uri "$base/health" -TimeoutSec 5
        $resp | ConvertTo-Json -Depth 5
    }
    "crash" {
        Write-Host "==> Fetching previous crash log from $base/crash" -ForegroundColor Yellow
        Invoke-RestMethod -Uri "$base/crash" -TimeoutSec 5
    }
    "snapshot" {
        $qs = @()
        if ($Level) { $qs += "level=$Level" }
        if ($Category) { $qs += "category=$Category" }
        $url = "$base/logs"
        if ($qs.Count -gt 0) { $url += "?" + ($qs -join "&") }
        Write-Host "==> Fetching log snapshot from $url" -ForegroundColor Cyan
        Invoke-RestMethod -Uri $url -TimeoutSec 5
    }
    "stream" {
        Write-Host "==> Streaming live SSE logs from $base/stream (Ctrl+C to stop)..." -ForegroundColor Green
        curl.exe -N -s "$base/stream"
    }
}

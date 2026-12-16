# PowerShell Profile Helper (~Documents\PowerShell\Microsoft.PowerShell_profile.ps1)
# Adjust port 7890 to match your local Clash / Mihomo / sing-box mixed port.

function Set-AiProxy {
    param([int]$Port = 7890)
    $url = "http://127.0.0.1:$Port"
    $env:HTTP_PROXY  = $url
    $env:HTTPS_PROXY = $url
    $env:NO_PROXY    = "localhost,127.0.0.1,::1,.local"
    Write-Host "Terminal proxy set to $url" -ForegroundColor Green
}

function Clear-AiProxy {
    Remove-Item Env:HTTP_PROXY, Env:HTTPS_PROXY, Env:ALL_PROXY -ErrorAction SilentlyContinue
    Write-Host "Terminal proxy cleared." -ForegroundColor Yellow
}

function claude-safe {
    param([string]$Expect = "US")
    $script = Join-Path $PSScriptRoot "..\check-ai-egress.ps1"
    & $script -ExpectedCountry $Expect
    if ($LASTEXITCODE -eq 1) {
        Write-Host "Blocked launch due to failed egress check." -ForegroundColor Red
        return
    }
    claude @args
}

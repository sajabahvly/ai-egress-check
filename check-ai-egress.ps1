<#
.SYNOPSIS
    Pre-flight proxy & egress checker for AI CLIs (Claude Code, Codex, Gemini CLI, Cursor).

.DESCRIPTION
    Checks terminal proxy environment variables, Windows system proxy settings,
    actual public exit IP / country / ASN, flags unsupported/high-risk regions,
    and tests TLS/HTTP reachability to Anthropic, OpenAI, and Google Gemini endpoints.

.EXAMPLE
    .\check-ai-egress.ps1
.EXAMPLE
    .\check-ai-egress.ps1 -ExpectedCountry JP
.EXAMPLE
    .\check-ai-egress.ps1 -Proxy http://127.0.0.1:7890 -Json
.EXAMPLE
    .\check-ai-egress.ps1 -UseSystemProxy
#>

[CmdletBinding()]
param(
    [string]$Proxy = "",
    [switch]$UseSystemProxy,
    [string]$ExpectedCountry = "",
    [string[]]$BlockedRegions = @("CN", "HK", "MO", "RU", "BY", "IR", "KP", "SY", "CU"),
    [int]$TimeoutSec = 8,
    [switch]$Strict,
    [switch]$Json
)

$ErrorActionPreference = "SilentlyContinue"
try {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
} catch {}

function Write-Row {
    param(
        [string]$Label,
        [string]$Value,
        [string]$Color = "Gray"
    )
    if (-not $Json) {
        Write-Host ("  {0,-20}: " -f $Label) -NoNewline -ForegroundColor DarkGray
        Write-Host $Value -ForegroundColor $Color
    }
}

function Invoke-WebProbe {
    param(
        [string]$Url,
        [string]$ProxyUrl,
        [int]$Timeout
    )
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $statusCode = 0
    $errMsg = ""
    $body = ""

    try {
        $reqParams = @{
            Uri             = $Url
            Method          = "GET"
            TimeoutSec      = $Timeout
            UseBasicParsing = $true
            Headers         = @{ "User-Agent" = "ai-egress-check/1.0" }
        }
        if ($ProxyUrl) {
            $reqParams["Proxy"] = $ProxyUrl
        }
        $resp = Invoke-WebRequest @reqParams
        $statusCode = [int]$resp.StatusCode
        $body = [string]$resp.Content
    } catch {
        $ex = $_.Exception
        if ($ex.Response -and $ex.Response.StatusCode) {
            $statusCode = [int]$ex.Response.StatusCode
        } elseif ($ex.InnerException -and $ex.InnerException.Response -and $ex.InnerException.Response.StatusCode) {
            $statusCode = [int]$ex.InnerException.Response.StatusCode
        } else {
            $errMsg = $ex.Message
        }
    }
    $sw.Stop()
    return [PSCustomObject]@{
        Url        = $Url
        StatusCode = $statusCode
        LatencyMs  = [int]$sw.ElapsedMilliseconds
        Reachable  = ($statusCode -gt 0)
        Body       = $body
        Error      = $errMsg
    }
}

# 1. Inspect proxy environment & Windows system proxy
$envProxy = [PSCustomObject]@{
    HTTP_PROXY  = if ($env:HTTP_PROXY)  { $env:HTTP_PROXY }  elseif ($env:http_proxy)  { $env:http_proxy }  else { "" }
    HTTPS_PROXY = if ($env:HTTPS_PROXY) { $env:HTTPS_PROXY } elseif ($env:https_proxy) { $env:https_proxy } else { "" }
    ALL_PROXY   = if ($env:ALL_PROXY)   { $env:ALL_PROXY }   elseif ($env:all_proxy)   { $env:all_proxy }   else { "" }
    NO_PROXY    = if ($env:NO_PROXY)    { $env:NO_PROXY }    elseif ($env:no_proxy)    { $env:no_proxy }    else { "" }
}

$winProxyEnabled = $false
$winProxyServer = ""
try {
    $reg = Get-ItemProperty -Path "HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings"
    $winProxyEnabled = ($reg.ProxyEnable -eq 1)
    $winProxyServer = [string]$reg.ProxyServer
} catch {}

$effectiveProxy = $Proxy
if (-not $effectiveProxy -and $envProxy.HTTPS_PROXY) { $effectiveProxy = $envProxy.HTTPS_PROXY }
if (-not $effectiveProxy -and $envProxy.HTTP_PROXY)  { $effectiveProxy = $envProxy.HTTP_PROXY }
if (-not $effectiveProxy -and $UseSystemProxy -and $winProxyEnabled -and $winProxyServer) {
    $effectiveProxy = if ($winProxyServer -match "^https?://") { $winProxyServer } else { "http://$winProxyServer" }
}

# 2. Fetch exit IP & geo metadata (primary: ipinfo.io, fallback: ip-api.com + cloudflare trace)
$egress = [PSCustomObject]@{
    IP          = ""
    Country     = ""
    Region      = ""
    City        = ""
    Org         = ""
    HostingHint = $false
    Source      = ""
}

$geo1 = Invoke-WebProbe -Url "https://ipinfo.io/json" -ProxyUrl $effectiveProxy -Timeout $TimeoutSec
if ($geo1.StatusCode -eq 200 -and $geo1.Body) {
    try {
        $j = $geo1.Body | ConvertFrom-Json
        $egress.IP = [string]$j.ip
        $egress.Country = ([string]$j.country).ToUpper()
        $egress.Region = [string]$j.region
        $egress.City = [string]$j.city
        $egress.Org = [string]$j.org
        $egress.Source = "ipinfo.io"
    } catch {}
}

if (-not $egress.IP) {
    $geo2 = Invoke-WebProbe -Url "http://ip-api.com/json/?fields=status,countryCode,regionName,city,isp,org,as,hosting,query" -ProxyUrl $effectiveProxy -Timeout $TimeoutSec
    if ($geo2.StatusCode -eq 200 -and $geo2.Body) {
        try {
            $j2 = $geo2.Body | ConvertFrom-Json
            if ($j2.status -eq "success") {
                $egress.IP = [string]$j2.query
                $egress.Country = ([string]$j2.countryCode).ToUpper()
                $egress.Region = [string]$j2.regionName
                $egress.City = [string]$j2.city
                $egress.Org = "$($j2.as) $($j2.isp)".Trim()
                $egress.HostingHint = [bool]$j2.hosting
                $egress.Source = "ip-api.com"
            }
        } catch {}
    }
}

if (-not $egress.IP) {
    $cf = Invoke-WebProbe -Url "https://www.cloudflare.com/cdn-cgi/trace" -ProxyUrl $effectiveProxy -Timeout $TimeoutSec
    if ($cf.StatusCode -eq 200 -and $cf.Body) {
        foreach ($line in ($cf.Body -split "`n")) {
            if ($line -match "^ip=(.+)$")  { $egress.IP = $Matches[1].Trim() }
            if ($line -match "^loc=(.+)$") { $egress.Country = $Matches[1].Trim().ToUpper() }
        }
        if ($egress.IP) { $egress.Source = "cloudflare-trace" }
    }
}

# Heuristic datacenter/cloud keyword hint if ipinfo was used
if ($egress.Org -and -not $egress.HostingHint) {
    $dcPattern = "(?i)\b(amazon|aws|google\s*cloud|microsoft|azure|digitalocean|linode|akamai\s*connected|vultr|ovh|hetzner|oracle|alibaba|tencent|cloudflare|choopa|datacamp|m247|zenlayer|cogent|contabo|leaseweb)\b"
    if ($egress.Org -match $dcPattern) {
        $egress.HostingHint = $true
    }
}

# 3. Probe AI API endpoints
$targets = @(
    @{ Name = "Anthropic API"; Url = "https://api.anthropic.com" },
    @{ Name = "Claude Web";    Url = "https://claude.ai" },
    @{ Name = "OpenAI API";    Url = "https://api.openai.com" },
    @{ Name = "ChatGPT Web";   Url = "https://chatgpt.com" },
    @{ Name = "Gemini API";    Url = "https://generativelanguage.googleapis.com" },
    @{ Name = "Cursor API";    Url = "https://api2.cursor.sh" }
)

$endpointResults = @()
foreach ($t in $targets) {
    $res = Invoke-WebProbe -Url $t.Url -ProxyUrl $effectiveProxy -Timeout $TimeoutSec
    $endpointResults += [PSCustomObject]@{
        Name       = $t.Name
        Url        = $t.Url
        Reachable  = $res.Reachable
        StatusCode = $res.StatusCode
        LatencyMs  = $res.LatencyMs
        Error      = $res.Error
    }
}

# 4. Evaluate risk & exit code
$warnings = New-Object System.Collections.Generic.List[string]
$errors = New-Object System.Collections.Generic.List[string]

if (-not $effectiveProxy -and $winProxyEnabled) {
    $fixUrl = if ($winProxyServer -match "^https?://") { $winProxyServer } else { "http://$winProxyServer" }
    $warnings.Add("Windows System Proxy is ON ($winProxyServer), but terminal HTTP_PROXY/HTTPS_PROXY is empty. Run `$env:HTTPS_PROXY='$fixUrl' or re-run with -UseSystemProxy unless TUN mode is active.")
}

if (-not $egress.IP) {
    $errors.Add("Failed to resolve public exit IP. Check network connectivity or proxy port.")
} elseif ($BlockedRegions -contains $egress.Country) {
    $errors.Add("Exit country '$($egress.Country)' is in blocked/restricted list ($($BlockedRegions -join ', ')). Do NOT launch Claude Code / OpenAI CLI on this egress.")
}

if ($ExpectedCountry -and $egress.Country -and ($egress.Country -ne $ExpectedCountry.ToUpper())) {
    $msg = "Exit country '$($egress.Country)' does not match expected '$($ExpectedCountry.ToUpper())'."
    if ($Strict) { $errors.Add($msg) } else { $warnings.Add($msg) }
}

if ($egress.HostingHint) {
    $warnings.Add("ASN/Org looks like a datacenter/cloud provider ($($egress.Org)). Watch for stricter Cloudflare/AI verification or account risk.")
}

$failedEndpoints = @($endpointResults | Where-Object { -not $_.Reachable })
if ($failedEndpoints.Count -gt 0) {
    $names = ($failedEndpoints | ForEach-Object { $_.Name }) -join ", "
    $errors.Add("Unreachable endpoint(s): $names")
}

$verdict = "PASS"
$exitCode = 0
if ($errors.Count -gt 0) {
    $verdict = "FAIL"
    $exitCode = 1
} elseif ($warnings.Count -gt 0) {
    $verdict = "WARN"
    $exitCode = if ($Strict) { 1 } else { 2 }
}

# 5. Output
$report = [PSCustomObject]@{
    verdict        = $verdict
    exitCode       = $exitCode
    proxy          = [PSCustomObject]@{
        effective        = $effectiveProxy
        envHttpProxy     = $envProxy.HTTP_PROXY
        envHttpsProxy    = $envProxy.HTTPS_PROXY
        envAllProxy      = $envProxy.ALL_PROXY
        envNoProxy       = $envProxy.NO_PROXY
        winSystemEnabled = $winProxyEnabled
        winSystemServer  = $winProxyServer
    }
    egress         = $egress
    endpoints      = $endpointResults
    warnings       = @($warnings)
    errors         = @($errors)
}

if ($Json) {
    $report | ConvertTo-Json -Depth 5
    exit $exitCode
}

Write-Host ""
Write-Host "=== AI Egress & Proxy Pre-Flight Check ===" -ForegroundColor Cyan

Write-Host "[1/3] Proxy Configuration" -ForegroundColor White
Write-Row "Effective Proxy"  ($(if ($effectiveProxy) { $effectiveProxy } else { "(direct / TUN)" })) ($(if ($effectiveProxy) { "Green" } else { "Yellow" }))
Write-Row "Shell HTTPS_PROXY" ($(if ($envProxy.HTTPS_PROXY) { $envProxy.HTTPS_PROXY } else { "(unset)" }))
Write-Row "Win System Proxy" ($(if ($winProxyEnabled) { "ON ($winProxyServer)" } else { "OFF" }))

Write-Host ""
Write-Host "[2/3] Detected Egress IP" -ForegroundColor White
Write-Row "Exit IP"          ($(if ($egress.IP) { $egress.IP } else { "(unknown)" })) ($(if ($egress.IP) { "White" } else { "Red" }))
Write-Row "Location"         ("$($egress.Country) / $($egress.Region) / $($egress.City)".Trim(" /")) ($(if ($BlockedRegions -contains $egress.Country) { "Red" } else { "Green" }))
Write-Row "Org / ASN"        ($(if ($egress.Org) { $egress.Org } else { "(unknown)" })) ($(if ($egress.HostingHint) { "Yellow" } else { "Gray" }))
Write-Row "IP Type Hint"     ($(if ($egress.HostingHint) { "Datacenter / Cloud (higher verification risk)" } else { "ISP / Non-major cloud" })) ($(if ($egress.HostingHint) { "Yellow" } else { "Green" }))

Write-Host ""
Write-Host "[3/3] AI Endpoint Reachability" -ForegroundColor White
foreach ($ep in $endpointResults) {
    if ($ep.Reachable) {
        Write-Row $ep.Name ("OK (HTTP {0}, {1} ms)" -f $ep.StatusCode, $ep.LatencyMs) "Green"
    } else {
        Write-Row $ep.Name ("FAIL ({0})" -f $ep.Error) "Red"
    }
}

Write-Host ""
if ($errors.Count -gt 0) {
    foreach ($e in $errors) { Write-Host "  [FAIL] $e" -ForegroundColor Red }
}
if ($warnings.Count -gt 0) {
    foreach ($w in $warnings) { Write-Host "  [WARN] $w" -ForegroundColor Yellow }
}

$vColor = switch ($verdict) { "PASS" { "Green" } "WARN" { "Yellow" } default { "Red" } }
Write-Host ""
Write-Host "Result: $verdict (exit code $exitCode)" -ForegroundColor $vColor
Write-Host ""
exit $exitCode

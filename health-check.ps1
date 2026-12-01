#Requires -Version 7.0
[CmdletBinding()]
param(
    [string]$InputFile  = (Join-Path $PSScriptRoot 'urls.txt'),
    [string]$OutputFile = (Join-Path $PSScriptRoot 'output/results.csv'),
    [ValidateRange(1, 120)][int]$TimeoutSec = 10,
    [int]$WarnDays = 30,
    [double]$SlowSeconds = 2,
    [string]$WebhookUrl
)

Set-StrictMode -Version Latest

function Read-UrlList {
    param([string]$Path)
    Get-Content -LiteralPath $Path |
        ForEach-Object { $_.Trim() } |
        Where-Object { $_ -ne '' -and -not $_.StartsWith('#') }
}

function Test-Dns {
    param([string]$HostName)
    $r = [ordered]@{ Resolved = $false; IP = ''; Error = '' }
    try {
        $addresses = [System.Net.Dns]::GetHostAddresses($HostName)
        if ($addresses.Count -eq 0) { throw 'No addresses returned' }
        $pick = $addresses | Where-Object AddressFamily -eq 'InterNetwork' | Select-Object -First 1
        if (-not $pick) { $pick = $addresses[0] }
        $r.Resolved = $true
        $r.IP = $pick.ToString()
    }
    catch {
        $r.Error = 'DNS lookup failed'
    }
    [pscustomobject]$r
}

function Test-IsTimeout {
    param([System.Exception]$Exception)
    while ($Exception) {
        if ($Exception -is [System.Threading.Tasks.TaskCanceledException] -or $Exception -is [System.TimeoutException]) { return $true }
        $Exception = $Exception.InnerException
    }
    $false
}

function Get-RootMessage {
    param([System.Exception]$Exception)
    while ($Exception.InnerException) { $Exception = $Exception.InnerException }
    $Exception.Message
}

function New-CheckerHttpClient {
    param([int]$TimeoutSec)
    $handler = [System.Net.Http.HttpClientHandler]::new()
    $handler.AllowAutoRedirect = $true
    $handler.MaxAutomaticRedirections = 10
    $handler.ServerCertificateCustomValidationCallback =
        [System.Net.Http.HttpClientHandler]::DangerousAcceptAnyServerCertificateValidator
    $client = [System.Net.Http.HttpClient]::new($handler)
    $client.Timeout = [TimeSpan]::FromSeconds($TimeoutSec)
    $client.DefaultRequestHeaders.UserAgent.ParseAdd('SanaHealthCheck/1.0')
    $client
}

function Test-Http {
    param([System.Net.Http.HttpClient]$Client, [string]$Url)
    $r = [ordered]@{ Ok = $false; StatusCode = $null; TimeMs = $null; ErrorKind = ''; Error = '' }
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    try {
        $resp = $Client.GetAsync($Url, [System.Net.Http.HttpCompletionOption]::ResponseHeadersRead).GetAwaiter().GetResult()
        $sw.Stop()
        $r.Ok = $true
        $r.StatusCode = [int]$resp.StatusCode
        $r.TimeMs = [int]$sw.ElapsedMilliseconds
        $resp.Dispose()
    }
    catch {
        $sw.Stop()
        $r.TimeMs = [int]$sw.ElapsedMilliseconds
        if (Test-IsTimeout $_.Exception) {
            $r.ErrorKind = 'Timeout'
            $r.Error = "Timeout after $($Client.Timeout.TotalSeconds)s"
        }
        else {
            $r.ErrorKind = 'Connection'
            $r.Error = "Connection failed: $(Get-RootMessage $_.Exception)"
        }
    }
    [pscustomobject]$r
}

function Get-CertificateInfo {
    param([string]$HostName, [int]$Port, [int]$TimeoutSec)

    $r = [ordered]@{
        Connected = $false; Issuer = ''; Subject = ''; NotAfter = $null; DaysLeft = $null
        Expired = $false; Trusted = $false; HostnameMatch = $false; ChainProblems = ''; Error = ''
    }
    $captured = @{ Cert = $null; Errors = [System.Net.Security.SslPolicyErrors]::None; Chain = @() }
    $callback = [System.Net.Security.RemoteCertificateValidationCallback]{
        param($unusedSender, $cert, $chain, $errors)
        $captured.Cert   = [System.Security.Cryptography.X509Certificates.X509Certificate2]::new($cert)
        $captured.Errors = $errors
        if ($chain) { $captured.Chain = @($chain.ChainStatus | ForEach-Object { $_.Status.ToString() }) }
        $true
    }.GetNewClosure()

    $tcp = [System.Net.Sockets.TcpClient]::new()
    try {
        $connectTask = $tcp.ConnectAsync($HostName, $Port)
        if (-not $connectTask.Wait([TimeSpan]::FromSeconds($TimeoutSec))) {
            throw "TCP connect timeout after ${TimeoutSec}s"
        }
        $tcp.ReceiveTimeout = $TimeoutSec * 1000
        $tcp.SendTimeout    = $TimeoutSec * 1000
        $ssl = [System.Net.Security.SslStream]::new($tcp.GetStream(), $false, $callback)
        $ssl.AuthenticateAsClient($HostName)
        $r.Connected = $true
    }
    catch {
        $r.Error = "TLS check failed: $(Get-RootMessage $_.Exception)"
    }
    finally { $tcp.Dispose() }

    $cert = $captured.Cert
    if ($cert) {
        $notAfter = $cert.NotAfter.ToUniversalTime()
        $now = [DateTime]::UtcNow
        $r.Subject  = $cert.Subject
        $r.Issuer   = $cert.Issuer
        $r.NotAfter = $notAfter
        $r.DaysLeft = [int][math]::Truncate(($notAfter - $now).TotalDays)
        $r.Expired  = ($notAfter -lt $now) -or ($cert.NotBefore.ToUniversalTime() -gt $now)
        $r.HostnameMatch = -not ($captured.Errors -band [System.Net.Security.SslPolicyErrors]::RemoteCertificateNameMismatch)
        $problems = @($captured.Chain | Where-Object { $_ -ne 'NoError' -and $_ -ne 'NotTimeValid' })
        $r.ChainProblems = $problems -join ','
        $r.Trusted = ($problems.Count -eq 0) -and -not ($captured.Errors -band [System.Net.Security.SslPolicyErrors]::RemoteCertificateNotAvailable)
        $r.Error = ''
    }
    [pscustomobject]$r
}

function Get-Verdict {
    param($Dns, $Http, $Cert, [bool]$IsHttps, [int]$WarnDays, [double]$SlowSeconds)
    $crit = [System.Collections.Generic.List[string]]::new()
    $warn = [System.Collections.Generic.List[string]]::new()

    if (-not $Dns.Resolved) { $crit.Add('DNS does not resolve') }
    else {
        if (-not $Http.Ok) { $crit.Add($Http.Error) }
        else {
            $code = $Http.StatusCode
            if     ($code -ge 500) { $crit.Add("HTTP $code") }
            elseif ($code -ge 400) { $warn.Add("HTTP $code") }
            elseif ($code -ge 300) { $warn.Add("HTTP $code (redirect not resolved)") }
            elseif ($code -lt 200) { $warn.Add("Unexpected HTTP $code") }
            if ($Http.TimeMs -gt ($SlowSeconds * 1000)) { $warn.Add("Slow response ($($Http.TimeMs) ms)") }
        }
        if ($IsHttps) {
            if ($null -eq $Cert.NotAfter) {
                if ($Http.Ok) { $crit.Add($Cert.Error) }
            }
            else {
                if ($Cert.Expired)            { $crit.Add("Certificate expired ($([math]::Abs($Cert.DaysLeft)) days ago)") }
                if (-not $Cert.Trusted)       { $crit.Add("Certificate not trusted ($($Cert.ChainProblems))") }
                if (-not $Cert.HostnameMatch) { $crit.Add('Certificate does not match hostname') }
                if (-not $Cert.Expired -and $Cert.DaysLeft -le $WarnDays) { $warn.Add("Certificate expires in $($Cert.DaysLeft) days") }
            }
        }
        else { $warn.Add('No HTTPS') }
    }

    if     ($crit.Count -gt 0) { $status = 'CRITICAL'; $reasons = $crit + $warn }
    elseif ($warn.Count -gt 0) { $status = 'WARNING';  $reasons = $warn }
    else                       { $status = 'OK';       $reasons = @('All checks passed') }
    [pscustomobject]@{ Status = $status; Reason = ($reasons -join '; ') }
}

function Invoke-UrlCheck {
    param([string]$Url, [System.Net.Http.HttpClient]$Client)

    $result = [ordered]@{
        Url = $Url; IP = ''; HttpStatus = ''; ResponseTimeMs = ''; CertExpiry = ''; DaysLeft = ''
        Status = ''; Reason = ''; CertIssuer = ''; CertTrusted = ''; CertHostnameMatch = ''
        CheckedAtUtc = [DateTime]::UtcNow.ToString('yyyy-MM-dd HH:mm:ss')
    }

    $uri = $null
    if (-not [System.Uri]::TryCreate($Url, [System.UriKind]::Absolute, [ref]$uri) -or $uri.Scheme -notin 'http', 'https') {
        $result.Status = 'CRITICAL'; $result.Reason = 'Invalid URL (must start with http:// or https://)'
        return [pscustomobject]$result
    }
    $isHttps = ($uri.Scheme -eq 'https')

    $dns = Test-Dns -HostName $uri.DnsSafeHost
    $http = $null; $cert = $null
    if ($dns.Resolved) {
        $result.IP = $dns.IP
        $http = Test-Http -Client $Client -Url $Url
        if ($http.Ok) { $result.HttpStatus = $http.StatusCode; $result.ResponseTimeMs = $http.TimeMs }
        if ($isHttps) {
            $cert = Get-CertificateInfo -HostName $uri.DnsSafeHost -Port $uri.Port -TimeoutSec $TimeoutSec
            if ($cert.NotAfter) {
                $result.CertExpiry = $cert.NotAfter.ToString('yyyy-MM-dd')
                $result.DaysLeft = $cert.DaysLeft
                $result.CertIssuer = $cert.Issuer
                $result.CertTrusted = $cert.Trusted
                $result.CertHostnameMatch = $cert.HostnameMatch
            }
        }
    }
    $verdict = Get-Verdict -Dns $dns -Http $http -Cert $cert -IsHttps $isHttps -WarnDays $WarnDays -SlowSeconds $SlowSeconds
    $result.Status = $verdict.Status
    $result.Reason = $verdict.Reason
    [pscustomobject]$result
}

function Get-ExitCodeForResults {
    param($Results)
    if (@($Results | Where-Object Status -eq 'CRITICAL').Count -gt 0) { return 2 }
    if (@($Results | Where-Object Status -eq 'WARNING').Count  -gt 0) { return 1 }
    0
}



function Send-CriticalWebhook {
    param([string]$Url, $Results)
    $critical = @($Results | Where-Object Status -eq 'CRITICAL')
    if ($critical.Count -eq 0) { return }
    $body = @{
        text     = "$($critical.Count) CRITICAL result(s) from health-check on $([Environment]::MachineName)"
        critical = @($critical | ForEach-Object { @{ url = $_.Url; reason = $_.Reason } })
    } | ConvertTo-Json -Depth 4
    try {
        Invoke-RestMethod -Uri $Url -Method Post -ContentType 'application/json' -Body $body -TimeoutSec 10 | Out-Null
        Write-Host "Webhook notification sent ($($critical.Count) critical)."
    }
    catch { Write-Warning "Webhook notification failed: $($_.Exception.Message)" }
}

if (-not (Test-Path -LiteralPath $InputFile -PathType Leaf)) {
    Write-Host "ERROR: Input file not found: $InputFile" -ForegroundColor Red
    exit 3
}
$urls = @(Read-UrlList -Path $InputFile)
if ($urls.Count -eq 0) {
    Write-Host "ERROR: Input file contains no URLs: $InputFile" -ForegroundColor Red
    exit 3
}

Write-Host "Checking $($urls.Count) URL(s) from $InputFile ..."
$client = New-CheckerHttpClient -TimeoutSec $TimeoutSec
$results = foreach ($u in $urls) {
    try   { Invoke-UrlCheck -Url $u -Client $client }
    catch {
        [pscustomobject][ordered]@{
            Url = $u; IP = ''; HttpStatus = ''; ResponseTimeMs = ''; CertExpiry = ''; DaysLeft = ''
            Status = 'CRITICAL'; Reason = "Unexpected error: $($_.Exception.Message)"
            CertIssuer = ''; CertTrusted = ''; CertHostnameMatch = ''
            CheckedAtUtc = [DateTime]::UtcNow.ToString('yyyy-MM-dd HH:mm:ss')
        }
    }
}
$client.Dispose()

$results | Format-Table -Wrap -AutoSize @(
    @{ Label = 'URL';         Expression = { $_.Url } }
    @{ Label = 'IP';          Expression = { $_.IP } }
    @{ Label = 'HTTP';        Expression = { $_.HttpStatus } }
    @{ Label = 'Time(ms)';    Expression = { $_.ResponseTimeMs } }
    @{ Label = 'Cert expiry'; Expression = { $_.CertExpiry } }
    @{ Label = 'Days left';   Expression = { $_.DaysLeft } }
    @{ Label = 'Status';      Expression = { $_.Status } }
    @{ Label = 'Reason';      Expression = { $_.Reason } }
) | Out-String -Width 200 | Write-Host

try {
    $dir = Split-Path -Parent $OutputFile
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $results | Export-Csv -LiteralPath $OutputFile -Encoding utf8
    Write-Host "Results saved to $OutputFile"
}
catch { Write-Warning "Could not write CSV: $($_.Exception.Message)" }

$ok   = @($results | Where-Object Status -eq 'OK').Count
$warn = @($results | Where-Object Status -eq 'WARNING').Count
$crit = @($results | Where-Object Status -eq 'CRITICAL').Count
Write-Host "Summary: $ok OK, $warn WARNING, $crit CRITICAL"

if ($WebhookUrl) { Send-CriticalWebhook -Url $WebhookUrl -Results $results }

exit (Get-ExitCodeForResults -Results $results)
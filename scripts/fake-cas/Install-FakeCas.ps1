<#
.SYNOPSIS
  Wire the fake CAS server into this VM so the unmodified app can use it.

.DESCRIPTION
  1. hosts file: 127.0.0.1 cas.ucdavis.edu   (server-side /validate call from the app pool goes here)
  2. self-signed cert CN=cas.ucdavis.edu in LocalMachine\My, public part trusted in LocalMachine\Root,
     exported to fake-cas\cas-dev.cer (import it on a tester's Mac if you want the full redirect flow there).
  3. http.sys SSL binding 0.0.0.0:443 -> that cert (IIS has no :443 binding; if you add one later they collide).
  4. .NET 4 TLS: SchUseStrongCrypto + SystemDefaultTlsVersions = 1. The app targets 4.0 with no
     httpRuntime targetFramework, so WebClient would otherwise offer only SSL3/TLS1.0.
  5. Optional (-RegisterStartupTask): scheduled task running FakeCas.ps1 as SYSTEM at boot, started now.
     Otherwise run .\FakeCas.ps1 in its own elevated PowerShell window.
  -Uninstall reverses 1-3 and 5 (leaves the TLS registry values, which are harmless).
  Idempotent.
#>
[CmdletBinding()]
param(
    [string]$CasHost = 'cas.ucdavis.edu',     # hard-coded in RecruitmentWeb/login.aspx.cs L20
    [string]$BindIpPort = '0.0.0.0:443',
    [string[]]$ExtraSubjectAltNames = @(),     # e.g. the VM public IP/DNS, so https://<vm>/cas/devlogin has a matching cert
    [switch]$RegisterStartupTask,
    [string]$AppPoolName = 'Recruitments',
    [switch]$Uninstall
)
$ErrorActionPreference = 'Stop'
. (Join-Path (Split-Path $PSScriptRoot -Parent) '_lib.ps1')
Assert-Admin

$friendly = 'Recruitments FAKE CAS (dev only)'
$appId = '{6f6d2f5a-0c1e-4c39-9d43-5e0f3f2a9b11}'   # arbitrary, identifies our http.sys binding
$taskName = 'Recruitments Fake CAS'
$hostsPath = Join-Path $env:SystemRoot 'System32\drivers\etc\hosts'
$marker = '# recruitments-fake-cas'
$cerPath = Join-Path $PSScriptRoot 'cas-dev.cer'

function Get-OurCert { Get-ChildItem Cert:\LocalMachine\My | Where-Object { $_.FriendlyName -eq $friendly } | Select-Object -First 1 }
function Get-NetshBinding { & netsh http show sslcert ipport=$BindIpPort 2>$null | Out-String }

if ($Uninstall) {
    Write-Step 'Uninstall fake CAS'
    if (Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue) { Stop-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue; Unregister-ScheduledTask -TaskName $taskName -Confirm:$false; Write-Ok 'task removed' }
    if ((Get-NetshBinding) -match [regex]::Escape($appId.Trim('{}'))) { & netsh http delete sslcert ipport=$BindIpPort | Out-Null; Write-Ok 'sslcert binding removed' }
    $c = Get-OurCert
    if ($c) {
        Get-ChildItem Cert:\LocalMachine\Root | Where-Object { $_.Thumbprint -eq $c.Thumbprint } | Remove-Item
        $c | Remove-Item; Write-Ok 'certificates removed'
    }
    $lines = Get-Content $hostsPath | Where-Object { $_ -notmatch [regex]::Escape($marker) }
    Set-Content -Path $hostsPath -Value $lines -Encoding ASCII; Write-Ok 'hosts entry removed'
    return
}

Write-Step "hosts: 127.0.0.1 $CasHost"
$hosts = Get-Content $hostsPath
if (-not ($hosts | Where-Object { $_ -match [regex]::Escape($marker) })) {
    Add-Content -Path $hostsPath -Value "`r`n127.0.0.1`t$CasHost`t$marker" -Encoding ASCII
    Write-Ok 'added'
} else { Write-Note 'already present' }
& ipconfig /flushdns | Out-Null

Write-Step "Certificate CN=$CasHost"
$cert = Get-OurCert
if (-not $cert) {
    $san = @("DNS=$CasHost")
    foreach ($n in $ExtraSubjectAltNames) { if ($n -match '^\d{1,3}(\.\d{1,3}){3}$') { $san += "IPAddress=$n" } else { $san += "DNS=$n" } }
    $cert = New-SelfSignedCertificate -Subject "CN=$CasHost" -FriendlyName $friendly -CertStoreLocation Cert:\LocalMachine\My `
        -KeyAlgorithm RSA -KeyLength 2048 -NotAfter (Get-Date).AddYears(2) -KeyExportPolicy NonExportable `
        -TextExtension @("2.5.29.17={text}$($san -join '&')", '2.5.29.37={text}1.3.6.1.5.5.7.3.1')
    Write-Ok "created $($cert.Thumbprint)"
} else { Write-Note "exists $($cert.Thumbprint)" }
Export-Certificate -Cert $cert -FilePath $cerPath -Force | Out-Null
if (-not (Get-ChildItem Cert:\LocalMachine\Root | Where-Object { $_.Thumbprint -eq $cert.Thumbprint })) {
    Import-Certificate -FilePath $cerPath -CertStoreLocation Cert:\LocalMachine\Root | Out-Null
    Write-Ok 'trusted in LocalMachine\Root'
}
Write-Ok "public cert exported: $cerPath"

Write-Step "http.sys SSL binding $BindIpPort"
$current = Get-NetshBinding
if ($current -match 'Certificate Hash\s*:\s*([0-9a-fA-F]+)') {
    if ($Matches[1] -ieq $cert.Thumbprint) { Write-Note 'already bound to our cert' }
    elseif ($current -match [regex]::Escape($appId.Trim('{}'))) {
        & netsh http delete sslcert ipport=$BindIpPort | Out-Null
        Invoke-Native netsh @('http', 'add', 'sslcert', "ipport=$BindIpPort", "certhash=$($cert.Thumbprint)", "appid=$appId", 'certstorename=MY')
        Write-Ok 'rebound'
    } else { throw "$BindIpPort is already bound to another certificate/app (IIS https binding?). Remove it or pass -BindIpPort 127.0.0.1:443." }
} else {
    Invoke-Native netsh @('http', 'add', 'sslcert', "ipport=$BindIpPort", "certhash=$($cert.Thumbprint)", "appid=$appId", 'certstorename=MY')
    Write-Ok 'bound'
}

Write-Step '.NET 4.x TLS defaults (SchUseStrongCrypto, SystemDefaultTlsVersions)'
foreach ($k in 'HKLM:\SOFTWARE\Microsoft\.NETFramework\v4.0.30319', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\.NETFramework\v4.0.30319') {
    if (-not (Test-Path $k)) { New-Item -Path $k -Force | Out-Null }
    New-ItemProperty -Path $k -Name SchUseStrongCrypto -Value 1 -PropertyType DWord -Force | Out-Null
    New-ItemProperty -Path $k -Name SystemDefaultTlsVersions -Value 1 -PropertyType DWord -Force | Out-Null
}
Write-Ok 'set (takes effect for new processes)'
Import-Module WebAdministration -ErrorAction SilentlyContinue
if (Get-Command Restart-WebAppPool -ErrorAction SilentlyContinue) {
    if (Test-Path "IIS:\AppPools\$AppPoolName") { Restart-WebAppPool -Name $AppPoolName; Write-Ok "recycled app pool $AppPoolName" }
}

if ($RegisterStartupTask) {
    Write-Step "Scheduled task '$taskName' (SYSTEM, at startup)"
    $script = Join-Path $PSScriptRoot 'FakeCas.ps1'
    $action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -ExecutionPolicy Bypass -File `"$script`""
    $trigger = New-ScheduledTaskTrigger -AtStartup
    $principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
    $settings = New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([TimeSpan]::Zero) -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1)
    Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Force | Out-Null
    Start-ScheduledTask -TaskName $taskName
    Start-Sleep -Seconds 3
    Write-Ok 'registered and started (log: fake-cas\fake-cas.log)'
} else {
    Write-Note "Start it with:  powershell -NoProfile -ExecutionPolicy Bypass -File `"$(Join-Path $PSScriptRoot 'FakeCas.ps1')`""
}

Write-Step 'Probe'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12   # this process predates the registry change
try {
    $r = Invoke-WebRequest -Uri "https://$CasHost/cas/login" -UseBasicParsing -TimeoutSec 10
    if ($r.Content -match 'FAKE CAS') { Write-Ok "https://$CasHost/cas/login answers (TLS trusted)" }
} catch { Write-Note "not answering yet ($($_.Exception.Message)) - is FakeCas.ps1 running?" }

<#
.SYNOPSIS
  Pre-flight checks for the Recruitments legacy environment, plus one fix: makes the current
  admin a SQL Server sysadmin.

.DESCRIPTION
  The bootstrap ran via `az vm run-command`, i.e. as NT AUTHORITY\SYSTEM. The SQL Server Express
  setup adds the *installing* account as sysadmin by default (/ADDCURRENTUSERASSQLADMIN is
  true for Express), so the RDP admin account is probably NOT a sysadmin. This script detects
  that and, using a one-shot scheduled task that runs as SYSTEM, grants sysadmin to the current
  Windows user. Everything else is check-and-report only.

  Idempotent. Run from an elevated Windows PowerShell 5.1 session over RDP.
#>
[CmdletBinding()]
param(
    [string]$SqlInstance = '.\SQLEXPRESS',
    [bool]$GrantSysadminIfMissing = $true,
    [int]$SmtpPort = 25,
    [int]$Smtp4devUiPort = 5000
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '_lib.ps1')
Assert-Admin

$problems = New-Object System.Collections.Generic.List[string]

Write-Step "Command-line tools"
foreach ($tool in 'git', 'sqlcmd', 'nuget') {
    $cmd = Get-Command $tool -ErrorAction SilentlyContinue
    if ($cmd) { Write-Ok "$tool -> $($cmd.Source)" } else { $problems.Add("$tool not on PATH (open a new PowerShell after choco installs, or run refreshenv)") ; Write-Warn "$tool missing" }
}
$vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
if (Test-Path $vswhere) {
    $vsPath = & $vswhere -latest -products * -requires Microsoft.Component.MSBuild -property installationPath
    if ($vsPath) { Write-Ok "VS Build Tools at $vsPath" } else { $problems.Add('VS Build Tools with MSBuild not found'); Write-Warn 'MSBuild not found by vswhere' }
} else { $problems.Add('vswhere.exe missing - VS 2022 Build Tools not installed'); Write-Warn 'vswhere missing' }

Write-Step "IIS / ASP.NET 4.x"
$features = 'Web-Server', 'Web-Asp-Net45', 'Web-Net-Ext45', 'Web-ISAPI-Ext', 'Web-ISAPI-Filter'
foreach ($f in $features) {
    $wf = Get-WindowsFeature -Name $f
    if ($wf.Installed) { Write-Ok $f } else { $problems.Add("Windows feature $f not installed"); Write-Warn "$f not installed" }
}
if (-not (Get-WindowsFeature -Name 'Web-Mgmt-Console').Installed) { Write-Note 'IIS Manager console not installed (optional): Install-WindowsFeature Web-Mgmt-Console' }

Write-Step "smtp4dev"
if (Test-NetConnection -ComputerName 'localhost' -Port $SmtpPort -InformationLevel Quiet -WarningAction SilentlyContinue) { Write-Ok "SMTP listening on localhost:$SmtpPort" }
else { $problems.Add("Nothing listening on localhost:$SmtpPort (start smtp4dev; it may need to run as a service or in a logged-on session)"); Write-Warn "port $SmtpPort closed" }
if (Test-NetConnection -ComputerName 'localhost' -Port $Smtp4devUiPort -InformationLevel Quiet -WarningAction SilentlyContinue) { Write-Ok "smtp4dev UI on http://localhost:$Smtp4devUiPort" }
else { Write-Warn "smtp4dev UI not on port $Smtp4devUiPort (non-fatal)" }

Write-Step "SQL Server Express ($SqlInstance)"
$svcName = if ($SqlInstance -match '\\(.+)$') { 'MSSQL$' + $Matches[1] } else { 'MSSQLSERVER' }
$svc = Get-Service -Name $svcName -ErrorAction SilentlyContinue
if (-not $svc) { throw "SQL Server service $svcName not found. The choco package installs instance SQLEXPRESS; pass -SqlInstance if yours differs." }
if ($svc.Status -ne 'Running') { Start-Service $svcName; Write-Note "started $svcName" }
Write-Ok "$svcName running"

$me = [Security.Principal.WindowsIdentity]::GetCurrent().Name
$isSysadmin = $null
try { $isSysadmin = Get-SqlScalar -Server $SqlInstance -Query "SELECT IS_SRVROLEMEMBER('sysadmin');" } catch { Write-Note "login as $me failed: $($_.Exception.Message.Split("`n")[0])" }

if ($isSysadmin -eq '1') {
    Write-Ok "$me is sysadmin"
} elseif ($GrantSysadminIfMissing) {
    Write-Note "$me is not sysadmin; granting via a one-shot SYSTEM scheduled task"
    $sqlcmdExe = (Get-Command sqlcmd).Source
    $work = Get-WorkDir
    $grantSql = Join-Path $work 'grant-sysadmin.sql'
    $log = Join-Path $work 'grant-sysadmin.log'
    Write-Utf8NoBom $grantSql @"
IF SUSER_ID(N'$me') IS NULL CREATE LOGIN [$me] FROM WINDOWS;
ALTER SERVER ROLE [sysadmin] ADD MEMBER [$me];
"@
    $cmdLine = "& '$sqlcmdExe' -S '$(ConvertTo-SqlcmdServer $SqlInstance)' -E -C -b -i '$grantSql' *> '$log'; exit `$LASTEXITCODE"
    $enc = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($cmdLine))
    $taskName = 'Recruitments-GrantSqlSysadmin'
    $action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -ExecutionPolicy Bypass -EncodedCommand $enc"
    $principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
    Register-ScheduledTask -TaskName $taskName -Action $action -Principal $principal -Force | Out-Null
    Start-ScheduledTask -TaskName $taskName
    $deadline = (Get-Date).AddSeconds(60)
    do { Start-Sleep -Seconds 2; $t = Get-ScheduledTask -TaskName $taskName } while ($t.State -eq 'Running' -and (Get-Date) -lt $deadline)
    $info = Get-ScheduledTaskInfo -TaskName $taskName
    Unregister-ScheduledTask -TaskName $taskName -Confirm:$false
    if (Test-Path $log) { Get-Content $log | ForEach-Object { Write-Note $_ } }
    $isSysadmin = Get-SqlScalar -Server $SqlInstance -Query "SELECT IS_SRVROLEMEMBER('sysadmin');"
    if ($isSysadmin -eq '1') { Write-Ok "$me is now sysadmin" }
    else {
        $problems.Add("Could not make $me sysadmin (task result $($info.LastTaskResult)). Fallback: run the grant SQL in $grantSql via 'az vm run-command' (runs as SYSTEM) or start SQL in single-user mode (-m).")
        Write-Warn 'sysadmin grant failed'
    }
} else {
    $problems.Add("$me is not sysadmin on $SqlInstance")
}

Write-Step ".NET Framework reference assemblies (informational)"
$ra = Join-Path ${env:ProgramFiles(x86)} 'Reference Assemblies\Microsoft\Framework\.NETFramework'
foreach ($v in 'v4.0', 'v3.5') {
    if (Test-Path (Join-Path $ra "$v\RedistList\FrameworkList.xml")) { Write-Ok "$v targeting pack present" }
    else { Write-Note "$v targeting pack absent - 01-build.ps1 uses the Microsoft.NETFramework.ReferenceAssemblies.$($v.Replace('v','net').Replace('.','')) NuGet package instead" }
}

Write-Step "Folders"
foreach ($d in 'C:\src', 'C:\uploads') {
    if (Test-Path $d) { Write-Ok $d } else { New-Item -ItemType Directory -Path $d | Out-Null; Write-Ok "$d (created)" }
}

if ($problems.Count -gt 0) {
    Write-Host ""
    Write-Host "Pre-flight found problems:" -ForegroundColor Yellow
    $problems | ForEach-Object { Write-Host "  - $_" -ForegroundColor Yellow }
    exit 1
}
Write-Host "`nPre-flight OK." -ForegroundColor Green

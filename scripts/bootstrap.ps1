# Runs on the VM via `az vm run-command`. Idempotent: safe to re-run.
# CI: on a GitHub-hosted windows-2022 runner this runs as the elevated runner user (not SYSTEM), once per job.
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

# IIS with classic ASP.NET 4.x (WebForms). Windows Server 2022 ships .NET Framework 4.8, which runs v4.0 apps.
Install-WindowsFeature -IncludeManagementTools `
  Web-Server, Web-Asp-Net45, Web-Net-Ext45, Web-ISAPI-Ext, Web-ISAPI-Filter, `
  Web-Http-Redirect, Web-Http-Logging, Web-Request-Monitor, NET-Framework-45-ASPNET | Out-Null

# Chocolatey for everything else
if (-not (Get-Command choco -ErrorAction SilentlyContinue)) {
  [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
  Invoke-Expression ((New-Object Net.WebClient).DownloadString('https://community.chocolatey.org/install.ps1'))
}
$env:Path += ";$env:ProgramData\chocolatey\bin"

# CI: git is preinstalled on the runner; versions pinned to what the VM got (latest on 2026-10-27).
foreach ($pkg in @('sql-server-express:2022.16.0.20260305', 'sqlcmd:1.6.0', 'nuget.commandline:7.9.0', 'smtp4dev:3.15.0')) {
  $id, $ver = $pkg.Split(':')
  choco install -y --no-progress $id --version $ver
  if ($LASTEXITCODE -notin 0, 3010) { throw "choco install $id exited $LASTEXITCODE" }
}
# MSBuild + web targets to build the .NET 4.0 solution. If the v4.0 targeting pack is missing, the build
# will say so; fix with the Microsoft.NETFramework.ReferenceAssemblies.net40 NuGet package, not by retargeting.
# CI: not installed - the runner image has VS 2022 Enterprise with the web workload and the .NET 4.8 SDK (lc.exe).

# CI: the runner already has an ODBC sqlcmd on PATH; put go-sqlcmd (what the scripts are written for) first,
# for this process and for the later action steps (GITHUB_PATH prepends).
$goSqlcmd = @("$env:ProgramData\chocolatey\lib\sqlcmd\tools\sqlcmd.exe", "$env:ProgramData\chocolatey\bin\sqlcmd.exe", "$env:ProgramFiles\SqlCmd\sqlcmd.exe") |
  Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $goSqlcmd) { throw 'go-sqlcmd not found after choco install' }
$env:Path = (Split-Path $goSqlcmd) + ';' + $env:Path
if ($env:GITHUB_PATH) { Add-Content -Path $env:GITHUB_PATH -Value (Split-Path $goSqlcmd) }
Write-Output "go-sqlcmd: $goSqlcmd ($(& $goSqlcmd --version 2>&1 | Select-Object -First 1))"

# Named pipes on SQLEXPRESS (local only). go-sqlcmd can't use shared memory, and TCP stays off.
$inst = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Microsoft SQL Server\Instance Names\SQL').SQLEXPRESS
$np = "HKLM:\SOFTWARE\Microsoft\Microsoft SQL Server\$inst\MSSQLServer\SuperSocketNetLib\Np"
if ((Get-ItemProperty $np).Enabled -ne 1) { Set-ItemProperty $np -Name Enabled -Value 1; Restart-Service 'MSSQL$SQLEXPRESS' -Force }

# Windows firewall: let the NSG (locked to one IP) be the gate for web + smtp4dev UI
# CI: skipped - everything is reached from the runner itself (localhost).

# smtp4dev ships as a plain exe; run it at boot as SYSTEM, UI reachable from the Mac (NSG still limits to one IP)
$smtp = "$env:ProgramData\chocolatey\lib\smtp4dev\tools\Rnwood.Smtp4dev.exe"
if (-not (Test-Path $smtp)) { throw "smtp4dev exe not found at $smtp" }   # CI: fail early if the package layout changed
$action = New-ScheduledTaskAction -Execute $smtp -Argument '--urls=http://*:5000'
$trigger = New-ScheduledTaskTrigger -AtStartup
$settings = New-ScheduledTaskSettingsSet -ExecutionTimeLimit 0 -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1)
Register-ScheduledTask -TaskName smtp4dev -Action $action -Trigger $trigger -Settings $settings -User SYSTEM -RunLevel Highest -Force | Out-Null
Start-ScheduledTask -TaskName smtp4dev

# CI: 00-prereqs checks that SMTP is listening; give smtp4dev up to 60 s to come up.
$deadline = (Get-Date).AddSeconds(60)
while (-not (Test-NetConnection -ComputerName localhost -Port 25 -InformationLevel Quiet -WarningAction SilentlyContinue) -and (Get-Date) -lt $deadline) { Start-Sleep -Seconds 2 }

New-Item -ItemType Directory -Force C:\src, C:\uploads | Out-Null
Write-Output "Bootstrap complete: IIS, SQL Express, smtp4dev, git, sqlcmd, nuget, VS Build Tools."

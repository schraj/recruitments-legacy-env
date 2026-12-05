<#
.SYNOPSIS
  IIS site + app pool for RecruitmentWeb, folder ACLs, and SQL logins for the app-pool identity.

.DESCRIPTION
  - App pool "Recruitments": .NET CLR v4.0, Integrated pipeline, ApplicationPoolIdentity, 64-bit.
    Integrated works because Web.config already declares its modules under system.webServer (L148-152) with
    validateIntegratedModeConfiguration="false" (L144); 04-config.ps1 adds the one missing handler (Elmah).
    Classic would also run it (-PipelineMode Classic) but is not needed.
  - Site "Recruitments" on *:80 -> C:\src\Recruitments\RecruitmentWeb (in-place: the build outputs to
    RecruitmentWeb\bin, which is exactly the layout IIS needs). Default Web Site is stopped (it owns *:80).
  - Anonymous auth on, running as the pool identity; Forms auth is handled inside the app.
  - ACLs: Modify on C:\uploads and RecruitmentWeb\App_Data; Read/Execute on the site folder.
  - SQL: login [IIS APPPOOL\Recruitments], db_datareader/db_datawriter/EXECUTE in Recruitment, CATBERT and
    RATBERT. CATBERT access is needed for the cross-database views (no ownership chaining across DBs) and the
    role-provider procs.
  Idempotent.
#>
[CmdletBinding()]
param(
    [string]$SiteName = 'Recruitments',
    [string]$AppPoolName = 'Recruitments',
    [int]$Port = 80,
    [string]$RepoDir = 'C:\src\Recruitments',
    [string]$UploadsPath = 'C:\uploads',
    [ValidateSet('Integrated', 'Classic')] [string]$PipelineMode = 'Integrated',
    [string]$SqlInstance = '.\SQLEXPRESS',
    [string[]]$Databases = @('Recruitment', 'CATBERT', 'RATBERT'),
    [switch]$KeepDefaultWebSite
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '_lib.ps1')
Assert-Admin
Import-Module WebAdministration

$sitePath = Join-Path $RepoDir 'RecruitmentWeb'
if (-not (Test-Path (Join-Path $sitePath 'bin\RecruitmentWeb.dll'))) { throw "Build output missing in $sitePath\bin - run 01-build.ps1" }
if (-not (Test-Path (Join-Path $sitePath 'AppSettings.config'))) { throw "AppSettings.config missing - run 04-config.ps1" }

# Make sure ASP.NET 4 is registered with IIS (feature install normally does this)
if (-not (Get-WebGlobalModule -Name 'ManagedEngineV4.0_64bit' -ErrorAction SilentlyContinue)) {
    Write-Warn 'ManagedEngineV4.0_64bit module not registered; installing Web-Asp-Net45'
    Install-WindowsFeature Web-Asp-Net45 | Out-Null
}

Write-Step "App pool $AppPoolName"
$poolPath = "IIS:\AppPools\$AppPoolName"
if (-not (Test-Path $poolPath)) { New-WebAppPool -Name $AppPoolName | Out-Null; Write-Note 'created' }
Set-ItemProperty $poolPath -Name managedRuntimeVersion -Value 'v4.0'
Set-ItemProperty $poolPath -Name managedPipelineMode -Value $PipelineMode
Set-ItemProperty $poolPath -Name enable32BitAppOnWin64 -Value $false
Set-ItemProperty $poolPath -Name processModel.identityType -Value 'ApplicationPoolIdentity'
Set-ItemProperty $poolPath -Name processModel.loadUserProfile -Value $true
Write-Ok "v4.0 / $PipelineMode / ApplicationPoolIdentity"

Write-Step "Port $Port"
$def = Get-Website -Name 'Default Web Site' -ErrorAction SilentlyContinue
if ($def -and -not $KeepDefaultWebSite) {
    if ($def.State -ne 'Stopped') { Stop-Website -Name 'Default Web Site' }
    Set-ItemProperty 'IIS:\Sites\Default Web Site' -Name serverAutoStart -Value $false
    Write-Ok 'Default Web Site stopped (owns *:80)'
}

Write-Step "Site $SiteName -> $sitePath"
if (-not (Get-Website -Name $SiteName -ErrorAction SilentlyContinue)) {
    New-Website -Name $SiteName -Port $Port -IPAddress '*' -PhysicalPath $sitePath -ApplicationPool $AppPoolName | Out-Null
    Write-Note 'created'
} else {
    Set-ItemProperty "IIS:\Sites\$SiteName" -Name physicalPath -Value $sitePath
    Set-ItemProperty "IIS:\Sites\$SiteName" -Name applicationPool -Value $AppPoolName
}
Set-WebConfigurationProperty -PSPath 'MACHINE/WEBROOT/APPHOST' -Location $SiteName -Filter 'system.webServer/security/authentication/anonymousAuthentication' -Name enabled -Value $true
Set-WebConfigurationProperty -PSPath 'MACHINE/WEBROOT/APPHOST' -Location $SiteName -Filter 'system.webServer/security/authentication/anonymousAuthentication' -Name userName -Value ''
Write-Ok 'anonymous auth as pool identity'

Write-Step "Folder permissions for IIS AppPool\$AppPoolName"
$acct = "IIS AppPool\$AppPoolName"
$appData = Join-Path $sitePath 'App_Data'
foreach ($d in $UploadsPath, $appData) { if (-not (Test-Path $d)) { New-Item -ItemType Directory -Path $d | Out-Null } }
Invoke-Native icacls @($UploadsPath, '/grant', "${acct}:(OI)(CI)M", '/T', '/Q')
Invoke-Native icacls @($appData,     '/grant', "${acct}:(OI)(CI)M", '/T', '/Q')
Invoke-Native icacls @($sitePath,    '/grant', "${acct}:(OI)(CI)RX", '/Q')
Write-Ok "Modify: $UploadsPath, $appData ; ReadExecute: $sitePath"

Write-Step "SQL access for [$acct]"
$sql = New-Object System.Text.StringBuilder
[void]$sql.AppendLine("IF SUSER_ID(N'$acct') IS NULL CREATE LOGIN [$acct] FROM WINDOWS;")
foreach ($db in $Databases) {
    [void]$sql.AppendLine(@"
IF DB_ID(N'$db') IS NULL RAISERROR(N'Database $db missing - run 02/03 first', 16, 1);
EXEC(N'USE [$db];
IF USER_ID(N''$acct'') IS NULL CREATE USER [$acct] FOR LOGIN [$acct];
ALTER ROLE db_datareader ADD MEMBER [$acct];
ALTER ROLE db_datawriter ADD MEMBER [$acct];
GRANT EXECUTE TO [$acct];');
"@)
}
Invoke-RecSql -Server $SqlInstance -Query $sql.ToString() | Out-Null
Write-Ok "login + reader/writer/execute in $($Databases -join ', ')"

Write-Step "Start"
if ((Get-WebAppPoolState -Name $AppPoolName).Value -ne 'Started') { Start-WebAppPool -Name $AppPoolName } else { Restart-WebAppPool -Name $AppPoolName }
if ((Get-Website -Name $SiteName).State -ne 'Started') { Start-Website -Name $SiteName }
Write-Ok "pool + site started"

Write-Step "Warm-up (first hit compiles pages; can take ~30-60 s)"
foreach ($path in '/Default.aspx', '/viewPositions.aspx') {
    try {
        $r = Invoke-WebRequest -Uri ("http://localhost:{0}{1}" -f $Port, $path) -UseBasicParsing -TimeoutSec 180
        Write-Ok "$path -> $($r.StatusCode)"
    } catch {
        Write-Warn "$path -> $($_.Exception.Message)"
        Write-Note 'Open the URL in a browser on the VM (customErrors is Off, so the YSOD shows the real error) and check README "Known risks".'
    }
}
Write-Host "`nIIS ready. Next: fake-cas\Install-FakeCas.ps1, then 06-seed.ps1" -ForegroundColor Green

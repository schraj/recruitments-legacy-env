<#
  08-reset-all.ps1 - return the legacy app to the exact seeded state.
  Run before every run, so each one starts from the same data.
  Drops and rebuilds CATBERT, Recruitment and RATBERT, empties the uploads folder and the smtp4dev mailbox,
  re-grants the app pool's SQL access, reseeds, and runs the smoke test.
#>
[CmdletBinding()]
param(
    [string]$UploadsPath = 'C:\uploads',
    [string]$Smtp4devApi = 'http://localhost:5000/api/messages/*'
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '_lib.ps1')
Assert-Admin
Set-Location $PSScriptRoot

Write-Step 'Stopping site so nothing holds DB connections'
Import-Module WebAdministration
Stop-WebAppPool -Name Recruitments -ErrorAction SilentlyContinue

& .\02-catbert.ps1 -Recreate
& .\03-database.ps1 -Recreate

Write-Step "Emptying $UploadsPath"
Get-ChildItem $UploadsPath -File -ErrorAction SilentlyContinue | Remove-Item -Force
Write-Ok 'uploads empty'

Write-Step 'Clearing smtp4dev mailbox'
try { Invoke-RestMethod -Method Delete -Uri $Smtp4devApi | Out-Null; Write-Ok 'mailbox empty' }
catch { Write-Warn "could not clear smtp4dev: $($_.Exception.Message)" }

& .\05-iis.ps1          # re-grants SQL logins/users for the app pool in the new databases, restarts the site
& .\06-seed.ps1
& .\07-smoke.ps1

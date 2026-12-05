<#
.SYNOPSIS
  Create the fake CATBERT database (users, logins, units, roles) that Recruitments reads.

.DESCRIPTION
  Must run BEFORE 03-database.ps1: the Recruitment schema script creates views and procs that
  reference CATBERT.dbo.Users/Login/Unit/UserUnit by three-part name, so CATBERT has to exist
  (and be named exactly "CATBERT") first. See sql/catbert-schema.sql header for the object list
  and where in the source each one is used.

  Idempotent. -Recreate drops and rebuilds the database.
#>
[CmdletBinding()]
param(
    [string]$SqlInstance = '.\SQLEXPRESS',
    [string]$Database = 'CATBERT',       # do not change: hard-coded in Recruitment views/procs
    [switch]$Recreate
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '_lib.ps1')
Assert-Admin
$sqlDir = Join-Path $PSScriptRoot 'sql'

Write-Step "Database $Database on $SqlInstance"
if ($Recreate) {
    Invoke-RecSql -Server $SqlInstance -Query @"
IF DB_ID(N'$Database') IS NOT NULL BEGIN
  ALTER DATABASE [$Database] SET SINGLE_USER WITH ROLLBACK IMMEDIATE;
  DROP DATABASE [$Database];
END
"@ | Out-Null
    Write-Note "dropped $Database"
}
Invoke-RecSql -Server $SqlInstance -Query "IF DB_ID(N'$Database') IS NULL CREATE DATABASE [$Database];" | Out-Null
Write-Ok "$Database exists"

Write-Step "Schema (tables + role procs)"
Invoke-RecSql -Server $SqlInstance -Database $Database -InputFile (Join-Path $sqlDir 'catbert-schema.sql') | Out-Null
Write-Ok 'catbert-schema.sql applied'

Write-Step "Synthetic users, units, roles"
$report = Invoke-RecSql -Server $SqlInstance -Database $Database -InputFile (Join-Path $sqlDir 'catbert-seed.sql')
$report | ForEach-Object { Write-Host "      $_" }

Write-Step "Smoke: role proc as the app calls it"
$roles = Invoke-RecSql -Server $SqlInstance -Database $Database -Scalar -Query "SET NOCOUNT ON; EXEC dbo.usp_getRolesInAppByLoginID @AppName = N'Recruitment', @LoginID = N'admin01';"
Write-Ok ("admin01 -> " + (($roles | Where-Object { $_ -and $_.Trim() }) -join ', '))
Write-Host "`nCATBERT ready. Next: 03-database.ps1" -ForegroundColor Green

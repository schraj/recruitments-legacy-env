<#
.SYNOPSIS
  Create the Recruitment DB from the repo's own schema script, apply fixes and lookup data,
  and create the RATBERT (ELMAH) error-log DB.

.DESCRIPTION
  Order (each step depends on the previous):
    0. CATBERT must already exist (02-catbert.ps1): the schema's views/procs reference CATBERT.dbo.* by name.
    1. CREATE DATABASE Recruitment. The name is fixed: Web.config L23 sets NHibernate
       default_schema=Recruitment.dbo, so every NHibernate query is prefixed "Recruitment.dbo.".
    2. Recruitment.Sql\Create Scripts\CreateScheema.sql - the ONLY schema script in the repo (tables, procs,
       views, defaults, FKs in dependency order; no data). Applied once, with 8 batches filtered out:
         - usp_NotifyApplicants (SQLCLR, needs the Recruitment.DB assembly) + its 3 extended properties
         - usp_GetActivePositions / usp_GetPositionDetails / usp_InsertPosition / usp_UpdatePosition
           (stale: reference Positions.DepartmentFIS & HR_AreaCode, which the same script no longer creates;
            unused by the app)
       Then run with sqlcmd -b, so any other error stops the script.
    3. sql\recruitment-postschema.sql - vUsers + Email (NHibernate User mapping), CLR proc stub.
    4. sql\recruitment-lookups.sql    - reference data reconstructed from code literals.
    5. RATBERT + sql\ratbert-elmah.sql - ELMAH table/procs.
  Idempotent: step 2 is skipped when dbo.Positions already exists. -Recreate drops Recruitment and RATBERT first.
#>
[CmdletBinding()]
param(
    [string]$SqlInstance = '.\SQLEXPRESS',
    [string]$RepoDir = 'C:\src\Recruitments',
    [string]$Database = 'Recruitment',       # do not change: NHibernate default_schema=Recruitment.dbo
    [string]$ErrorLogDatabase = 'RATBERT',
    [switch]$Recreate
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '_lib.ps1')
Assert-Admin
$sqlDir = Join-Path $PSScriptRoot 'sql'

$schemaFile = Join-Path $RepoDir 'Recruitment.Sql\Create Scripts\CreateScheema.sql'
if (-not (Test-Path $schemaFile)) { throw "Schema script not found: $schemaFile (run 01-build.ps1 first)" }

Write-Step "Prerequisite: CATBERT"
$hasCatbert = Get-SqlScalar -Server $SqlInstance -Query "SELECT CASE WHEN DB_ID(N'CATBERT') IS NOT NULL AND OBJECT_ID(N'CATBERT.dbo.Login') IS NOT NULL THEN 1 ELSE 0 END;"
if ($hasCatbert -ne '1') { throw 'CATBERT database/objects missing. Run 02-catbert.ps1 first.' }
Write-Ok 'CATBERT present'

if ($Recreate) {
    Write-Step "Dropping $Database and $ErrorLogDatabase"
    foreach ($db in $Database, $ErrorLogDatabase) {
        Invoke-RecSql -Server $SqlInstance -Query "IF DB_ID(N'$db') IS NOT NULL BEGIN ALTER DATABASE [$db] SET SINGLE_USER WITH ROLLBACK IMMEDIATE; DROP DATABASE [$db]; END" | Out-Null
        Write-Note "dropped $db"
    }
}

Write-Step "Database $Database"
Invoke-RecSql -Server $SqlInstance -Query "IF DB_ID(N'$Database') IS NULL CREATE DATABASE [$Database];" | Out-Null
Write-Ok "$Database exists"

$hasSchema = Get-SqlScalar -Server $SqlInstance -Database $Database -Query "SELECT CASE WHEN OBJECT_ID(N'dbo.Positions', N'U') IS NULL THEN 0 ELSE 1 END;"
if ($hasSchema -eq '1') {
    Write-Note 'dbo.Positions exists - schema script already applied, skipping (use -Recreate to rebuild)'
} else {
    Write-Step "Schema: CreateScheema.sql (filtered)"
    $text = [IO.File]::ReadAllText($schemaFile)          # UTF-8 with BOM in the repo
    $skip = @(
        'EXTERNAL\s+NAME',
        "@level1name=N'usp_NotifyApplicants'",
        'CREATE\s+Procedure\s+\[dbo\]\.\[usp_(GetActivePositions|GetPositionDetails|InsertPosition|UpdatePosition)\]'
    )
    $kept = New-Object System.Collections.Generic.List[string]
    $skipped = 0
    foreach ($batch in (Split-SqlBatches $text)) {
        $hit = $skip | Where-Object { [regex]::IsMatch($batch, $_, 'IgnoreCase') } | Select-Object -First 1
        if ($hit) {
            $skipped++
            $m = [regex]::Match($batch, "CREATE\s+PROC\w*\s+\S+|@name=N'\w+'.*?@level1name=N'\w+'", 'IgnoreCase')
            Write-Note ("skip batch: {0}" -f $(if ($m.Success) { $m.Value } else { $hit }))
        } else { $kept.Add($batch) }
    }
    if ($skipped -ne 8) { Write-Warn "expected to skip 8 batches, skipped $skipped - the schema file may differ from commit 31ee882" }
    $filtered = Join-Path (Get-WorkDir) 'CreateSchema.filtered.sql'
    Write-Utf8NoBom $filtered ($kept -join "`r`nGO`r`n")
    Write-Note "filtered script: $filtered ($($kept.Count) batches)"
    Invoke-RecSql -Server $SqlInstance -Database $Database -InputFile $filtered | Out-Null
    Write-Ok 'schema applied'
}

Write-Step "Post-schema fixes"
Invoke-RecSql -Server $SqlInstance -Database $Database -InputFile (Join-Path $sqlDir 'recruitment-postschema.sql') | Out-Null
Write-Ok 'vUsers(+Email), usp_NotifyApplicants stub'

Write-Step "Lookup data"
Invoke-RecSql -Server $SqlInstance -Database $Database -InputFile (Join-Path $sqlDir 'recruitment-lookups.sql') | ForEach-Object { Write-Host "      $_" }

Write-Step "Error-log DB $ErrorLogDatabase (ELMAH)"
Invoke-RecSql -Server $SqlInstance -Query "IF DB_ID(N'$ErrorLogDatabase') IS NULL CREATE DATABASE [$ErrorLogDatabase];" | Out-Null
Invoke-RecSql -Server $SqlInstance -Database $ErrorLogDatabase -InputFile (Join-Path $sqlDir 'ratbert-elmah.sql') | Out-Null
Write-Ok 'ELMAH_Error + procs'

Write-Step "Verify every table/view the NHibernate mappings use"
$objects = 'Accounts','Applications','ChangeTracking','ChangedProperties','PositionCommittee','CurrentPosition','DepartmentMembers',
           'Education','Files','PosXDept','DeptXTheme','Gender','RecruitmentSrc','Ethnicity','FileTypes','vLogin','vUnit','ChangeTypes',
           'MemberTypes','SurveyXRecruitmentSrc','Templates','TemplateTypes','MessageTracking','Positions','PosXFileTypes','PosXSteps',
           'Profiles','References','RefFiles','Survey','vUsers','vUserUnit','ApplicationFiles'
$list = ($objects | ForEach-Object { "('$_')" }) -join ','
$missing = Invoke-RecSql -Server $SqlInstance -Database $Database -Scalar -Query "SET NOCOUNT ON; SELECT n FROM (VALUES $list) v(n) WHERE OBJECT_ID(N'dbo.[' + n + N']') IS NULL;"
$missing = @($missing | Where-Object { $_ -and $_.Trim() })
if ($missing.Count) { throw "Missing objects: $($missing -join ', ')" }
# Exercise the cross-database views with the exact columns NHibernate selects.
Invoke-RecSql -Server $SqlInstance -Database $Database -Query "SET NOCOUNT ON; SELECT TOP 1 UserID, FirstName, LastName, Email, EmployeeID, StudentID, Inactive, SID, UserKey FROM dbo.vUsers; SELECT TOP 1 LoginID, UserID FROM dbo.vLogin; SELECT TOP 1 FIS_Code, FullName, ShortName, PPS_Code, UnitID, SchoolCode FROM dbo.vUnit; SELECT TOP 1 UserID, FIS_Code FROM dbo.vUserUnit;" | Out-Null
Write-Ok "$($objects.Count) mapped objects present; CATBERT views resolve"
Write-Host "`nDatabases ready. Next: 04-config.ps1" -ForegroundColor Green

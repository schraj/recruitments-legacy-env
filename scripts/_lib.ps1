# _lib.ps1 - shared helpers, dot-sourced by the numbered scripts. Windows PowerShell 5.1 compatible.
# Not meant to be run directly.

function Assert-Admin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $p  = New-Object Security.Principal.WindowsPrincipal($id)
    if (-not $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw "Run this script from an elevated PowerShell (Run as Administrator)."
    }
}

function Write-Step([string]$Message) { Write-Host "==> $Message" -ForegroundColor Cyan }
function Write-Ok([string]$Message)   { Write-Host "    OK  $Message" -ForegroundColor Green }
function Write-Note([string]$Message) { Write-Host "    ..  $Message" -ForegroundColor Gray }
function Write-Warn([string]$Message) { Write-Host "    !!  $Message" -ForegroundColor Yellow }

function Get-WorkDir {
    $d = Join-Path $env:TEMP 'recruitments-setup'
    if (-not (Test-Path $d)) { New-Item -ItemType Directory -Path $d | Out-Null }
    return $d
}

function Write-Utf8NoBom([string]$Path, [string]$Text) {
    [IO.File]::WriteAllText($Path, $Text, (New-Object Text.UTF8Encoding($false)))
}

# go-sqlcmd can't use shared memory for '.\INSTANCE' (it times out on \\.\pipe\SQLLocal\...), and SQL Express
# ships with TCP off. Use the instance's named pipe instead (enabled by ../azure/bootstrap.ps1, local only).
# ADO.NET in the app keeps using '.\SQLEXPRESS' as is.
function ConvertTo-SqlcmdServer([string]$Server) {
    if ($Server -match '^(\.|\(local\)|localhost)\\(.+)$') { return 'np:\\.\pipe\MSSQL$' + $Matches[2] + '\sql\query' }
    if ($Server -match '^(\.|\(local\)|localhost)$')       { return 'np:\\.\pipe\sql\query' }
    return $Server
}

# Runs sqlcmd (go-sqlcmd) with Windows auth. Queries are written to a temp file and passed with -i,
# which sidesteps PowerShell 5.1's broken quoting of native-command arguments.
# Returns stdout lines; throws on a non-zero exit code (sqlcmd -b makes SQL errors non-zero).
function Invoke-RecSql {
    param(
        [Parameter(Mandatory)] [string]$Server,
        [string]$Database = 'master',
        [string]$Query,
        [string]$InputFile,
        [switch]$Scalar,          # no headers, trimmed columns
        [string]$Separator,       # column separator for -s
        [switch]$AllowFailure     # return output instead of throwing
    )
    if (-not $Query -and -not $InputFile) { throw "Invoke-RecSql: pass -Query or -InputFile" }
    if ($Query) {
        $InputFile = Join-Path (Get-WorkDir) ("q-{0}.sql" -f [guid]::NewGuid().ToString('N'))
        Write-Utf8NoBom $InputFile $Query
    }
    $argList = @('-S', (ConvertTo-SqlcmdServer $Server), '-E', '-C', '-b', '-d', $Database, '-i', $InputFile)
    if ($Scalar)    { $argList += @('-h', '-1', '-W') }
    if ($Separator) { $argList += @('-s', $Separator) }

    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'     # native stderr must not become a terminating error in PS 5.1
    try {
        $out = & sqlcmd @argList 2>&1 | ForEach-Object { "$_" }
        $code = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $prev
        if ($Query) { Remove-Item $InputFile -ErrorAction SilentlyContinue }
    }
    if ($code -ne 0 -and -not $AllowFailure) {
        throw ("sqlcmd failed (exit {0}) on {1}:`n{2}" -f $code, $(if ($Query) { 'inline query' } else { $InputFile }), ($out -join "`n"))
    }
    return $out
}

function Get-SqlScalar {
    param([Parameter(Mandatory)][string]$Server, [string]$Database = 'master', [Parameter(Mandatory)][string]$Query)
    $lines = Invoke-RecSql -Server $Server -Database $Database -Query ("SET NOCOUNT ON;`n" + $Query) -Scalar
    $vals = @($lines | Where-Object { $_ -and $_.Trim() -ne '' })
    if ($vals.Count -eq 0) { return $null }
    return $vals[0].Trim()
}

# Splits a T-SQL script into batches on lines consisting only of GO.
function Split-SqlBatches([string]$Text) {
    return [regex]::Split($Text, '(?im)^[ \t]*GO[ \t]*\r?$')
}

function Invoke-Native {
    # Runs a native exe, streams output, throws on non-zero exit. Stderr does not abort (PS 5.1 quirk).
    param([Parameter(Mandatory)][string]$FilePath, [string[]]$ArgumentList = @(), [int[]]$OkExitCodes = @(0))
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        & $FilePath @ArgumentList 2>&1 | ForEach-Object { Write-Host "      $_" }
        $code = $LASTEXITCODE
    } finally { $ErrorActionPreference = $prev }
    if ($OkExitCodes -notcontains $code) { throw "$FilePath exited with $code" }
}

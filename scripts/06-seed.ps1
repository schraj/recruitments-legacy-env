<#
.SYNOPSIS
  Load the SYNTHETIC scenario (06-seed.sql) and write a placeholder PDF for every seeded file record.

.DESCRIPTION
  The app stores uploads as <RecruitmentFilePath><FileID> with no extension (Recruitment.BLL/FileBLL.cs L46/L160)
  and merges/watermarks them with iTextSharp, so each Files row needs a real (if tiny) PDF on disk.
  This script generates one-page PDFs labelled "SYNTHETIC TEST DOCUMENT".
  Idempotent: SQL seeding is skipped when SYN-% positions exist; PDFs are only written when missing.
  -Reset deletes the synthetic rows (sql\seed-reset.sql) and their files, then reseeds.
#>
[CmdletBinding()]
param(
    [string]$SqlInstance = '.\SQLEXPRESS',
    [string]$Database = 'Recruitment',
    [string]$UploadsPath = 'C:\uploads',
    [switch]$Reset
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '_lib.ps1')
Assert-Admin

function New-PlaceholderPdf([string]$Path, [string[]]$Lines) {
    # Minimal valid PDF 1.4 (Helvetica, one page). ASCII only; byte offsets computed for the xref table.
    $clean = foreach ($l in $Lines) { ($l -replace '[^\x20-\x7E]', '?').Replace('\', '\\').Replace('(', '\(').Replace(')', '\)') }
    $content = "BT /F1 14 Tf 72 720 Td 20 TL`n" + (($clean | ForEach-Object { "($_) '" }) -join "`n") + "`nET"
    $objs = @(
        '<< /Type /Catalog /Pages 2 0 R >>',
        '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
        '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Contents 4 0 R /Resources << /Font << /F1 5 0 R >> >> >>',
        "<< /Length $($content.Length) >>`nstream`n$content`nendstream",
        '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>'
    )
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append("%PDF-1.4`n")
    $offsets = @()
    for ($i = 0; $i -lt $objs.Count; $i++) {
        $offsets += $sb.Length
        [void]$sb.Append("$($i + 1) 0 obj`n$($objs[$i])`nendobj`n")
    }
    $xref = $sb.Length
    [void]$sb.Append("xref`n0 $($objs.Count + 1)`n0000000000 65535 f `n")
    foreach ($o in $offsets) { [void]$sb.Append(('{0:D10} 00000 n ' -f $o) + "`n") }
    [void]$sb.Append("trailer`n<< /Size $($objs.Count + 1) /Root 1 0 R >>`nstartxref`n$xref`n%%EOF`n")
    [IO.File]::WriteAllBytes($Path, [Text.Encoding]::ASCII.GetBytes($sb.ToString()))
}

if (-not (Test-Path $UploadsPath)) { New-Item -ItemType Directory -Path $UploadsPath | Out-Null }

if ($Reset) {
    Write-Step 'Reset: removing synthetic scenario'
    $out = Invoke-RecSql -Server $SqlInstance -Database $Database -InputFile (Join-Path $PSScriptRoot 'sql\seed-reset.sql') -Scalar
    $n = 0
    foreach ($line in $out) {
        if ($line -match '^FILE\|(\d+)$') {
            $f = Join-Path $UploadsPath $Matches[1]
            if (Test-Path $f) { Remove-Item $f -Force; $n++ }
        }
    }
    Write-Ok "rows deleted; $n files removed from $UploadsPath"
}

Write-Step 'Seeding SYNTHETIC scenario (06-seed.sql)'
Invoke-RecSql -Server $SqlInstance -Database $Database -InputFile (Join-Path $PSScriptRoot '06-seed.sql') | ForEach-Object { Write-Host "      $_" }

Write-Step "Placeholder PDFs in $UploadsPath"
$rows = Invoke-RecSql -Server $SqlInstance -Database $Database -Scalar -Separator '|' -Query @"
SET NOCOUNT ON;
SELECT f.FileID, ft.FileType, f.FileName, ISNULL(f.Label, '')
FROM dbo.Files f JOIN dbo.FileTypes ft ON ft.FileTypeID = f.FileTypeID
WHERE CAST(f.Description AS nvarchar(100)) = N'SYNTHETIC seed file'
ORDER BY f.FileID;
"@
$written = 0; $total = 0
foreach ($r in $rows) {
    $parts = $r -split '\|'
    if ($parts.Count -lt 3 -or $parts[0] -notmatch '^\d+$') { continue }
    $total++
    $path = Join-Path $UploadsPath $parts[0]
    if (Test-Path $path) { continue }
    New-PlaceholderPdf -Path $path -Lines @(
        'SYNTHETIC TEST DOCUMENT - not a real person or position',
        "File type: $($parts[1])",
        "File name: $($parts[2])",
        "Label: $($parts[3])",
        "FileID: $($parts[0])",
        ('Generated {0:yyyy-MM-dd HH:mm} by 06-seed.ps1' -f (Get-Date))
    )
    $written++
}
Write-Ok "$total seeded file records; $written PDFs written"
Write-Host "`nSeed complete. Smoke test: README.md 'Smoke-test checklist' or .\07-smoke.ps1" -ForegroundColor Green

<#
.SYNOPSIS
  Liveness check, run after 00-06 and the fake CAS are up: confirms the environment is serving, not how the
  app behaves. Read-only apart from one applicant login form post. Prints PASS/FAIL per check;
  exit code = number of failures.

.DESCRIPTION
  Staff login goes through the fake CAS /cas/devlogin shortcut. Every page check requires HTTP 200 and no
  ASP.NET server error page.
#>
[CmdletBinding()]
param(
    [string]$BaseUrl = 'http://localhost',
    [string]$CasBase = 'https://cas.ucdavis.edu/cas',
    [string]$SqlInstance = '.\SQLEXPRESS',
    [string]$ApplicantPassword = 'Passw0rd!',
    [string]$Smtp4devUrl = 'http://localhost:5000'
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '_lib.ps1')
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$results = New-Object System.Collections.Generic.List[object]
function Record([string]$Name, [bool]$Ok, [string]$Detail) {
    $results.Add([pscustomobject]@{ Result = $(if ($Ok) { 'PASS' } else { 'FAIL' }); Check = $Name; Detail = $Detail })
    $c = if ($Ok) { 'Green' } else { 'Red' }
    Write-Host ("{0}  {1}  {2}" -f $(if ($Ok) { 'PASS' } else { 'FAIL' }), $Name, $Detail) -ForegroundColor $c
}
function Fetch([string]$Url, $Session) {
    try {
        $r = Invoke-WebRequest -Uri $Url -WebSession $Session -UseBasicParsing -MaximumRedirection 10 -TimeoutSec 180
        return [pscustomobject]@{ Status = [int]$r.StatusCode; Url = $r.BaseResponse.ResponseUri.AbsoluteUri; Body = $r.Content }
    } catch {
        $resp = $_.Exception.Response
        $body = ''
        if ($resp) { try { $body = (New-Object IO.StreamReader($resp.GetResponseStream())).ReadToEnd() } catch { } }
        return [pscustomobject]@{ Status = $(if ($resp) { [int]$resp.StatusCode } else { 0 }); Url = $(if ($resp) { $resp.ResponseUri.AbsoluteUri } else { $Url }); Body = "$body $($_.Exception.Message)" }
    }
}
function Check([string]$Name, $Page, [string]$Expect, [string]$UrlLike) {
    $ok = $Page.Status -eq 200
    $why = "HTTP $($Page.Status) at $($Page.Url)"
    if ($ok -and $Page.Body -match "Server Error in '/' Application|Runtime Error") { $ok = $false; $why += ' ; server error page' }
    if ($ok -and $Expect -and $Page.Body -notmatch $Expect) { $ok = $false; $why += " ; missing /$Expect/" }
    if ($ok -and $UrlLike -and $Page.Url -notmatch $UrlLike) { $ok = $false; $why += " ; final URL not /$UrlLike/" }
    if (-not $ok -and $Page.Body -match '<title>([^<]{0,200})') { $why += " ; title: $($Matches[1].Trim())" }
    Record $Name $ok $why
}

$titles = @(Invoke-RecSql -Server $SqlInstance -Database 'Recruitment' -Scalar -Query "SET NOCOUNT ON; SELECT PositionTitle FROM dbo.Positions WHERE PositionNumber LIKE 'SYN-%';" |
    Where-Object { $_ -and $_.Trim() } | ForEach-Object { $_.Trim() })
if (-not $titles.Count) { throw 'Seed data missing (no SYN-% positions). Run 06-seed.ps1.' }
$anyTitle = ($titles | ForEach-Object { [regex]::Escape($_) }) -join '|'

Write-Step 'Site'
$anon = New-Object Microsoft.PowerShell.Commands.WebRequestSession
Check 'site answers'                              (Fetch "$BaseUrl/Default.aspx" $anon) $null $null
Check 'public page lists seeded data'             (Fetch "$BaseUrl/viewPositions.aspx" $anon) $anyTitle $null

Write-Step 'Logins'
$s = New-Object Microsoft.PowerShell.Commands.WebRequestSession
$p = Fetch ("{0}/devlogin?username=admin01&returnUrl={1}&app={2}" -f $CasBase, [Uri]::EscapeDataString('/Authorized/AdminIndex.aspx'), [Uri]::EscapeDataString($BaseUrl)) $s
Check 'staff login works'                         $p $null 'AdminIndex'

$s = New-Object Microsoft.PowerShell.Commands.WebRequestSession
$returnUrl = '%2fApplicant%2fViewApplicationsInProgress.aspx'
$login = Fetch "$BaseUrl/login.aspx?ReturnUrl=$returnUrl" $s
$form = @{}
foreach ($mt in [regex]::Matches($login.Body, '<input[^>]+>')) {
    $tag = $mt.Value
    $name = if ($tag -match 'name="([^"]+)"') { $Matches[1] } else { $null }
    if (-not $name) { continue }
    $val = if ($tag -match 'value="([^"]*)"') { [System.Net.WebUtility]::HtmlDecode($Matches[1]) } else { '' }
    if ($tag -match 'type="hidden"') { $form[$name] = $val }
    elseif ($name -like '*$UserName') { $form[$name] = 'lee.applicant@example.com' }
    elseif ($name -like '*$Password') { $form[$name] = $ApplicantPassword }
    elseif ($name -like '*$LoginButton') { $form[$name] = $val }
}
if (($form.Keys | Where-Object { $_ -like '*$UserName' }) -and ($form.Keys | Where-Object { $_ -like '*$LoginButton' })) {
    try {
        $r = Invoke-WebRequest -Uri "$BaseUrl/login.aspx?ReturnUrl=$returnUrl" -Method Post -Body $form -WebSession $s -UseBasicParsing -MaximumRedirection 10 -TimeoutSec 120
        Check 'user login works' ([pscustomobject]@{ Status = [int]$r.StatusCode; Url = $r.BaseResponse.ResponseUri.AbsoluteUri; Body = $r.Content }) $null 'ViewApplicationsInProgress'
    } catch { Record 'user login works' $false $_.Exception.Message }
} else {
    Record 'user login works' $false 'could not find the login form fields on login.aspx'
}

Write-Step 'Services'
Check 'fake CAS answers'                          (Fetch "$CasBase/login" $anon) $null $null
try { $r = Invoke-WebRequest -Uri "$Smtp4devUrl/api/messages" -UseBasicParsing -TimeoutSec 10; Record 'mail sink answers' ($r.StatusCode -eq 200) "HTTP $($r.StatusCode)" }
catch { Record 'mail sink answers' $false $_.Exception.Message }

$fail = @($results | Where-Object { $_.Result -eq 'FAIL' }).Count
Write-Host ("`n{0} checks, {1} failed" -f $results.Count, $fail) -ForegroundColor $(if ($fail) { 'Yellow' } else { 'Green' })
exit $fail

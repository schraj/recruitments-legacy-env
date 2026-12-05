<#
.SYNOPSIS
  DEV-ONLY fake CAS server (CAS 1.0 /validate + CAS 2.0 /serviceValidate) for the Recruitments app.
  Lets a tester "log in" as any login ID without a password. Never expose beyond the test VM/NSG.

.DESCRIPTION
  Why this exists: RecruitmentWeb/login.aspx.cs hard-codes  STR_CAS_URL = "https://cas.ucdavis.edu/cas/"  (L20).
  The page redirects the browser to  <CAS>login?service=<url>  (L168); CAS sends the browser back with
  ?ticket=...; the page then calls  <CAS>validate?ticket=..&service=..  server-side with WebClient (L131)
  and expects the CAS 1.0 body  "yes\n<loginid>\n"  (L134-137), then FormsAuthentication.SetAuthCookie(loginid).
  Install-FakeCas.ps1 points cas.ucdavis.edu at this machine (hosts file) and binds a locally-trusted
  certificate to :443, so the app code is unchanged.

  Endpoints (all under /cas/):
    GET  login?service=URL            user picker (users.json + free text)
    POST login                        issue ST- ticket, 302 to service?ticket=ST-...
    GET  login?service=URL&username=X auto-issue (scriptable)
    GET  validate?ticket=&service=    CAS 1.0: "yes\nX\n" | "no\n\n"
    GET  serviceValidate, p3/serviceValidate   CAS 2.0/3.0 XML
    GET  logout[?service=|url=]       clears nothing (stateless), shows/redirects
    GET  devlogin?username=X&returnUrl=/Authorized/AdminIndex.aspx&app=http://<host>
         Shortcut for testers who cannot make their browser resolve cas.ucdavis.edu: builds the same service
         URL login.aspx would have built, issues a ticket and redirects to the app. Open it via https://<VM-IP>/cas/devlogin...
  Tickets are single-use and expire after 5 minutes.
#>
[CmdletBinding()]
param(
    [string]$Prefix = 'https://+:443/cas/',
    [string]$UsersFile,         # default: users.json next to this script
    [string]$LogFile,           # default: fake-cas.log next to this script
    [switch]$StrictService      # reject validate when service differs from the one the ticket was issued for
)
$ErrorActionPreference = 'Stop'
# PS 5.1 leaves $PSScriptRoot empty in param defaults under `powershell -File` (how the startup task runs it)
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
if (-not $UsersFile) { $UsersFile = Join-Path $here 'users.json' }
if (-not $LogFile)   { $LogFile   = Join-Path $here 'fake-cas.log' }

Add-Type -AssemblyName System.Web
$users = @()
if (Test-Path $UsersFile) { $users = @(Get-Content $UsersFile -Raw | ConvertFrom-Json | ForEach-Object { $_ }) }
$tickets = @{}

function Log([string]$m) {
    $line = '{0:yyyy-MM-dd HH:mm:ss} {1}' -f (Get-Date), $m
    Write-Host $line
    try { Add-Content -Path $LogFile -Value $line } catch { }
}
function Enc([string]$s) { return [System.Net.WebUtility]::HtmlEncode($s) }

function Send-Text($ctx, [int]$status, [string]$contentType, [string]$body) {
    $bytes = [Text.Encoding]::UTF8.GetBytes($body)
    $ctx.Response.StatusCode = $status
    $ctx.Response.ContentType = $contentType
    $ctx.Response.Headers['Cache-Control'] = 'no-store'
    $ctx.Response.ContentLength64 = $bytes.Length
    $ctx.Response.OutputStream.Write($bytes, 0, $bytes.Length)
    $ctx.Response.OutputStream.Close()
}
function Send-Redirect($ctx, [string]$url) {
    $ctx.Response.StatusCode = 302
    $ctx.Response.RedirectLocation = $url
    $ctx.Response.Close()
}
function New-Ticket([string]$user, [string]$service) {
    $t = 'ST-' + [guid]::NewGuid().ToString('N')
    $tickets[$t] = @{ User = $user; Service = $service; Created = Get-Date }
    return $t
}
function Add-Ticket([string]$service, [string]$ticket) {
    $sep = if ($service.Contains('?')) { '&' } else { '?' }
    return $service + $sep + 'ticket=' + [Uri]::EscapeDataString($ticket)
}
function Use-Ticket([string]$ticket, [string]$service) {
    # returns the user or $null; tickets are single-use
    if (-not $ticket -or -not $tickets.ContainsKey($ticket)) { return $null }
    $t = $tickets[$ticket]; $tickets.Remove($ticket)
    if (((Get-Date) - $t.Created).TotalMinutes -gt 5) { Log "ticket $ticket expired"; return $null }
    if ($service -and $t.Service -and ($service -ne $t.Service)) {
        Log "service mismatch: issued for '$($t.Service)' validated with '$service'"
        if ($StrictService) { return $null }
    }
    return $t.User
}
function Read-Form($req) {
    $sr = New-Object IO.StreamReader($req.InputStream, $req.ContentEncoding)
    $body = $sr.ReadToEnd(); $sr.Close()
    return [System.Web.HttpUtility]::ParseQueryString($body)
}

function Get-LoginPage([string]$service) {
    $rows = foreach ($u in $users) {
        "<tr><td><form method='post' action='/cas/login' style='margin:0'><input type='hidden' name='service' value='$(Enc $service)'/>" +
        "<input type='hidden' name='username' value='$(Enc $u.login)'/><button type='submit'>$(Enc $u.login)</button></form></td>" +
        "<td>$(Enc $u.name)</td><td>$(Enc $u.what)</td></tr>"
    }
    $svcNote = if ($service) { "Service: <code>$(Enc $service)</code>" } else { "<b>No service parameter.</b> Open the app's login.aspx (or use /cas/devlogin) so CAS knows where to send you back." }
    return @"
<!doctype html><html><head><meta charset='utf-8'><title>FAKE CAS (dev only)</title>
<style>body{font-family:Segoe UI,Arial,sans-serif;margin:2em;max-width:70em}td,th{padding:.3em .6em;border-bottom:1px solid #ddd;text-align:left}
.banner{background:#b00;color:#fff;padding:.6em 1em;font-weight:bold}</style></head><body>
<div class='banner'>FAKE CAS - local test environment only. No passwords. Synthetic users.</div>
<p>$svcNote</p>
<table><tr><th>Log in as</th><th>Name</th><th>What to expect</th></tr>
$($rows -join "`n")
</table>
<h3>Any other login ID</h3>
<form method='post' action='/cas/login'><input type='hidden' name='service' value='$(Enc $service)'/>
<input name='username' placeholder='login id'/> <button type='submit'>Log in</button></form>
</body></html>
"@
}

$listener = New-Object System.Net.HttpListener
$listener.Prefixes.Add($Prefix)
$listener.Start()
Log "Fake CAS listening on $Prefix (Ctrl+C to stop)"

try {
    while ($listener.IsListening) {
        $async = $listener.BeginGetContext($null, $null)
        while (-not $async.AsyncWaitHandle.WaitOne(500)) { }   # poll so Ctrl+C works
        $ctx = $listener.EndGetContext($async)
        $req = $ctx.Request
        try {
            $path = $req.Url.AbsolutePath.TrimEnd('/').ToLowerInvariant()
            $q = $req.QueryString
            Log ("{0} {1} from {2}" -f $req.HttpMethod, $req.Url.PathAndQuery, $req.RemoteEndPoint)
            switch -Regex ($path) {
                '^/cas/login$' {
                    if ($req.HttpMethod -eq 'POST') {
                        $f = Read-Form $req
                        $user = $f['username']; $service = $f['service']
                    } else {
                        $user = $q['username']; $service = $q['service']
                    }
                    if ($user -and $service) {
                        $user = $user.Trim()
                        $t = New-Ticket $user $service
                        Log "issued $t for '$user'"
                        Send-Redirect $ctx (Add-Ticket $service $t)
                    } else {
                        Send-Text $ctx 200 'text/html; charset=utf-8' (Get-LoginPage $service)
                    }
                    break
                }
                '^/cas/devlogin$' {
                    $user = $q['username']; $ret = $q['returnUrl']; $app = $q['app']
                    if (-not $app) { $app = 'http://localhost' }
                    if (-not $ret) { $ret = '/Authorized/AdminIndex.aspx' }
                    if (-not $user) { Send-Text $ctx 400 'text/plain' "usage: /cas/devlogin?username=admin01&returnUrl=/Authorized/AdminIndex.aspx&app=http://<app-host>"; break }
                    # Same shape login.aspx.cs builds (L108-125): <scheme://host/login.aspx>?ReturnURL=<decoded value>
                    $service = $app.TrimEnd('/') + '/login.aspx?ReturnURL=' + $ret
                    $t = New-Ticket $user.Trim() $service
                    Log "devlogin issued $t for '$user' -> $service"
                    Send-Redirect $ctx (Add-Ticket $service $t)
                    break
                }
                '^/cas/validate$' {
                    $u = Use-Ticket $q['ticket'] $q['service']
                    if ($u) { Log "validate OK $u"; Send-Text $ctx 200 'text/plain' "yes`n$u`n" }
                    else    { Log 'validate FAIL'; Send-Text $ctx 200 'text/plain' "no`n`n" }
                    break
                }
                '^/cas/(p3/)?servicevalidate$' {
                    $u = Use-Ticket $q['ticket'] $q['service']
                    if ($u) {
                        $xml = "<cas:serviceResponse xmlns:cas='http://www.yale.edu/tp/cas'><cas:authenticationSuccess><cas:user>$(Enc $u)</cas:user></cas:authenticationSuccess></cas:serviceResponse>"
                    } else {
                        $xml = "<cas:serviceResponse xmlns:cas='http://www.yale.edu/tp/cas'><cas:authenticationFailure code='INVALID_TICKET'>Ticket not recognized</cas:authenticationFailure></cas:serviceResponse>"
                    }
                    Send-Text $ctx 200 'application/xml; charset=utf-8' $xml
                    break
                }
                '^/cas/logout$' {
                    $dest = if ($q['service']) { $q['service'] } else { $q['url'] }
                    if ($dest) { Send-Redirect $ctx $dest } else { Send-Text $ctx 200 'text/html' '<p>Fake CAS: logged out (nothing to clear).</p>' }
                    break
                }
                default { Send-Text $ctx 404 'text/plain' 'fake CAS: not found' }
            }
        } catch {
            Log "ERROR $($_.Exception.Message)"
            try { Send-Text $ctx 500 'text/plain' "fake CAS error: $($_.Exception.Message)" } catch { }
        }
    }
} finally {
    $listener.Stop(); $listener.Close()
    Log 'stopped'
}

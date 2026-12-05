<#
.SYNOPSIS
  Rewrite RecruitmentWeb\Web.config for this VM and write the external AppSettings.config.

.DESCRIPTION
  Always starts from the pristine committed file (saved once as Web.config.orig), so re-running is
  safe and never stacks edits. Changes (all line refs are to the committed RecruitmentWeb/Web.config):

   L28-32  connectionStrings MainDB / CATBERT / RATBERT -> local SQL Express, Integrated Security
           (the IIS app-pool identity gets DB access in 05-iis.ps1). MainDB also feeds NHibernate
           (connection.connection_string_name, L20), Enterprise Library (L14) and the membership provider.
   L33-39  system.net/mailSettings smtp.ucdavis.edu -> localhost:25 (smtp4dev). Every mail path in the app uses
           new SmtpClient() with these defaults (MessageGateway, PositionBLL, App.aspx.cs, UploadReference, ...).
   L69     elmah/errorMail smtpServer -> localhost (module itself is commented out, L138).
   L40     appSettings file="AppSettings.config": that file is not in the repo (values marked [External]);
           we write it with local values. Keys in it override the inline ones.
   L15-27  hibernate-configuration: adds proxyfactory.factory_class explicitly (NHibernate 2.1 requires one; the
           committed NHibernate.dll embeds this same class name as its default, so this is belt-and-braces).
   new     runtime/assemblyBinding: System.Web.Extensions(.Design) 1.0.0.0-3.5.0.0 -> 4.0.0.0. The committed
           AjaxControlToolkit 1.0.10618 is compiled against ASP.NET AJAX 1.0 (System.Web.Extensions 1.0.61025) and
           L128 registers the 3.5 assembly; neither exists on a .NET-4-only server.
   L143-   system.webServer/handlers: Elmah Errors.axd for Integrated pipeline (only registered under
           system.web/httpHandlers, L131-133, which Integrated mode ignores).
  Nothing else (auth, role/membership providers, pages) is touched.
#>
[CmdletBinding()]
param(
    [string]$RepoDir = 'C:\src\Recruitments',
    [string]$SqlInstance = '.\SQLEXPRESS',
    [string]$SmtpHost = 'localhost',
    [int]$SmtpPort = 25,
    [string]$UploadsPath = 'C:\uploads\',            # MUST end with '\': code does FilePath + fileID (FileBLL.cs L160)
    [string]$SiteBaseUrl = 'http://localhost/',
    [string]$MailFrom = 'recruitments-noreply@example.edu',
    [string]$AdminMail = 'recruitments-admin@example.edu',
    [switch]$Revert
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '_lib.ps1')
Assert-Admin

$webDir = Join-Path $RepoDir 'RecruitmentWeb'
$webConfig = Join-Path $webDir 'Web.config'
$orig = "$webConfig.orig"
$appSettingsFile = Join-Path $webDir 'AppSettings.config'
if (-not (Test-Path $webConfig)) { throw "Not found: $webConfig" }

if (-not (Test-Path $orig)) { Copy-Item $webConfig $orig; Write-Note "saved pristine copy: $orig" }
if ($Revert) {
    Copy-Item $orig $webConfig -Force
    Remove-Item $appSettingsFile -ErrorAction SilentlyContinue
    Write-Ok 'Web.config restored from .orig; AppSettings.config removed'
    return
}
if (-not $UploadsPath.EndsWith('\')) { $UploadsPath += '\' }

Write-Step "Rewriting $webConfig"
[xml]$x = [IO.File]::ReadAllText($orig)
$cfg = $x.configuration

function Get-OrAdd([System.Xml.XmlNode]$parent, [string]$name) {
    $n = $parent.SelectSingleNode($name)
    if (-not $n) { $n = $parent.OwnerDocument.CreateElement($name); [void]$parent.AppendChild($n) }
    return $n
}

# -- connection strings
$cs = @{
    'MainDB'  = "Data Source=$SqlInstance;Initial Catalog=Recruitment;Integrated Security=True"
    'CATBERT' = "Data Source=$SqlInstance;Initial Catalog=CATBERT;Integrated Security=True"
    'RATBERT' = "Data Source=$SqlInstance;Initial Catalog=RATBERT;Integrated Security=True"
}
foreach ($add in $cfg.connectionStrings.add) {
    if ($cs.ContainsKey($add.name)) { $add.connectionString = $cs[$add.name]; Write-Ok "connectionString $($add.name)" }
}
foreach ($k in $cs.Keys) { if (-not ($cfg.connectionStrings.add | Where-Object { $_.name -eq $k })) { throw "connection string $k not found in Web.config" } }

# -- SMTP
$smtp = $cfg.SelectSingleNode('system.net/mailSettings/smtp')
$smtp.SetAttribute('deliveryMethod', 'Network')
$smtp.SetAttribute('from', $MailFrom)
$net = $smtp.SelectSingleNode('network')
$net.SetAttribute('host', $SmtpHost)
$net.SetAttribute('port', "$SmtpPort")
$net.SetAttribute('defaultCredentials', 'false')
Write-Ok "SMTP -> ${SmtpHost}:$SmtpPort"

$errorMail = $cfg.SelectSingleNode('elmah/errorMail')
if ($errorMail) { $errorMail.SetAttribute('smtpServer', $SmtpHost); $errorMail.SetAttribute('from', $MailFrom); $errorMail.SetAttribute('to', $AdminMail) }

# -- NHibernate proxy factory (namespaced section)
$nhNs = 'urn:nhibernate-configuration-2.2'
$nsm = New-Object System.Xml.XmlNamespaceManager($x.NameTable)
$nsm.AddNamespace('nh', $nhNs)
$sf = $x.SelectSingleNode('/configuration/nh:hibernate-configuration/nh:session-factory', $nsm)
if (-not $sf) { throw 'hibernate-configuration/session-factory not found' }
if (-not $sf.SelectSingleNode("nh:property[@name='proxyfactory.factory_class']", $nsm)) {
    $p = $x.CreateElement('property', $nhNs)
    $p.SetAttribute('name', 'proxyfactory.factory_class')
    $p.InnerText = 'NHibernate.ProxyGenerators.CastleDynamicProxy.ProxyFactoryFactory, NHibernate.ProxyGenerators.CastleDynamicProxy'
    $mapping = $sf.SelectSingleNode('nh:mapping', $nsm)
    [void]$sf.InsertBefore($p, $mapping)     # properties must precede <mapping>
    Write-Ok 'NHibernate proxyfactory.factory_class'
}

# -- assembly binding redirects for ASP.NET AJAX 1.0 / 3.5 -> 4.0
$asmNs = 'urn:schemas-microsoft-com:asm.v1'
$runtime = Get-OrAdd $cfg 'runtime'
$ab = $runtime.SelectSingleNode("*[local-name()='assemblyBinding']")
if (-not $ab) { $ab = $x.CreateElement('assemblyBinding', $asmNs); [void]$runtime.AppendChild($ab) }
foreach ($asm in 'System.Web.Extensions', 'System.Web.Extensions.Design') {
    $exists = $ab.SelectNodes("*[local-name()='dependentAssembly']/*[local-name()='assemblyIdentity'][@name='$asm']")
    if ($exists.Count) { continue }
    $da = $x.CreateElement('dependentAssembly', $asmNs)
    $ai = $x.CreateElement('assemblyIdentity', $asmNs); $ai.SetAttribute('name', $asm); $ai.SetAttribute('publicKeyToken', '31bf3856ad364e35')
    $br = $x.CreateElement('bindingRedirect', $asmNs); $br.SetAttribute('oldVersion', '1.0.0.0-3.5.0.0'); $br.SetAttribute('newVersion', '4.0.0.0')
    [void]$da.AppendChild($ai); [void]$da.AppendChild($br); [void]$ab.AppendChild($da)
}
Write-Ok 'bindingRedirect System.Web.Extensions(.Design) -> 4.0.0.0'

# -- Elmah handler for Integrated mode
$handlers = $cfg.SelectSingleNode('system.webServer/handlers')
if (-not ($handlers.SelectSingleNode("add[@name='Elmah']"))) {
    $h = $x.CreateElement('add')
    $h.SetAttribute('name', 'Elmah'); $h.SetAttribute('verb', 'POST,GET,HEAD'); $h.SetAttribute('path', 'Authorized/Errors.axd')
    $h.SetAttribute('type', 'Elmah.ErrorLogPageFactory, Elmah'); $h.SetAttribute('preCondition', 'integratedMode')
    [void]$handlers.AppendChild($h)
    Write-Ok 'Elmah handler (integrated)'
}

# -- save (UTF-8 with BOM, like the original)
$settings = New-Object System.Xml.XmlWriterSettings
$settings.Indent = $true
$settings.Encoding = New-Object System.Text.UTF8Encoding($true)
$w = [System.Xml.XmlWriter]::Create($webConfig, $settings)
try { $x.Save($w) } finally { $w.Close() }
Write-Ok "saved $webConfig"

# -- external AppSettings.config (the [External] values)
Write-Step "Writing $appSettingsFile"
$values = [ordered]@{
    'RecruitmentFilePath'      = $UploadsPath           # uploads live as <path><FileID>, no extension
    'emailFromEmail'           = $MailFrom              # From: address for app mail (must be a valid address)
    'ErrorFromEmail'           = $MailFrom
    'ErrorAdminEmail'          = $AdminMail
    'AppMailTo'                = $AdminMail             # app-level notification recipient
    'emailDomainUserName'      = 'unused-local'
    'emailUserName'            = 'unused-local'
    'emailPassword'            = 'unused-local'
    'CatbertHash'              = 'unused-local'
    'LogOutPage'               = $SiteBaseUrl
    'CatbertUserService'       = 'about:blank'          # Authorized/ManageUsers.aspx iframes the real CATBERT UI; not available locally
    'CatOps.catbertwebservice' = 'http://localhost/catbert-not-available'
}
$sb = New-Object System.Text.StringBuilder
[void]$sb.AppendLine('<?xml version="1.0" encoding="utf-8"?>')
[void]$sb.AppendLine('<!-- Local-dev values written by 04-config.ps1. Not in source control. -->')
[void]$sb.AppendLine('<appSettings>')
foreach ($k in $values.Keys) {
    $v = [Security.SecurityElement]::Escape([string]$values[$k])
    [void]$sb.AppendLine("  <add key=`"$k`" value=`"$v`" />")
}
[void]$sb.AppendLine('</appSettings>')
Write-Utf8NoBom $appSettingsFile $sb.ToString()
Write-Ok "$($values.Count) keys"

# -- folders the app writes to
foreach ($d in $UploadsPath.TrimEnd('\'), (Join-Path $webDir 'App_Data')) {
    if (-not (Test-Path $d)) { New-Item -ItemType Directory -Path $d | Out-Null; Write-Ok "created $d" }
}

# sanity: re-parse
[xml](Get-Content $webConfig -Raw) | Out-Null
[xml](Get-Content $appSettingsFile -Raw) | Out-Null
Write-Host "`nConfig written. Next: 05-iis.ps1 (diff: git -C $RepoDir diff -- RecruitmentWeb/Web.config)" -ForegroundColor Green

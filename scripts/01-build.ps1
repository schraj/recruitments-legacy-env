<#
.SYNOPSIS
  Clone ucdavis/Recruitments and build RecruitmentWeb (and only the projects it references).

.DESCRIPTION
  Facts this script is built on (see README "Build facts"):
   - Build RecruitmentWeb\RecruitmentWeb.csproj directly, NOT RecruitmentSolution.sln. The .sln also
     contains an SSRS .rptproj, two .sqlproj and a test project that Build Tools cannot/need not build.
   - RecruitmentWeb targets v4.0; its project references Recruitment.Core/Data/BLL/Providers target v3.5.
   - No NuGet. All third-party DLLs are committed: ..\Bin\*.dll (HintPath) and CAESOps.dll at
     ..\Recruitment.Web\Bin\CAESOps.dll (old duplicate project folder; only that DLL is used).
   - Recruitment.Core references EnterpriseLibrary.Validation with no HintPath -> /p:ReferencePath=<repo>\Bin.
   - RecruitmentWeb.csproj imports a hard-coded ...\VisualStudio\v10.0\WebApplications\Microsoft.WebApplication.targets
     -> we drop a one-line shim at that path that imports the VS 2022 (v17.0) targets.
   - licenses.licx is an EmbeddedResource -> needs lc.exe from the .NET Framework 4.8 SDK component.
   - Missing v4.0/v3.5 targeting packs are handled with the official Microsoft.NETFramework.ReferenceAssemblies.net40 /
     .net35 NuGet packages, injected via CustomBeforeMicrosoftCommonTargets. The app is NOT retargeted.

  Idempotent: re-running re-uses the clone, packages and shim, and rebuilds.
#>
[CmdletBinding()]
param(
    [string]$RepoUrl = 'https://github.com/ucdavis/Recruitments.git',
    [string]$Commit = '31ee8826a09bb038e68071ad43d3cc35d56a73be',   # master HEAD, 2016-09-15 (repo is frozen)
    [string]$RepoDir = 'C:\src\Recruitments',
    [string]$Configuration = 'Debug',
    [string]$ToolsDir = 'C:\tools\recruitments',
    [string]$RefAsmVersion = '1.0.3',
    [bool]$InstallMissingVsComponents = $true,
    # Fallback only: swap the committed AjaxControlToolkit 1.0.10618 (built for ASP.NET AJAX 1.0) for the
    # .NET 4 build 4.1.60919 if pages fail with ToolkitScriptManager / System.Web.Extensions errors.
    [switch]$UseAjaxToolkit41
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '_lib.ps1')
Assert-Admin

# ---------------------------------------------------------------- 1. source
Write-Step "Source: $RepoUrl @ $Commit -> $RepoDir"
if (-not (Test-Path (Join-Path $RepoDir '.git'))) {
    Invoke-Native git @('clone', $RepoUrl, $RepoDir)
}
$head = (& git -C $RepoDir rev-parse HEAD).Trim()
if ($head -ne $Commit) {
    $dirty = & git -C $RepoDir status --porcelain --untracked-files=no
    if ($dirty) {
        Write-Warn "HEAD is $head (expected $Commit) and tracked files are modified; leaving checkout alone."
    } else {
        Invoke-Native git @('-C', $RepoDir, 'fetch', 'origin')
        Invoke-Native git @('-C', $RepoDir, 'checkout', '--detach', $Commit)
    }
}
Write-Ok "HEAD $((& git -C $RepoDir rev-parse --short HEAD).Trim())"

$webProj = Join-Path $RepoDir 'RecruitmentWeb\RecruitmentWeb.csproj'
if (-not (Test-Path $webProj)) { throw "Not found: $webProj" }

# ---------------------------------------------------------------- 2. MSBuild
Write-Step "Locate MSBuild (VS 2022 Build Tools)"
$vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
$vsPath = & $vswhere -latest -products * -requires Microsoft.Component.MSBuild -property installationPath
if (-not $vsPath) { throw 'MSBuild not found via vswhere.' }
$msbuild = Join-Path $vsPath 'MSBuild\Current\Bin\MSBuild.exe'
if (-not (Test-Path $msbuild)) { throw "Missing $msbuild" }
Write-Ok $msbuild

# ---------------------------------------------------------------- 3. Web targets shim (v10.0 -> v17.0)
Write-Step "WebApplication targets shim"
$webTargets17 = Join-Path $vsPath 'MSBuild\Microsoft\VisualStudio\v17.0\WebApplications\Microsoft.WebApplication.targets'
if (-not (Test-Path $webTargets17)) { throw "Missing $webTargets17 - is the WebBuildTools workload installed?" }
$shim = Join-Path $vsPath 'MSBuild\Microsoft\VisualStudio\v10.0\WebApplications\Microsoft.WebApplication.targets'
$shimText = @"
<?xml version="1.0" encoding="utf-8"?>
<!-- Shim written by recruitments 01-build.ps1: RecruitmentWeb.csproj hard-codes the VS2010 (v10.0) path. -->
<Project xmlns="http://schemas.microsoft.com/developer/msbuild/2003">
  <Import Project="$webTargets17" />
</Project>
"@
if ((Test-Path $shim) -and -not ((Get-Content $shim -Raw) -match 'recruitments 01-build')) {
    Write-Note "Existing non-shim file at $shim left untouched"
} else {
    New-Item -ItemType Directory -Force -Path (Split-Path $shim) | Out-Null
    Write-Utf8NoBom $shim $shimText
    Write-Ok $shim
}

# ---------------------------------------------------------------- 4. lc.exe (licenses.licx)
Write-Step "License compiler (lc.exe) for licenses.licx"
$lc = Get-ChildItem (Join-Path ${env:ProgramFiles(x86)} 'Microsoft SDKs\Windows') -Recurse -Filter lc.exe -ErrorAction SilentlyContinue | Select-Object -First 1
if (-not $lc) {
    if ($InstallMissingVsComponents) {
        Write-Note 'lc.exe missing; adding Microsoft.Net.Component.4.8.SDK to Build Tools (several minutes)'
        $setup = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\setup.exe'
        $p = Start-Process -FilePath $setup -Wait -PassThru -ArgumentList @('modify', '--installPath', "`"$vsPath`"", '--add', 'Microsoft.Net.Component.4.8.SDK', '--quiet', '--norestart', '--nocache')
        if ($p.ExitCode -notin 0, 3010) { throw "VS installer exited $($p.ExitCode)" }
        $lc = Get-ChildItem (Join-Path ${env:ProgramFiles(x86)} 'Microsoft SDKs\Windows') -Recurse -Filter lc.exe -ErrorAction SilentlyContinue | Select-Object -First 1
    }
    if (-not $lc) { throw 'lc.exe still missing. Add the ".NET Framework 4.8 SDK" component (Microsoft.Net.Component.4.8.SDK) to Build Tools.' }
}
Write-Ok $lc.FullName

# ---------------------------------------------------------------- 5. reference assemblies (net35 + net40)
Write-Step "Reference assemblies via NuGet (no retargeting)"
$pkgDir = Join-Path $ToolsDir 'packages'
New-Item -ItemType Directory -Force -Path $pkgDir | Out-Null
$imports = @()
foreach ($tfm in 'net35', 'net40') {
    $id = "Microsoft.NETFramework.ReferenceAssemblies.$tfm"
    $targets = Join-Path $pkgDir "$id.$RefAsmVersion\build\$id.targets"
    if (-not (Test-Path $targets)) {
        Invoke-Native nuget @('install', $id, '-Version', $RefAsmVersion, '-OutputDirectory', $pkgDir, '-NonInteractive')
    }
    if (-not (Test-Path $targets)) { throw "Package targets not found: $targets" }
    $imports += "  <Import Project=`"$targets`" />"
    Write-Ok "$id $RefAsmVersion"
}
# Each package's .targets is conditioned on its own TargetFrameworkVersion, so one file serves both TFMs.
$refTargets = Join-Path $ToolsDir 'refasm.targets'
# CustomBeforeMicrosoftCommonTargets loads before common targets default TargetFrameworkIdentifier, and these old
# csproj files only set TargetFrameworkVersion, so the packages' conditions would never match. Default it here first.
$tfi = "  <PropertyGroup><TargetFrameworkIdentifier Condition=`"'`$(TargetFrameworkIdentifier)' == ''`">.NETFramework</TargetFrameworkIdentifier></PropertyGroup>"
Write-Utf8NoBom $refTargets ("<Project xmlns=`"http://schemas.microsoft.com/developer/msbuild/2003`">`r`n" + $tfi + "`r`n" + ($imports -join "`r`n") + "`r`n</Project>`r`n")
Write-Ok $refTargets

# ---------------------------------------------------------------- 6. optional AjaxControlToolkit swap
if ($UseAjaxToolkit41) {
    Write-Step "Fallback: AjaxControlToolkit 4.1.60919 (net40) in place of committed 1.0.10618"
    $actDll = Join-Path $pkgDir 'AjaxControlToolkit.4.1.60919\lib\40\AjaxControlToolkit.dll'
    if (-not (Test-Path $actDll)) { Invoke-Native nuget @('install', 'AjaxControlToolkit', '-Version', '4.1.60919', '-OutputDirectory', $pkgDir, '-NonInteractive') }
    $committed = Join-Path $RepoDir 'Bin\AjaxControlToolkit.dll'
    $backup = "$committed.1.0.10618.orig"
    if (-not (Test-Path $backup)) { Copy-Item $committed $backup }
    Copy-Item $actDll $committed -Force
    Write-Ok "replaced $committed (backup: $backup). 'git -C $RepoDir checkout -- Bin/AjaxControlToolkit.dll' reverts."
}

# ---------------------------------------------------------------- 7. build
Write-Step "MSBuild $webProj ($Configuration)"
$logDir = Join-Path $ToolsDir 'logs'
New-Item -ItemType Directory -Force -Path $logDir | Out-Null
$log = Join-Path $logDir ("build-{0:yyyyMMdd-HHmmss}.log" -f (Get-Date))
$msbArgs = @(
    $webProj,
    '/t:Build',
    "/p:Configuration=$Configuration",
    '/p:Platform=AnyCPU',
    '/p:VisualStudioVersion=17.0',
    "/p:ReferencePath=$(Join-Path $RepoDir 'Bin')",            # no trailing backslash (would escape the quote)
    "/p:CustomBeforeMicrosoftCommonTargets=$refTargets",
    # v3.5 projects with .resx (Recruitment.Data\NHQueries.resx) would otherwise run GenerateResource in the CLR2
    # task host, which needs the .NET 3.5 runtime (not installed) -> MSB4216. In-proc is fine for string-only resx.
    '/p:GenerateResourceMSBuildRuntime=CurrentRuntime',
    "/p:LCToolPath=$(Split-Path $lc.FullName)",                 # licenses.licx -> the lc.exe found above
    '/m', '/nr:false', '/v:minimal',
    "/flp:LogFile=$log;Verbosity=normal"
)
Invoke-Native $msbuild $msbArgs
Write-Ok "build log: $log"

# ---------------------------------------------------------------- 8. verify output
Write-Step "Verify RecruitmentWeb\bin"
$bin = Join-Path $RepoDir 'RecruitmentWeb\bin'
$expected = @(
    'RecruitmentWeb.dll', 'CAESDO.Recruitment.Core.dll', 'CAESDO.Recruitment.Data.dll', 'CAESDO.Recruitment.BLL.dll',
    'CAESDO.Recruitment.Providers.dll', 'CAESOps.dll', 'NHibernate.dll', 'NHibernate.Linq.dll',
    'NHibernate.ProxyGenerators.CastleDynamicProxy.dll', 'Castle.Core.dll', 'Castle.DynamicProxy2.dll', 'Iesi.Collections.dll',
    'log4net.dll', 'Elmah.dll', 'AjaxControlToolkit.dll', 'FreeTextBox.dll', 'itextsharp.dll',
    'Microsoft.Practices.EnterpriseLibrary.Common.dll', 'Microsoft.Practices.EnterpriseLibrary.Data.dll',
    'Microsoft.Practices.EnterpriseLibrary.Validation.dll'
)
$missing = @()
foreach ($dll in $expected) {
    if (Test-Path (Join-Path $bin $dll)) { continue }
    $src = @((Join-Path $RepoDir "Bin\$dll"), (Join-Path $RepoDir "Recruitment.Web\Bin\$dll")) | Where-Object { Test-Path $_ } | Select-Object -First 1
    if ($src) { Copy-Item $src $bin; Write-Warn "$dll was not copied by the build; copied from $src" }
    else { $missing += $dll }
}
if ($missing) { throw "Missing from ${bin}: $($missing -join ', ')" }
Write-Ok "$($expected.Count) assemblies present in $bin"

# EntLib 3.0 needs Microsoft.Practices.ObjectBuilder 1.0.51206.0, which the original devs had in the GAC (EntLib installer)
# and the repo never committed. Without it every role check (CAESDORoleProvider -> EntLib Data) throws -> HTTP 500.
# No official package has this version; this community re-upload carries Microsoft's original binary. Pinned by hash,
# and we verify the Authenticode signer and strong-name signature (the CLR skips the latter for full-trust apps).
Write-Step "Microsoft.Practices.ObjectBuilder 1.0.51206.0 (EntLib 3.0 dependency, not in repo)"
$obSha = '0378F63073BD5AD7A8334F2D42AB73B98E98E4162654C17D192E104418A8189F'
$obTarget = Join-Path $bin 'Microsoft.Practices.ObjectBuilder.dll'
if (-not ((Test-Path $obTarget) -and (Get-FileHash $obTarget).Hash -eq $obSha)) {
    $obDir = Join-Path $ToolsDir 'packages'
    Invoke-Native nuget @('install', 'Cquential.Microsoft.Practices.ObjectBuilder', '-Version', '1.0.51206', '-OutputDirectory', $obDir, '-NonInteractive')
    $obDll = Join-Path $obDir 'Cquential.Microsoft.Practices.ObjectBuilder.1.0.51206\lib\net35\Microsoft.Practices.ObjectBuilder.dll'
    if ((Get-FileHash $obDll).Hash -ne $obSha) { throw "ObjectBuilder hash mismatch: $obDll" }
    $sig = Get-AuthenticodeSignature $obDll
    if ($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Subject -notmatch '^CN=Microsoft Corporation,') { throw "ObjectBuilder Authenticode check failed: $($sig.Status) $($sig.SignerCertificate.Subject)" }
    $sn = Get-ChildItem 'C:\Program Files (x86)\Microsoft SDKs\Windows' -Recurse -Filter sn.exe -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($sn) { Invoke-Native $sn.FullName @('-q', '-vf', $obDll) } else { Write-Warn 'sn.exe not found; strong-name signature not verified' }
    Copy-Item $obDll $obTarget -Force
}
Write-Ok 'ObjectBuilder present (hash + Microsoft signature verified)'
Write-Host "`nBuild complete. Next: 02-catbert.ps1" -ForegroundColor Green

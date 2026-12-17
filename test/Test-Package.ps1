<#
.SYNOPSIS
    Runs the capframex package through the cases upstream asked for and asserts the result.
.DESCRIPTION
    Meant for a throwaway VM, Windows Sandbox (see New-SandboxConfig.ps1) or a GitHub-hosted
    Windows runner (update.yml runs it before publishing). It installs software and changes
    the machine; do not run it on a machine you care about. Under GitHub Actions it exits
    with code 1 if any check failed.

      0. Report which prerequisites are missing before the first install: the VC++ 2015-2022
         runtimes (x64 and x86, which the bundle downloads) and the .NET Desktop Runtime
         (a package dependency). Only missing ones exercise the missing-prerequisite path.
      1. Fresh install, including the .NET runtime dependency; all prerequisites present
         afterwards.
      2. CapFrameX running: install --force and uninstall must stop with a message and
         leave the running app alone.
      3. Repair with --force on the same version: a deleted CapFrameX.exe must come back.
      4. Uninstall: bundle and hidden MSI entry, program files and both Vulkan layer
         registrations (64-bit and 32-bit view) must be gone.
      5. Install an older package (built here from this package with the previous
         release's values), then upgrade to the current one.
      6. Install the older package over the newer installation: it must skip, not downgrade.
      7. Uninstall again (now through the older package's script).
.PARAMETER Source
    Folder with the built capframex .nupkg and the nuspec (the repository root).
.PARAMETER OldVersion
    Previous release used for the upgrade and downgrade cases. Bundle version, ZIP URL,
    SHA-256 and .NET major version must belong together.
#>
param(
    [string]$Source = 'C:\pkg',
    [string]$OldVersion = '1.9.2.4',
    [string]$OldUrl = 'https://github.com/CXWorld/CapFrameX/releases/download/v1.9.2/release_1.9.2_installer.zip',
    [string]$OldChecksum = '35f707f5764112eaa81376c4fd0dcdd23a5bef22e5b11eb1e2f24427d1116b2c',
    [int]$OldDotNetMajor = 10,
    [int]$Retries = 3
)

$ErrorActionPreference = 'Stop'
$script:failed = 0
$community  = 'https://community.chocolatey.org/api/v2/'
$bundleName = 'CapFrameX Capture and Analysis Tool'
$installDir = 'C:\Program Files\CapFrameX'
$exePath    = Join-Path $installDir 'CapFrameX.exe'
$nuspecRaw  = Get-Content (Join-Path $Source 'capframex.nuspec') -Raw
$current    = ([xml]$nuspecRaw).package.metadata.version
$dotnetMajor = [int][regex]::Match($nuspecRaw, 'dotnet-(\d+)\.0-desktopruntime').Groups[1].Value

function Assert($label, [bool]$ok) {
    if ($ok) { Write-Host "  [ OK ] $label" -ForegroundColor Green }
    else     { Write-Host "  [FAIL] $label" -ForegroundColor Red; $script:failed++ }
}
function Note($t) { Write-Host "  $t" -ForegroundColor Yellow }
function Step($t) { Write-Host "`n=== $t ===" -ForegroundColor Cyan }

# $true while any MSI or WiX Burn bundle holds the global installer mutex.
function Test-InstallerBusy {
    try { $m = [Threading.Mutex]::OpenExisting('Global\_MSIExecute'); $m.Dispose(); return $true }
    catch [Threading.WaitHandleCannotBeOpenedException] { return $false }
    catch [UnauthorizedAccessException]                 { return $true }
    catch                                               { return $false }
}

# The mutex is released between transactions, so one free reading proves nothing.
function Wait-InstallerIdle([int]$StableSec = 20, [int]$TimeoutSec = 600) {
    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    $freeSince = $null
    while ($true) {
        if (Test-InstallerBusy) { $freeSince = $null }
        elseif (-not $freeSince) { $freeSince = Get-Date }
        elseif (((Get-Date) - $freeSince).TotalSeconds -ge $StableSec) { return $true }
        if ((Get-Date) -ge $deadline) { Note "Windows Installer still busy after $TimeoutSec s, continuing anyway."; return $false }
        Start-Sleep -Seconds 3
    }
}

function Test-ChocoSuccess([int]$Code) { $Code -eq 0 -or $Code -eq 3010 }

# choco output goes to the host, so only the exit code lands on the pipeline.
function Invoke-Choco([string[]]$ChocoArgs, [int]$Tries = $Retries) {
    for ($i = 1; $i -le $Tries; $i++) {
        Wait-InstallerIdle | Out-Null
        & choco @ChocoArgs | Out-Host
        $code = $LASTEXITCODE
        if (Test-ChocoSuccess $code) { return $code }
        if ($i -lt $Tries) { Note "Attempt $i failed (exit code $code), retrying in 45 s..."; Start-Sleep 45 }
    }
    return $code
}

# PowerShell unrolls a function's output, so a single result arrives as a plain object, not as
# a one-element array; and in Windows PowerShell 5.1 a single [pscustomobject] has no .Count.
# Hence every call site below wraps these helpers in @().
function Get-UninstallEntries {
    Get-ItemProperty @(
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*'
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
    ) -ErrorAction SilentlyContinue | Where-Object { $_.DisplayName -like 'CapFrameX*' }
}
function Get-BundleEntries { @(Get-UninstallEntries | Where-Object { $_.DisplayName -eq $bundleName }) }
function Get-MsiEntries    { @(Get-UninstallEntries | Where-Object { $_.DisplayName -like "$bundleName *" }) }

# Value names under HKLM\SOFTWARE\Khronos\Vulkan\ImplicitLayers in one registry view.
function Get-VulkanLayers([Microsoft.Win32.RegistryView]$View) {
    $base = [Microsoft.Win32.RegistryKey]::OpenBaseKey('LocalMachine', $View)
    try {
        $key = $base.OpenSubKey('SOFTWARE\Khronos\Vulkan\ImplicitLayers')
        if (-not $key) { return @() }
        try { return @($key.GetValueNames() | Where-Object { $_ -match 'cfx_osd_vklayer' }) }
        finally { $key.Dispose() }
    } finally { $base.Dispose() }
}

# VC++ 2015-2022 runtime, detected through the key the bundle's own check reads
# (HKLM\SOFTWARE\Microsoft\VisualStudio\14.0\VC\Runtimes\<arch>, Installed = 1), in either
# registry view. Returns its version, or $null if it is missing.
function Get-VCRuntime([string]$Arch) {
    foreach ($view in 'Registry64', 'Registry32') {
        $base = [Microsoft.Win32.RegistryKey]::OpenBaseKey('LocalMachine', $view)
        try {
            $key = $base.OpenSubKey("SOFTWARE\Microsoft\VisualStudio\14.0\VC\Runtimes\$Arch")
            if (-not $key) { continue }
            try {
                if ($key.GetValue('Installed') -eq 1) {
                    $version = $key.GetValue('Version')
                    if ($version) { return $version } else { return 'installed' }
                }
            } finally { $key.Dispose() }
        } finally { $base.Dispose() }
    }
    return $null
}

# Installed x64 .NET Desktop Runtime versions of one major version, e.g. 11.0.1.
function Get-DesktopRuntimes([int]$Major) {
    $dir = Join-Path $env:ProgramFiles 'dotnet\shared\Microsoft.WindowsDesktop.App'
    if (-not (Test-Path $dir)) { return @() }
    @(Get-ChildItem $dir -Directory | Where-Object { $_.Name -like "$Major.*" } | ForEach-Object { $_.Name })
}

function Get-Prerequisites {
    [ordered]@{
        'Visual C++ 2015-2022 runtime x64'           = Get-VCRuntime 'x64'
        'Visual C++ 2015-2022 runtime x86'           = Get-VCRuntime 'x86'
        ".NET $dotnetMajor Desktop Runtime x64" = (@(Get-DesktopRuntimes $dotnetMajor) -join ', ')
    }
}

function Assert-Installed([string]$Version) {
    $bundles = @(Get-BundleEntries)
    Assert "exactly one bundle entry '$bundleName'" ($bundles.Count -eq 1)
    $bundles | ForEach-Object { Note "-> bundle $($_.DisplayVersion)  |  $($_.UninstallString)" }
    Assert "bundle DisplayVersion is $Version" ($bundles.Count -eq 1 -and $bundles[0].DisplayVersion -eq $Version)
    $msis = @(Get-MsiEntries)
    $msis | ForEach-Object { Note "-> MSI    $($_.DisplayName)  |  $($_.DisplayVersion)" }
    Assert 'exactly one hidden MSI entry' ($msis.Count -eq 1)
    Assert "CapFrameX.exe in $installDir" (Test-Path $exePath)

    $x64 = @(Get-VulkanLayers 'Registry64')
    $x86 = @(Get-VulkanLayers 'Registry32')
    $x64 + $x86 | ForEach-Object { Note "Vulkan layer: $_" }
    # 1.9.2 named the manifest cfx_osd_vklayer_v1.json, 1.9.3 dropped the suffix. After an
    # upgrade the old name must be gone, hence exactly one per view.
    Assert 'one Vulkan layer registration in the 64-bit view, pointing at vulkan\' ($x64.Count -eq 1 -and $x64[0] -match '\\vulkan\\cfx_osd_vklayer(_v\d+)?\.json$')
    Assert 'one Vulkan layer registration in the 32-bit view, pointing at vulkan\x86\' ($x86.Count -eq 1 -and $x86[0] -match '\\vulkan\\x86\\cfx_osd_vklayer(_v\d+)?\.json$')
    Assert 'CapFrameX was not started by setup' ($null -eq (Get-Process CapFrameX -ErrorAction SilentlyContinue))
}

function Assert-Removed {
    Assert 'bundle entry removed' (@(Get-BundleEntries).Count -eq 0)
    Assert 'hidden MSI entry removed' (@(Get-MsiEntries).Count -eq 0)
    Assert 'CapFrameX.exe removed' (-not (Test-Path $exePath))
    Assert 'Vulkan layer registration removed (64-bit view)' (@(Get-VulkanLayers 'Registry64').Count -eq 0)
    Assert 'Vulkan layer registration removed (32-bit view)' (@(Get-VulkanLayers 'Registry32').Count -eq 0)
}

function Show-ChocoLogTail {
    $log = 'C:\ProgramData\chocolatey\logs\chocolatey.log'
    if (Test-Path $log) { Note 'Last lines of chocolatey.log:'; Get-Content $log -Tail 25 | ForEach-Object { "    $_" } }
}

# Same scripts, previous release's values. The source folder is mapped read-only.
function New-OldPackage {
    $dir = Join-Path $env:TEMP 'capframex-old'
    Remove-Item $dir -Recurse -Force -ErrorAction SilentlyContinue
    New-Item -ItemType Directory -Path $dir | Out-Null
    Copy-Item (Join-Path $Source 'capframex.nuspec') $dir
    Copy-Item (Join-Path $Source 'tools') $dir -Recurse

    $nuspecPath = Join-Path $dir 'capframex.nuspec'
    $nuspec = Get-Content $nuspecPath -Raw
    $nuspec = $nuspec -replace '(?<=<version>)[^<]+', $OldVersion
    $nuspec = $nuspec -replace '(?<=<dependency id=")dotnet-\d+\.0-desktopruntime(?=")', "dotnet-$OldDotNetMajor.0-desktopruntime"
    $nuspec = $nuspec -replace '(?<=<dependency id="dotnet-\d+\.0-desktopruntime" version=")[^"]+', "$OldDotNetMajor.0.0"
    Set-Content $nuspecPath $nuspec -Encoding UTF8

    $installPath = Join-Path $dir 'tools\chocolateyinstall.ps1'
    $install = Get-Content $installPath -Raw
    $install = $install -replace "(?m)(?<=^\s*url64bit\s*=\s*')[^']+", $OldUrl
    $install = $install -replace "(?m)(?<=^\s*checksum64\s*=\s*')[^']+", $OldChecksum
    $install = $install -replace "(?m)(?<=^\`$bundleVersion\s*=\s*')[^']+", $OldVersion
    Set-Content $installPath $install -Encoding UTF8

    & choco pack $nuspecPath --output-directory $dir | Out-Host
    if (-not (Test-Path (Join-Path $dir "capframex.$OldVersion.nupkg"))) { throw 'Building the older test package failed.' }
    return $dir
}

Step 'Provide Chocolatey'
if (-not (Get-Command choco -ErrorAction SilentlyContinue)) {
    Set-ExecutionPolicy Bypass -Scope Process -Force
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    Invoke-Expression ((New-Object Net.WebClient).DownloadString('https://community.chocolatey.org/install.ps1'))
    $env:PATH += ";$env:ALLUSERSPROFILE\chocolatey\bin"
}
choco --version
Note "Package under test: $current, older package: $OldVersion"

# ------------------------------------------------------------------ 0 ---
Step '0 - Prerequisites before the first install'
$prereqBefore = Get-Prerequisites
foreach ($name in @($prereqBefore.Keys)) {
    if ($prereqBefore[$name]) { Note "$name already present ($($prereqBefore[$name])): the missing-prerequisite path is not exercised for it." }
    else { Write-Host "  $name missing: step 1 has to install it." }
}

# ------------------------------------------------------------------ 1 ---
Step '1 - Fresh install with dependencies'
$code = Invoke-Choco @('install', 'capframex', "--version=$current", "--source=$Source;$community", '-y', '--no-progress')
Assert "choco install exit code 0/3010 (was $code)" (Test-ChocoSuccess $code)
if (-not (Test-ChocoSuccess $code)) { Show-ChocoLogTail }
Assert-Installed $current
$installed = choco list --limit-output
Assert '.NET Desktop Runtime installed as dependency' (@($installed | Where-Object { $_ -match '^dotnet-\d+\.0-desktopruntime\|' }).Count -gt 0)
$prereqAfter = Get-Prerequisites
foreach ($name in @($prereqAfter.Keys)) {
    Assert "$name present ($($prereqAfter[$name]))" ([bool]$prereqAfter[$name])
}
# The .NET runtime packages depend on vcredist140, so Chocolatey usually installs the VC++
# runtimes before the bundle runs, and the bundle's own VC++ download is skipped.
$vcPackage = @($installed | Where-Object { $_ -match '^vcredist140\|' })
if ($vcPackage.Count) { Note "VC++ runtimes come from the Chocolatey package $($vcPackage[0] -replace '\|', ' ') (dependency of the .NET runtime package), not from the bundle's own download." }

# ------------------------------------------------------------------ 2 ---
Step '2 - CapFrameX running: package must stop, not kill it'
$app = $null
if (Test-Path $exePath) {
    Start-Process -FilePath $exePath -WorkingDirectory $installDir
    for ($i = 0; $i -lt 60 -and -not $app; $i++) { Start-Sleep 1; $app = Get-Process CapFrameX -ErrorAction SilentlyContinue }
}
Assert 'CapFrameX started for the test' ($null -ne $app)
if ($app) {
    $pid0 = @($app)[0].Id
    $code = Invoke-Choco @('install', 'capframex', "--source=$Source", '--force', '--ignore-dependencies', '-y', '--no-progress') -Tries 1
    Assert "install --force fails while CapFrameX runs (exit code $code)" (-not (Test-ChocoSuccess $code))
    Assert 'CapFrameX still running, same process' ($null -ne (Get-Process -Id $pid0 -ErrorAction SilentlyContinue))

    $code = Invoke-Choco @('uninstall', 'capframex', '-y', '--no-progress') -Tries 1
    Assert "uninstall fails while CapFrameX runs (exit code $code)" (-not (Test-ChocoSuccess $code))
    Assert 'CapFrameX still running, same process' ($null -ne (Get-Process -Id $pid0 -ErrorAction SilentlyContinue))
    Assert 'CapFrameX still installed' (@(Get-BundleEntries).Count -eq 1)

    # Test machine only: nothing to lose here.
    Get-Process CapFrameX -ErrorAction SilentlyContinue | Stop-Process -Force
    Start-Sleep 3
}

# ------------------------------------------------------------------ 3 ---
Step '3 - Repair with --force (same version)'
# Run with /quiet alone, an installed bundle changes nothing, so the deleted file only comes
# back if the package really repairs.
Remove-Item -LiteralPath $exePath -Force -ErrorAction SilentlyContinue
Assert 'CapFrameX.exe deleted for the repair test' (-not (Test-Path $exePath))
$code = Invoke-Choco @('install', 'capframex', "--source=$Source", '--force', '--ignore-dependencies', '-y', '--no-progress')
Assert "choco install --force exit code 0/3010 (was $code)" (Test-ChocoSuccess $code)
if (-not (Test-ChocoSuccess $code)) { Show-ChocoLogTail }
Assert 'CapFrameX.exe restored by the repair' (Test-Path $exePath)
Assert-Installed $current

# ------------------------------------------------------------------ 4 ---
Step '4 - Uninstall'
$code = Invoke-Choco @('uninstall', 'capframex', '-y', '--no-progress')
Assert "choco uninstall exit code 0/3010 (was $code)" (Test-ChocoSuccess $code)
if (-not (Test-ChocoSuccess $code)) { Show-ChocoLogTail }
Assert-Removed

# ------------------------------------------------------------------ 5 ---
Step "5 - Install $OldVersion, then upgrade to $current"
$oldSource = New-OldPackage
$code = Invoke-Choco @('install', 'capframex', "--version=$OldVersion", "--source=$oldSource;$community", '-y', '--no-progress')
Assert "choco install $OldVersion exit code 0/3010 (was $code)" (Test-ChocoSuccess $code)
if (-not (Test-ChocoSuccess $code)) { Show-ChocoLogTail }
Assert-Installed $OldVersion

$code = Invoke-Choco @('upgrade', 'capframex', "--version=$current", "--source=$Source;$community", '-y', '--no-progress')
Assert "choco upgrade exit code 0/3010 (was $code)" (Test-ChocoSuccess $code)
if (-not (Test-ChocoSuccess $code)) { Show-ChocoLogTail }
Assert-Installed $current

# ------------------------------------------------------------------ 6 ---
Step "6 - Older package ($OldVersion) over installed $current"
$code = Invoke-Choco @('upgrade', 'capframex', "--version=$OldVersion", '--allow-downgrade', "--source=$oldSource", '--ignore-dependencies', '-y', '--no-progress')
Assert "choco exit code 0/3010 (was $code)" (Test-ChocoSuccess $code)
$bundles = @(Get-BundleEntries)
Assert "installation not downgraded, still $current" ($bundles.Count -eq 1 -and $bundles[0].DisplayVersion -eq $current)
Note "Chocolatey now records: $(choco list capframex --limit-output)"

# ------------------------------------------------------------------ 7 ---
Step '7 - Uninstall (older package script, newer installation)'
$code = Invoke-Choco @('uninstall', 'capframex', '-y', '--no-progress')
Assert "choco uninstall exit code 0/3010 (was $code)" (Test-ChocoSuccess $code)
if (-not (Test-ChocoSuccess $code)) { Show-ChocoLogTail }
Assert-Removed

Step 'Result'
$missingBefore = @($prereqBefore.Keys | Where-Object { -not $prereqBefore[$_] })
$presentBefore = @($prereqBefore.Keys | Where-Object { $prereqBefore[$_] })
if ($missingBefore.Count) { Write-Host "  Missing before the test, installed by it: $($missingBefore -join '; ')" }
if ($presentBefore.Count) { Note "Already present before the test (path not exercised): $($presentBefore -join '; ')" }
if ($script:failed -eq 0) { Write-Host 'ALL CHECKS PASSED' -ForegroundColor Green }
else { Write-Host "$($script:failed) CHECK(S) FAILED" -ForegroundColor Red }
# In CI the exit code decides whether the workflow goes on to publish. In Windows Sandbox
# (Run-Test.cmd with -NoExit) the window stays open for reading instead.
if ($env:GITHUB_ACTIONS -eq 'true') { exit [int]($script:failed -gt 0) }
Write-Host "`nIn Windows Sandbox the window stays open; closing the sandbox discards everything."

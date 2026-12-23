$ErrorActionPreference = 'Stop'

$toolsDir = Split-Path -Parent $MyInvocation.MyCommand.Definition
. (Join-Path $toolsDir 'helpers.ps1')

if (-not (Get-OSArchitectureWidth 64) -or $env:chocolateyForceX86 -eq 'true') {
  throw 'CapFrameX requires a 64-bit installation of Windows.'
}

# The bundle version this package installs: the DisplayVersion of the bundle's uninstall
# entry (version/Version.txt upstream). The MSI uses a different scheme (1.9.3002).
$bundleVersion = '1.9.3.3'

# Since 1.9.2 the bundle allows downgrades on purpose (the in-app updater relies on it), so
# setup would silently replace a newer version. Skip if the same or a newer one is there.
$installed = Get-CapFrameXBundle |
  ForEach-Object { ConvertTo-BundleVersion $_.DisplayVersion } |
  Where-Object { $_ } |
  Sort-Object -Descending |
  Select-Object -First 1

if ($installed -and $installed -ge [version]$bundleVersion -and $env:ChocolateyForce -ne 'true') {
  Write-Host "CapFrameX $installed is already installed (this package: $bundleVersion). Nothing to do."
  if ($installed -gt [version]$bundleVersion) {
    Write-Host 'It was probably updated from inside the app. The package will not downgrade it.'
  }
  return
}

Assert-CapFrameXNotRunning -Action 'install or upgrade'

# Only reached with --force if the same or a newer version is installed. An installed bundle
# run with /quiet alone changes nothing, so the same version is repaired instead.
$burnAction = ''
if ($installed -eq [version]$bundleVersion) {
  Write-Host "CapFrameX $installed is installed; repairing it because --force was given."
  $burnAction = '/repair '
} elseif ($installed -gt [version]$bundleVersion) {
  Write-Warning "CapFrameX $installed is installed; --force downgrades it to $bundleVersion."
}

$extractDir = Join-Path $env:TEMP "$($env:ChocolateyPackageName)\$($env:ChocolateyPackageVersion)"

try {
  # The release ships the bundle inside a ZIP. Extract it to a temp folder, not to tools\:
  # Chocolatey would put a shim for every .exe below tools\ on the PATH.
  $zipArgs = @{
    packageName    = $env:ChocolateyPackageName
    url64bit       = 'https://github.com/CXWorld/CapFrameX/releases/download/v1.9.3/release_1.9.3_installer.zip'
    checksum64     = 'aa0b9b4b0a9b41cce587f33f13337eca6c0ad071e7695d48b50ed19c86cca6cc'
    checksumType64 = 'sha256'
    unzipLocation  = $extractDir
  }
  Install-ChocolateyZipPackage @zipArgs

  $bootstrapper = Get-ChildItem -Path $extractDir -Filter 'CapFrameXBootstrapper.exe' -Recurse |
    Select-Object -First 1
  if (-not $bootstrapper) {
    throw 'CapFrameXBootstrapper.exe was not found in the downloaded ZIP.'
  }

  # WiX Burn bundle. /quiet /norestart and /repair are confirmed by upstream; the app does not
  # start afterwards (LAUNCHAPP stays 0). The bundle downloads the VC++ runtimes if they are
  # missing; a repair leaves them alone.
  $packageArgs = @{
    packageName    = $env:ChocolateyPackageName
    fileType       = 'exe'
    file           = $bootstrapper.FullName
    softwareName   = $script:BundleName
    silentArgs     = "$burnAction/quiet /norestart /log `"$($env:TEMP)\$($env:ChocolateyPackageName).$($env:ChocolateyPackageVersion).install.log`""
    validExitCodes = @(0, 3010)
  }
  Install-ChocolateyInstallPackage @packageArgs
} finally {
  # Burn keeps its own copy in the Package Cache, so the extracted setup is not needed anymore.
  Remove-Item -LiteralPath $extractDir -Recurse -Force -ErrorAction SilentlyContinue
}

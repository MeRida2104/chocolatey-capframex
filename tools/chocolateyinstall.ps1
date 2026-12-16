$ErrorActionPreference = 'Stop'

$toolsDir = Split-Path -Parent $MyInvocation.MyCommand.Definition
. (Join-Path $toolsDir 'helpers.ps1')

if (-not (Get-OSArchitectureWidth 64) -or $env:chocolateyForceX86 -eq 'true') {
  throw 'CapFrameX requires a 64-bit installation of Windows.'
}

# The bundle version this package installs: the DisplayVersion of the bundle's uninstall
# entry (version/Version.txt upstream). The MSI uses a different scheme (1.9.3002).
$bundleVersion = '1.9.3.2'

# Since 1.9.2 the bundle allows downgrades on purpose (the in-app updater relies on it), so
# setup would silently replace a newer version. Skip if the same or a newer one is there.
$installed = Get-CapFrameXBundle |
  ForEach-Object { ConvertTo-BundleVersion $_.DisplayVersion } |
  Where-Object { $_ } |
  Sort-Object -Descending |
  Select-Object -First 1

if ($installed -and $installed -ge [version]$bundleVersion) {
  if ($env:ChocolateyForce -eq 'true') {
    Write-Warning "CapFrameX $installed is installed; reinstalling $bundleVersion because --force was given."
  } else {
    Write-Host "CapFrameX $installed is already installed (this package: $bundleVersion). Nothing to do."
    if ($installed -gt [version]$bundleVersion) {
      Write-Host 'It was probably updated from inside the app. The package will not downgrade it.'
    }
    return
  }
}

Assert-CapFrameXNotRunning -Action 'install or upgrade'

$extractDir = Join-Path $env:TEMP "$($env:ChocolateyPackageName)\$($env:ChocolateyPackageVersion)"

try {
  # The release ships the bundle inside a ZIP. Extract it to a temp folder, not to tools\:
  # Chocolatey would put a shim for every .exe below tools\ on the PATH.
  $zipArgs = @{
    packageName    = $env:ChocolateyPackageName
    url64bit       = 'https://github.com/CXWorld/CapFrameX/releases/download/v1.9.3/release_1.9.3_installer.zip'
    checksum64     = 'b7fd01bd7f6f3039114c42337aac68b1138078ca1fae9328a5258a466c21c992'
    checksumType64 = 'sha256'
    unzipLocation  = $extractDir
  }
  Install-ChocolateyZipPackage @zipArgs

  $bootstrapper = Get-ChildItem -Path $extractDir -Filter 'CapFrameXBootstrapper.exe' -Recurse |
    Select-Object -First 1
  if (-not $bootstrapper) {
    throw 'CapFrameXBootstrapper.exe was not found in the downloaded ZIP.'
  }

  # WiX Burn bundle. /quiet /norestart is confirmed by upstream; the app does not start
  # afterwards (LAUNCHAPP stays 0). The bundle downloads the VC++ runtimes if they are missing.
  $packageArgs = @{
    packageName    = $env:ChocolateyPackageName
    fileType       = 'exe'
    file           = $bootstrapper.FullName
    softwareName   = $script:BundleName
    silentArgs     = "/quiet /norestart /log `"$($env:TEMP)\$($env:ChocolateyPackageName).$($env:ChocolateyPackageVersion).install.log`""
    validExitCodes = @(0, 3010)
  }
  Install-ChocolateyInstallPackage @packageArgs
} finally {
  # Burn keeps its own copy in the Package Cache, so the extracted setup is not needed anymore.
  Remove-Item -LiteralPath $extractDir -Recurse -Force -ErrorAction SilentlyContinue
}

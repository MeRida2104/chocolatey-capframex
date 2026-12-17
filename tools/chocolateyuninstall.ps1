$ErrorActionPreference = 'Stop'

$toolsDir = Split-Path -Parent $MyInvocation.MyCommand.Definition
. (Join-Path $toolsDir 'helpers.ps1')

# Only the bundle entry, never the hidden MSI entry (see helpers.ps1). Uninstalling the
# bundle removes the MSI, the Vulkan layer registrations and the autostart task with it.
$bundles = @(Get-CapFrameXBundle)

if ($bundles.Count -eq 0) {
  Write-Warning 'CapFrameX has already been uninstalled by other means.'
  return
}
if ($bundles.Count -gt 1) {
  $list = ($bundles | ForEach-Object { "$($_.DisplayName) $($_.DisplayVersion)" }) -join ', '
  throw ("Found $($bundles.Count) CapFrameX setup entries ($list). Not uninstalling, to avoid " +
         'removing the wrong one. Uninstall CapFrameX in Settings > Apps, then run choco uninstall again.')
}

Assert-CapFrameXNotRunning -Action 'uninstall'

# Run the cached bundle itself. Its UninstallString already contains arguments and cannot
# be used as a file path.
$uninstallArgs = @{
  packageName    = $env:ChocolateyPackageName
  fileType       = 'exe'
  file           = Get-CapFrameXBundleExe $bundles[0]
  silentArgs     = "/uninstall /quiet /norestart /log `"$($env:TEMP)\$($env:ChocolateyPackageName).$($env:ChocolateyPackageVersion).uninstall.log`""
  validExitCodes = @(0, 3010)
}
# It passes on the exit code as output, which would show up as a lone "0".
$null = Uninstall-ChocolateyPackage @uninstallArgs

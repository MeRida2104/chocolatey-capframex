# Shared by chocolateyinstall.ps1 and chocolateyuninstall.ps1.

# Setup registers two uninstall entries: the bundle under exactly this name, and the hidden
# MSI as "<name> <version>". A wildcard such as 'CapFrameX*' matches both, so match exactly.
$script:BundleName = 'CapFrameX Capture and Analysis Tool'

function Get-CapFrameXBundle {
  # Get-UninstallRegistryKey compares with -like; without a wildcard that is an exact,
  # case-insensitive match. It searches the 64-bit and the 32-bit view; the bundle is
  # 32-bit, so its entry is under WOW6432Node.
  # Callers that count the result must wrap it in @(): a single entry arrives as a plain
  # object, and Windows PowerShell 5.1 gives a single [pscustomobject] no .Count.
  Get-UninstallRegistryKey -SoftwareName $script:BundleName -WarningAction SilentlyContinue
}

function ConvertTo-BundleVersion([string]$Text) {
  $version = $null
  if ([version]::TryParse($Text, [ref]$version)) { return $version }
  return $null
}

function Assert-CapFrameXNotRunning([string]$Action) {
  # Deliberately no Stop-Process: unsaved overlay profiles would be lost.
  $running = Get-Process -Name 'CapFrameX' -ErrorAction SilentlyContinue
  if ($running) {
    throw ("CapFrameX is running. Close it (and save any unsaved overlay profiles), " +
           "then run the $Action again. The package does not close CapFrameX for you.")
  }
}

function Get-CapFrameXBundleExe($Key) {
  # Burn records the cached bundle in BundleCachePath. UninstallString is not a plain path:
  # it is '"<cache>\CapFrameXBootstrapper.exe"  /uninstall', so it is only the fallback.
  $path = $Key.BundleCachePath
  if (-not $path -and $Key.UninstallString -match '^\s*"([^"]+\.exe)"') { $path = $Matches[1] }
  if (-not $path -or -not (Test-Path -LiteralPath $path)) {
    throw "The cached CapFrameX setup was not found (BundleCachePath: '$($Key.BundleCachePath)', UninstallString: '$($Key.UninstallString)')."
  }
  return $path
}

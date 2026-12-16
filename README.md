# chocolatey-capframex

Chocolatey packaging for [CapFrameX](https://www.capframex.com/) by DevTechProfile / CXWorld.

**Status:** not published yet. The scripts are waiting for upstream review in
[CXWorld/CapFrameX#491](https://github.com/CXWorld/CapFrameX/issues/491).

## What this repository is

This repository contains **only the packaging scripts**, no CapFrameX binaries. At install
time the package downloads the official installer ZIP from the CapFrameX GitHub release,
verifies its SHA256 checksum, extracts it and runs `CapFrameXBootstrapper.exe` (a WiX Burn
bundle) silently.

## Layout

| Path | Purpose |
| --- | --- |
| `capframex.nuspec` | Package metadata. The version is the bundle version from upstream's `version/Version.txt` (e.g. 1.9.3.2) |
| `tools/chocolateyinstall.ps1` | Skips if the same or a newer CapFrameX is installed, stops if CapFrameX is running, otherwise downloads, extracts and runs the bundle with `/quiet /norestart` |
| `tools/chocolateyuninstall.ps1` | Runs the cached bundle with `/uninstall /quiet /norestart` |
| `tools/helpers.ps1` | Shared: exact bundle entry lookup, running check, cached bundle path |
| `update.ps1` | Chocolatey-AU script with the release checks (see below) |
| `.github/workflows/update.yml` | Hourly update check and publishing |
| `test/Test-Package.ps1` | End-to-end test for a throwaway VM or Windows Sandbox |
| `test/New-SandboxConfig.ps1` | Generates a Windows Sandbox config for this checkout |
| `test/Run-Test.cmd` | Wrapper so the ExecutionPolicy never gets in the way |

## Behaviour agreed with upstream

* **Chocolatey is in charge** for Chocolatey installs, but the in-app updater still works.
  Since 1.9.2 the bundle allows downgrades on purpose, so the install script compares the
  package version with the `DisplayVersion` of the bundle's uninstall entry and skips if the
  same or a newer version is installed. `--force` reinstalls anyway.
* **Uninstall** matches the exact bundle name `CapFrameX Capture and Analysis Tool`, never the
  hidden MSI entry (`<name> <version>`), and runs the bundle from `BundleCachePath`.
* **A running CapFrameX is never killed** (unsaved overlay profiles would be lost). Install,
  upgrade and uninstall stop with a message instead.
* Exit codes 0 and 3010 are accepted. The bundle downloads the VC++ runtimes if they are
  missing; the .NET Desktop Runtime is a package dependency.

## Building

```powershell
choco pack
```

## Testing

Run the end-to-end test in Windows Sandbox (optional Windows feature
`Containers-DisposableClientVM`):

```powershell
choco pack
.\test\New-SandboxConfig.ps1 -Start
```

The sandbox maps this folder read-only to `C:\pkg` and runs `test\Test-Package.ps1`, which
covers: fresh install with dependencies, install and uninstall while CapFrameX is running,
reinstall with `--force`, uninstall (bundle and MSI entries, program files and both Vulkan
layer registrations gone), install of the previous release and upgrade, the previous
release's package over the newer installation (must skip), and a final uninstall.

## Release checks (`update.ps1`)

For the latest non-prerelease release, `update.ps1`:

1. reads the bundle version from `version/Version.txt` at the tag, requires it to match the tag
   and `version/Channel.txt` to say `release`,
2. takes the ZIP's SHA256 from `SHA256SUMS.txt` and requires GitHub's asset digest to agree,
3. fails if the version is unchanged but the checksum is not (upstream once replaced ZIPs
   under an existing tag),
4. reads the required .NET major version from the MSI's launch condition in `Product.wxs` and
   checks that `dotnet-<major>.0-desktopruntime` exists on the community repository,
5. downloads the ZIP, verifies its SHA256 and checks the Authenticode signature and version of
   `CapFrameXBootstrapper.exe`,
6. updates `url64bit`, `checksum64` and `$bundleVersion` in the install script and the release
   notes and .NET dependency in the nuspec, and packs the package.

`.\update.ps1 -VerifyCurrent` runs step 5 against the values currently in the install script.

## Automatic updates (GitHub Actions)

`.github/workflows/update.yml` checks hourly. A short Linux job compares the bundle version
at the latest release tag with the nuspec version, and the ZIP's digest with the packaged
checksum (a changed ZIP under the same version fails the job). Only for a new version does the
Windows job run `update.ps1`, push the package to the community repository and commit the
changed files back to `main`. Any failing check stops the run before anything is published.

Publishing needs the API key from <https://community.chocolatey.org/account> as the repository
secret `CHOCO_API_KEY`.

## License

The packaging scripts in this repository are provided as-is. CapFrameX itself is licensed
under the [MIT License](https://github.com/CXWorld/CapFrameX/blob/master/LICENSE). This
repository is maintained independently and is not an official distribution channel.

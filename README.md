# chocolatey-capframex

Chocolatey packaging for [CapFrameX](https://www.capframex.com/) by DevTechProfile / CXWorld.

Package on the community repository: <https://community.chocolatey.org/packages/capframex>

```powershell
choco install capframex
```

The package and its behaviour were agreed with the CapFrameX maintainers in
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
| `tools/chocolateyinstall.ps1` | Skips if the same or a newer CapFrameX is installed (unless `--force`), stops if CapFrameX is running, otherwise downloads, extracts and runs the bundle with `/quiet /norestart`, or `/repair /quiet /norestart` for `--force` on the same version |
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
  same or a newer version is installed.
* **`--force`** on the same version repairs the installation (`/repair /quiet /norestart`;
  run with `/quiet` alone, an installed bundle changes nothing). Over a newer version it
  downgrades to the package version.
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

The sandbox maps this folder read-only to `C:\pkg` and runs `test\Test-Package.ps1`. In a
throwaway VM, run it from an elevated PowerShell in this folder with
`.\test\Test-Package.ps1 -Source (Get-Location).Path`. The update workflow runs it on the
GitHub runner before publishing.

The test first reports which prerequisites are missing (VC++ 2015-2022 x64 and x86, the .NET
Desktop Runtime); only on a clean machine does it cover the missing-prerequisite path. It then
covers: fresh install with dependencies, install and uninstall while CapFrameX is running,
repair with `--force` (a deleted `CapFrameX.exe` must come back), uninstall (bundle and MSI
entries, program files and both Vulkan layer registrations gone), install of the previous
release and upgrade, the previous release's package over the newer installation (must
skip), and a final uninstall.

## Release checks (`update.ps1`)

For the latest non-prerelease release, `update.ps1`:

1. finds the tag that holds the version files: the release tag, or the highest hotfix tag that
   extends it by one part. Upstream ships hotfixes by replacing the ZIPs of the existing
   release and only adds a four-part tag (release `v1.9.3`, hotfix tag `v1.9.3.3`). Reads the
   bundle version from `version/Version.txt` there, requires the tag to be that version or a
   prefix of it (`v1.9.3.3`, or `v1.9.3` for 1.9.3.2) and `version/Channel.txt`
   to say `release`,
2. takes the ZIP's SHA256 from `SHA256SUMS.txt` and requires GitHub's asset digest to agree,
3. fails if only one of version and checksum changed: a ZIP replaced without a new tag needs a
   human look, and a new tag without a new ZIP means that upstream is not done publishing,
4. reads the required .NET major version from the MSI's launch condition in `Product.wxs` and
   checks that `dotnet-<major>.0-desktopruntime` exists on the community repository,
5. downloads the ZIP, verifies its SHA256 and checks the Authenticode signature (signer
   `CN=Open Source Developer Mark Daniel Fangmeyer`, issuer organization
   `Asseco Data Systems S.A.`) and version of `CapFrameXBootstrapper.exe`,
6. updates `url64bit`, `checksum64` and `$bundleVersion` in the install script and the release
   notes and .NET dependency in the nuspec, and packs the package.

`.\update.ps1 -VerifyCurrent` runs step 5 against the values currently in the install script.

## Automatic updates (GitHub Actions)

`.github/workflows/update.yml` checks hourly. A short Linux job compares the bundle version
of the latest release (including hotfix tags, see above) with the nuspec version, and the ZIP's
digest with the packaged checksum. A changed ZIP under the same version fails the job; a new
version whose ZIP is not uploaded yet waits for a later run. Only for a new version with a new
ZIP does the Windows job run `update.ps1` and `test/Test-Package.ps1` (upgrading from the
previously packaged version, or from the script's default older release if a hotfix replaced the
previous ZIP), then push the package to the community repository and commit the changed files
back to `main`. Any failing check stops the run before anything is published. A manual run with
*publish* unchecked is a dry run.

Scheduled runs only use `main`. GitHub turns off scheduled workflows in public repositories
after 60 days without activity; if that happens, enable the workflow again by hand in the
Actions tab or with `gh workflow enable update.yml`.

Publishing needs the API key from <https://community.chocolatey.org/account> as the repository
secret `CHOCO_API_KEY`.

## License

The packaging scripts in this repository are provided as-is. CapFrameX itself is licensed
under the [MIT License](https://github.com/CXWorld/CapFrameX/blob/master/LICENSE). This
repository is maintained independently and is not an official distribution channel.

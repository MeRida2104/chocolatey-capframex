<#
.SYNOPSIS
    Updates the Chocolatey package "capframex" with Chocolatey-AU, after checking the release.
.DESCRIPTION
    Requires: choco install chocolatey-au   (run from the folder that holds capframex.nuspec)

    For the latest non-prerelease CapFrameX release it
      1. finds the tag that holds the version files: the release tag, or the highest hotfix
         tag that extends it by one part. Upstream ships hotfixes inside the existing
         release, by replacing its ZIPs, and only adds a four-part tag (release v1.9.3,
         hotfix tag v1.9.3.3). Reads the bundle version from version/Version.txt there (the
         package version, and the DisplayVersion the install script compares against) and
         checks that the tag is that version or a prefix of it and that version/Channel.txt
         says "release",
      2. takes the installer ZIP's SHA-256 from SHA256SUMS.txt and requires the GitHub asset
         digest to agree,
      3. fails if only one of version and checksum changed: a ZIP replaced without a new
         version tag needs a human look, and a new version tag without a new ZIP means that
         upstream is not done publishing,
      4. reads the required .NET major version from the MSI's launch condition and checks
         that dotnet-<major>.0-desktopruntime exists on the community repository,
      5. if there is a new version: downloads the ZIP, verifies its SHA-256, extracts it and
         checks the Authenticode signature (signer and issuer) and version of
         CapFrameXBootstrapper.exe,
      6. updates url64bit, checksum64 and $bundleVersion in tools\chocolateyinstall.ps1 and
         the release notes and .NET dependency in the nuspec, and packs the .nupkg.
    Nothing is pushed.

.PARAMETER VerifyCurrent
    Only run step 5 against the values currently in tools\chocolateyinstall.ps1, without
    Chocolatey-AU. Use it before the first push; it also prints the signer and issuer.
.EXAMPLE
    .\update.ps1
.EXAMPLE
    .\update.ps1 -VerifyCurrent
#>
param([switch]$VerifyCurrent)

$ErrorActionPreference = 'Stop'

# Windows PowerShell 5.1 does not always negotiate TLS 1.2 on its own.
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor 3072

$repo = 'CXWorld/CapFrameX'

# The certificate that signs CapFrameXBootstrapper.exe, as confirmed by upstream: the subject
# CN stays the same after a renewal, and the issuer organization is the one upstream's in-app
# updater pins as well. .\update.ps1 -VerifyCurrent prints both.
$expectedSignerPattern = '^CN=Open Source Developer Mark Daniel Fangmeyer,'
$expectedIssuerPattern = '(^|,\s*)O=Asseco Data Systems S\.A\.(,|$)'

function global:Get-CfxText([string]$Uri) {
    $headers = @{ 'User-Agent' = 'chocolatey-au-capframex' }
    # Token only for the API: download URLs redirect to other hosts.
    $token = if ($env:GH_TOKEN) { $env:GH_TOKEN } else { $env:GITHUB_TOKEN }
    if ($token -and $Uri -like 'https://api.github.com/*') { $headers.Authorization = "Bearer $token" }

    $content = (Invoke-WebRequest -Uri $Uri -Headers $headers -UseBasicParsing).Content
    if ($content -is [byte[]]) { $content = [Text.Encoding]::UTF8.GetString($content) }
    return $content
}

function global:Test-CfxRelease([string]$Url, [string]$Checksum, [string]$BundleVersion) {
    $progressBefore = $ProgressPreference
    $ProgressPreference = 'SilentlyContinue'   # the progress bar makes 5.1 downloads crawl
    $work = Join-Path ([IO.Path]::GetTempPath()) "capframex-verify-$BundleVersion"
    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
    New-Item -ItemType Directory -Path $work | Out-Null
    try {
        $zip = Join-Path $work ([IO.Path]::GetFileName(([uri]$Url).AbsolutePath))
        Write-Host "Downloading $Url"
        Invoke-WebRequest -Uri $Url -OutFile $zip -UseBasicParsing

        $actual = (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($actual -ne $Checksum.ToLowerInvariant()) {
            throw "Checksum mismatch: expected $Checksum, got $actual."
        }

        Expand-Archive -LiteralPath $zip -DestinationPath (Join-Path $work 'x') -Force
        $exe = Get-ChildItem -Path (Join-Path $work 'x') -Filter 'CapFrameXBootstrapper.exe' -Recurse |
            Select-Object -First 1
        if (-not $exe) {
            throw 'The ZIP no longer contains CapFrameXBootstrapper.exe - the install script needs checking.'
        }

        $sig = Get-AuthenticodeSignature -LiteralPath $exe.FullName
        Write-Host "Signature: $($sig.Status)"
        Write-Host "  Subject: $($sig.SignerCertificate.Subject)"
        Write-Host "  Issuer:  $($sig.SignerCertificate.Issuer)"
        if ($sig.Status -ne 'Valid') {
            throw "CapFrameXBootstrapper.exe is not validly signed ($($sig.Status): $($sig.StatusMessage))."
        }
        if ($sig.SignerCertificate.Subject -notmatch $expectedSignerPattern) {
            throw "Unexpected signer: '$($sig.SignerCertificate.Subject)' does not match '$expectedSignerPattern'."
        }
        if ($sig.SignerCertificate.Issuer -notmatch $expectedIssuerPattern) {
            throw "Unexpected issuer: '$($sig.SignerCertificate.Issuer)' does not match '$expectedIssuerPattern'."
        }

        # Burn stamps the bundle version into the executable's version resource.
        $exeVersion = $exe.VersionInfo.FileVersion
        Write-Host "CapFrameXBootstrapper.exe version: $exeVersion"
        if ([version]$exeVersion -ne [version]$BundleVersion) {
            throw "CapFrameXBootstrapper.exe is version $exeVersion, but version/Version.txt says $BundleVersion."
        }
        Write-Host "Release verified: $BundleVersion" -ForegroundColor Green
    } finally {
        Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
        $ProgressPreference = $progressBefore
    }
}

if ($VerifyCurrent) {
    $install = Get-Content (Join-Path $PSScriptRoot 'tools\chocolateyinstall.ps1') -Raw
    Test-CfxRelease `
        -Url           ([regex]::Match($install, "url64bit\s*=\s*'([^']+)'").Groups[1].Value) `
        -Checksum      ([regex]::Match($install, "checksum64\s*=\s*'([^']+)'").Groups[1].Value) `
        -BundleVersion ([regex]::Match($install, "\`$bundleVersion\s*=\s*'([^']+)'").Groups[1].Value)
    return
}

Import-Module Chocolatey-AU

function global:au_GetLatest {
    $release = Get-CfxText "https://api.github.com/repos/$repo/releases/latest" | ConvertFrom-Json
    $tag = $release.tag_name

    # The release tag itself, or the highest hotfix tag that extends it by one part.
    $tagPattern = "^refs/tags/($([regex]::Escape($tag))(?:\.\d+)?)$"
    $refs = Get-CfxText "https://api.github.com/repos/$repo/git/matching-refs/tags/$tag" | ConvertFrom-Json
    $versionTag = $refs |
        ForEach-Object { if ($_.ref -match $tagPattern) { $Matches[1] } } |
        Sort-Object { [version]($_ -replace '^v', '') } |
        Select-Object -Last 1
    if (-not $versionTag) { throw "No Git tag found for release $tag." }
    Write-Host "Release $tag, version files from tag $versionTag"
    $raw = "https://raw.githubusercontent.com/$repo/$versionTag"

    # Bundle version and channel, as the build reads them.
    $bundleVersion = (Get-CfxText "$raw/version/Version.txt").Trim()
    $channel       = (Get-CfxText "$raw/version/Channel.txt").Trim()
    if ($bundleVersion -notmatch '^\d+\.\d+\.\d+\.\d+$') { throw "Unexpected version/Version.txt at ${versionTag}: '$bundleVersion'." }
    if ($channel -ne 'release') { throw "version/Channel.txt at $versionTag says '$channel', not 'release'." }

    # The tag is either the bundle version itself (v1.9.3.3) or a prefix of it (v1.9.3 for 1.9.3.2).
    $versionTagNumber = $versionTag -replace '^v', ''
    if ($bundleVersion -ne $versionTagNumber -and -not $bundleVersion.StartsWith("$versionTagNumber.")) {
        throw "Tag $versionTag does not match bundle version $bundleVersion."
    }

    # The ZIP is named after the release tag, also after a hotfix.
    $tagVersion = $tag -replace '^v', ''
    $asset = $release.assets | Where-Object { $_.name -eq "release_${tagVersion}_installer.zip" }
    if (-not $asset) { throw "No release_${tagVersion}_installer.zip in release $tag." }

    # Checksum: SHA256SUMS.txt, cross-checked with the digest GitHub computed for the asset.
    $sumsAsset = $release.assets | Where-Object { $_.name -eq 'SHA256SUMS.txt' }
    if (-not $sumsAsset) { throw "No SHA256SUMS.txt in release $tag." }
    $line = (Get-CfxText $sumsAsset.browser_download_url) -split "`r?`n" |
        Where-Object { $_ -match "^([0-9a-fA-F]{64})\s+\*?$([regex]::Escape($asset.name))\s*$" } |
        Select-Object -First 1
    if (-not $line) { throw "SHA256SUMS.txt in $tag has no entry for $($asset.name)." }
    $checksum = ($line -split '\s+')[0].ToLowerInvariant()
    if ($asset.digest -and $asset.digest -ne "sha256:$checksum") {
        throw "SHA256SUMS.txt ($checksum) and the GitHub asset digest ($($asset.digest)) disagree."
    }

    # Same version, different file: the ZIP was replaced without a new version tag.
    $current         = ([xml](Get-Content (Join-Path $PSScriptRoot 'capframex.nuspec') -Raw)).package.metadata.version
    $install         = Get-Content (Join-Path $PSScriptRoot 'tools\chocolateyinstall.ps1') -Raw
    $currentChecksum = [regex]::Match($install, "checksum64\s*=\s*'([^']*)'").Groups[1].Value
    if ($bundleVersion -eq $current -and $checksum -ne $currentChecksum) {
        throw ("$($asset.name) changed under the same version $bundleVersion (packaged: $currentChecksum, " +
               "now: $checksum), and there is no newer hotfix tag. Check with upstream before publishing anything.")
    }
    # Different version, same file: the hotfix tag is there, its ZIP is not.
    if ($bundleVersion -ne $current -and $checksum -eq $currentChecksum) {
        throw ("Tag $versionTag says $bundleVersion, but $($asset.name) is still the packaged ZIP of $current. " +
               "Wait until upstream has uploaded the new one.")
    }

    # Required .NET runtime, from the MSI's launch condition.
    $productWxs = Get-CfxText "$raw/source/CapFrameXInstaller/Product.wxs"
    if ($productWxs -notmatch 'requires the \.NET (\d+) Desktop Runtime') {
        throw "Could not find the required .NET version in Product.wxs at $versionTag - check the dependency by hand."
    }
    $dotnetMajor = $Matches[1]
    $dependencyId = "dotnet-$dotnetMajor.0-desktopruntime"
    $feed = [xml](Get-CfxText "https://community.chocolatey.org/api/v2/Packages()?`$filter=(Id%20eq%20'$dependencyId')%20and%20IsLatestVersion")
    if (-not $feed.feed.entry) {
        throw "CapFrameX $bundleVersion needs .NET $dotnetMajor, but there is no stable $dependencyId on the community repository yet."
    }

    return @{
        Version       = $bundleVersion
        URL64         = $asset.browser_download_url
        Checksum64    = $checksum
        ChecksumType64 = 'sha256'
        BundleVersion = $bundleVersion
        DotNetMajor   = $dotnetMajor
        ReleaseNotes  = "https://github.com/$repo/releases/tag/$tag"
    }
}

function global:au_BeforeUpdate($Package) {
    Test-CfxRelease -Url $Latest.URL64 -Checksum $Latest.Checksum64 -BundleVersion $Latest.BundleVersion
}

function global:au_SearchReplace {
    @{
        '.\tools\chocolateyinstall.ps1' = @{
            "(?m)(?<=^\s*url64bit\s*=\s*')[^']+"            = $Latest.URL64
            "(?m)(?<=^\s*checksum64\s*=\s*')[^']*"          = $Latest.Checksum64
            "(?m)(?<=^\`$bundleVersion\s*=\s*')[^']+"       = $Latest.BundleVersion
        }
        '.\capframex.nuspec' = @{
            '(?<=<releaseNotes>)[^<]*(?=</releaseNotes>)'                               = $Latest.ReleaseNotes
            '(?<=<dependency id=")dotnet-\d+\.0-desktopruntime(?=")'                     = "dotnet-$($Latest.DotNetMajor).0-desktopruntime"
            '(?<=<dependency id="dotnet-\d+\.0-desktopruntime" version=")[^"]+(?=")'     = "$($Latest.DotNetMajor).0.0"
        }
    }
}

# The checksum comes from au_GetLatest and is verified in au_BeforeUpdate.
update -ChecksumFor none -NoReadme

<#
.SYNOPSIS
    Generates a Windows Sandbox configuration file for testing this package.
.DESCRIPTION
    Windows Sandbox does not support relative paths in <MappedFolders>, so a checked-in
    .wsb would have to hardcode one machine's checkout location. This script writes one for
    wherever the repository actually sits. The generated file is git-ignored.

    vGPU is disabled deliberately: on machines with hybrid graphics it is a common cause of
    the sandbox dropping its connection right after start.
.PARAMETER MemoryInMB
    Memory to hand to the sandbox. Raised to 2048 by Sandbox if set lower.
.PARAMETER Start
    Launch the sandbox once the file is written.
.EXAMPLE
    .\test\New-SandboxConfig.ps1 -Start
#>
[CmdletBinding()]
param(
    [int]$MemoryInMB = 8192,
    [switch]$Start
)

$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent $PSScriptRoot
$outFile  = Join-Path $repoRoot 'capframex-sandbox.wsb'

if (-not (Test-Path (Join-Path $repoRoot 'capframex.nuspec'))) {
    throw "capframex.nuspec not found in '$repoRoot' - is the script still in the test folder?"
}
if (-not (Get-ChildItem $repoRoot -Filter '*.nupkg' -ErrorAction SilentlyContinue)) {
    Write-Warning "No .nupkg in '$repoRoot'. Run 'choco pack' first, or the test has nothing to install."
}

$config = @"
<Configuration>
  <vGPU>Disable</vGPU>
  <Networking>Enable</Networking>
  <AudioInput>Disable</AudioInput>
  <VideoInput>Disable</VideoInput>
  <MemoryInMB>$MemoryInMB</MemoryInMB>
  <MappedFolders>
    <MappedFolder>
      <HostFolder>$repoRoot</HostFolder>
      <SandboxFolder>C:\pkg</SandboxFolder>
      <ReadOnly>true</ReadOnly>
    </MappedFolder>
  </MappedFolders>
  <LogonCommand>
    <Command>cmd.exe /c C:\pkg\test\Run-Test.cmd C:\pkg</Command>
  </LogonCommand>
</Configuration>
"@

Set-Content -Path $outFile -Value $config -Encoding UTF8
[xml](Get-Content $outFile -Raw) | Out-Null   # make sure it is well-formed

Write-Host "Written: $outFile" -ForegroundColor Green
Write-Host "  Host folder : $repoRoot -> C:\pkg (read-only)"
Write-Host "  Memory      : $MemoryInMB MB"

if ($Start) {
    if (-not (Test-Path "$env:SystemRoot\System32\WindowsSandbox.exe")) {
        throw 'Windows Sandbox is not enabled (optional feature "Containers-DisposableClientVM").'
    }
    Write-Host 'Starting Windows Sandbox...' -ForegroundColor Cyan
    Start-Process $outFile
}

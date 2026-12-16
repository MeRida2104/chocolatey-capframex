@echo off
REM Starts the package test regardless of the machine's execution policy.
REM Argument 1: folder with the built .nupkg (default: C:\pkg)
set "SRC=%~1"
if "%SRC%"=="" set "SRC=C:\pkg"
powershell.exe -NoProfile -ExecutionPolicy Bypass -NoExit -File "%~dp0Test-Package.ps1" -Source "%SRC%"

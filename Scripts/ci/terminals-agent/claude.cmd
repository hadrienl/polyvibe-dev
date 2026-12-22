@echo off
rem Stands in for Claude Code in the interface proof of the terminals (#504): see claude.ps1.
if "%~1"=="--version" (echo 2.1.288 ^(Claude Code^)& exit /b 0)
if "%~1"=="auth" (echo {"loggedIn": true}& exit /b 0)
powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%~dp0claude.ps1"

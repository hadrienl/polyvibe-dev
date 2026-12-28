# Builds PolyvibeCrash.dll (#905), which Windows Error Reporting loads to keep a small file of a crash
# while the detailed log is on. With Visual Studio's own compiler and the C runtime inside: WerFault.exe
# loads it alone, without the libraries of the application.
#
# Usage: crash-helper.ps1 -Output <folder>
param([Parameter(Mandatory)] [string] $Output)

$ErrorActionPreference = 'Stop'
$Output = (Resolve-Path $Output).Path
$application = (Resolve-Path (Join-Path $PSScriptRoot '..\..\App\VibeManagerWindows')).Path
$vs = & "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe" -latest -property installationPath
$work = Join-Path ([IO.Path]::GetTempPath()) ('polyvibe-crash-helper-' + [guid]::NewGuid())
New-Item -ItemType Directory $work | Out-Null
try {
  Set-Content (Join-Path $work 'build.cmd') -Encoding oem -Value @"
@echo off
call "$vs\VC\Auxiliary\Build\vcvars64.bat" >nul || exit /b 1
cd /d "$work" || exit /b 1
cl /nologo /W4 /WX /O2 /MT /GS /guard:cf /LD /I "$application\Sources\CCrashFiles\include" "$application\CrashHelper\crash_helper.c" /Fe:PolyvibeCrash.dll /link /NOLOGO /INCREMENTAL:NO /GUARD:CF dbghelp.lib
"@
  & $env:ComSpec /d /c (Join-Path $work 'build.cmd') | Out-Host
  if ($LASTEXITCODE -ne 0) { throw 'PolyvibeCrash.dll did not build.' }
  Copy-Item (Join-Path $work 'PolyvibeCrash.dll') $Output
} finally {
  Remove-Item -Recurse -Force $work
}

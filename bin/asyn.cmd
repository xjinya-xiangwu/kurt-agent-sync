@echo off
rem No args = full routing engine (first-run/daily). With args = direct sync.ps1 subcommands
rem (status / history / restore / pull / push). install.ps1 deploys this file to ~\bin.
if "%~1"=="" (
  powershell -NoProfile -ExecutionPolicy Bypass -File "%USERPROFILE%\Agent-sync\go.ps1"
) else (
  powershell -NoProfile -ExecutionPolicy Bypass -File "%USERPROFILE%\Agent-sync\sync.ps1" %*
)
exit /b %errorlevel%

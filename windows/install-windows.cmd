@echo off
rem SPDX-License-Identifier: AGPL-3.0-or-later
rem Daily Updater for Windows. Double-click this file to set it up.
rem It downloads the newest Daily Updater from GitHub and sets up a daily task
rem and a phone watcher for you. No administrator rights needed.
echo Setting up Daily Updater. Please wait.
powershell -NoProfile -ExecutionPolicy Bypass -Command "$ProgressPreference='SilentlyContinue'; [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor 3072; $d = Join-Path $env:TEMP ('daily-updater-setup-' + [Guid]::NewGuid().ToString('N')); New-Item -ItemType Directory -Path $d | Out-Null; try { $r = 'https://raw.githubusercontent.com/jhdrummer3/daily-updater/main'; Invoke-WebRequest -UseBasicParsing -Uri ($r + '/windows/daily-updater.ps1') -OutFile (Join-Path $d 'daily-updater.ps1'); Invoke-WebRequest -UseBasicParsing -Uri ($r + '/programs.conf') -OutFile (Join-Path $d 'programs.conf'); & (Join-Path $d 'daily-updater.ps1') -Install } finally { Remove-Item -Recurse -Force -ErrorAction SilentlyContinue $d }"
if errorlevel 1 (
  echo Setup did not finish. Read the message above.
) else (
  echo Done. To run it now, open the Start menu, type Task Scheduler, and run the task Daily Updater. Or wait for 8 AM, 12 noon or 8 PM.
)
pause

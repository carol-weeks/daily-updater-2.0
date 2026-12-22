@echo off
rem SPDX-License-Identifier: AGPL-3.0-or-later
rem Run Daily Updater now and read its report.
powershell -NoProfile -ExecutionPolicy Bypass -File "%LOCALAPPDATA%\DailyUpdater\daily-updater.ps1"
pause

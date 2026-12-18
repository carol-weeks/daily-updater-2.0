@echo off
rem SPDX-License-Identifier: AGPL-3.0-or-later
rem Turn Daily Updater off. Your programs and phone apps stay installed.
powershell -NoProfile -ExecutionPolicy Bypass -File "%LOCALAPPDATA%\DailyUpdater\daily-updater.ps1" -Remove
pause

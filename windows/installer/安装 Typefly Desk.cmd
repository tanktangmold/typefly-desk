@echo off
rem Typefly Desk install: runs files\install-guide.ps1 (no administrator needed)
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0files\install-guide.ps1"

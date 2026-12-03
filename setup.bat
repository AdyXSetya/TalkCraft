@echo off
setlocal
cd /d "%~dp0"
title TalkCraft setup
rem Menyiapkan bahan build (deps\) lalu build. Contoh: setup.bat -Llama cpu   |   setup.bat -SetupOnly
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0build\setup.ps1" %*
if errorlevel 1 (
  echo.
  echo Setup berhenti dengan error. Kirim teks di atas.
  pause
  exit /b 1
)
echo.
pause
endlocal

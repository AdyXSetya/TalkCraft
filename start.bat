@echo off
setlocal
cd /d "%~dp0"
title TalkCraft
if not exist "data\logs" mkdir "data\logs" >nul 2>&1
set "LOG=%~dp0data\logs\start.log"
set "PY=%~dp0runtime\python\python.exe"
set "LN=%~dp0app\launcher.py"

> "%LOG%" echo start.bat dijalankan dari: %~dp0
>> "%LOG%" echo python : %PY%
>> "%LOG%" echo launcher: %LN%

if not exist "%PY%" (
  echo.
  echo [GAGAL] Tidak ada: %PY%
  echo         Folder ini bukan hasil build lengkap. Jalankan start.bat dari dist\TalkCraft.
  >> "%LOG%" echo GAGAL: python.exe tidak ada
  pause
  exit /b 1
)
if not exist "%LN%" (
  echo.
  echo [GAGAL] Tidak ada: %LN%
  >> "%LOG%" echo GAGAL: launcher.py tidak ada
  pause
  exit /b 1
)

for %%F in (launcher.py server.py llm_manager.py voice_import.py rvc_onnx.py platform_util.py) do (
  if not exist "%~dp0app\%%F" (
    echo.
    echo [GAGAL] File aplikasi tidak lengkap: app\%%F
    echo         Folder dist ini dibuat dari versi lama. Jalankan refresh-dist.bat di folder proyek, atau build.ps1 ulang.
    >> "%LOG%" echo GAGAL: app\%%F tidak ada
    pause
    exit /b 1
  )
)

"%PY%" "%LN%" %*
set "RC=%ERRORLEVEL%"
>> "%LOG%" echo kode keluar: %RC%
if not "%RC%"=="0" (
  echo.
  echo Aplikasi berhenti dengan error ^(kode %RC%^).
  echo Log: %~dp0data\logs   ^(start.log, server.log^)
  pause
)
endlocal

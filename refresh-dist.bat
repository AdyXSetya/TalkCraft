@echo off
rem Menyegarkan dist\TalkCraft dengan kode terbaru dari folder proyek (tanpa build ulang: runtime, model, dan data tidak disentuh).
cd /d "%~dp0"
set "D=%~dp0dist\TalkCraft"
if not exist "%D%\runtime\python\python.exe" (
  echo [GAGAL] dist\TalkCraft belum ada atau belum lengkap. Jalankan build.ps1 dulu.
  pause
  exit /b 1
)
if not exist "%D%\app" mkdir "%D%\app"
if not exist "%D%\lang" mkdir "%D%\lang"
xcopy /y /q "app\*.py" "%D%\app\" >nul
xcopy /y /q /s /i "app\web" "%D%\app\web" >nul
xcopy /y /q "lang\*" "%D%\lang\" >nul
copy /y "start.bat" "%D%\start.bat" >nul
echo Selesai. Jalankan dist\TalkCraft\start.bat
pause

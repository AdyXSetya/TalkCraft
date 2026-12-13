@echo off
setlocal enabledelayedexpansion
cd /d "%~dp0"
set "ADB=%~dp0.tools\sdk\platform-tools\adb.exe"
set "SRC=%~1"
if "%SRC%"=="" if exist "%~dp0..\dist\TalkCraft\models\rvc\contentvec.onnx" set "SRC=%~dp0..\dist\TalkCraft\models"
if "%SRC%"=="" if exist "%~dp0..\models\rvc\contentvec.onnx" set "SRC=%~dp0..\models"
if "%SRC%"=="" (echo Folder models tidak ketemu. Pakai: push_rvc.bat "C:\jalan\ke\models" & pause & exit /b 1)
if not exist "%SRC%\rvc\contentvec.onnx" (echo contentvec.onnx tidak ada di %SRC%\rvc & pause & exit /b 1)
if not exist "%SRC%\rvc\swift.onnx" (echo swift.onnx tidak ada di %SRC%\rvc & pause & exit /b 1)
set "DST=/sdcard/Android/data/com.talkcraft.app/files/models"
echo Sumber: %SRC%
echo Tujuan: %DST%
"%ADB%" shell mkdir -p "%DST%/rvc" "%DST%/voices"
echo [1] contentvec.onnx (besar, tunggu)
"%ADB%" push "%SRC%\rvc\contentvec.onnx" "%DST%/rvc/"
if exist "%SRC%\rvc\contentvec_int8.onnx" (
  echo [1b] contentvec_int8.onnx
  "%ADB%" push "%SRC%\rvc\contentvec_int8.onnx" "%DST%/rvc/"
)
echo [2] swift.onnx
"%ADB%" push "%SRC%\rvc\swift.onnx" "%DST%/rvc/"
set N=0
for /d %%V in ("%SRC%\voices\*") do (
  if exist "%%V\voice.onnx" if exist "%%V\meta.json" (
    echo [suara] %%~nxV
    "%ADB%" shell mkdir -p "%DST%/voices/%%~nxV"
    "%ADB%" push "%%V\voice.onnx" "%DST%/voices/%%~nxV/"
    "%ADB%" push "%%V\meta.json" "%DST%/voices/%%~nxV/"
    if exist "%%V\voice_int8.onnx" "%ADB%" push "%%V\voice_int8.onnx" "%DST%/voices/%%~nxV/"
    set /a N+=1
  )
)
echo Selesai. Suara disalin: !N!
echo Tutup paksa aplikasi TalkCraft lalu buka lagi supaya model terbaca.
pause

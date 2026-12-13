@echo off
cd /d "%~dp0"
if not exist .tools\gradle (echo Jalankan setup.bat dulu & pause & exit /b 1)
if exist "..\app\web\realtime_input.html" copy /y "..\app\web\realtime_input.html" "app\src\main\assets\index.html" >nul
if exist "..\app\web\vrm" xcopy /y /q /s /i "..\app\web\vrm" "app\src\main\assets\web\vrm\" >nul
if exist "..\app\web\vendor" xcopy /y /q /s /i "..\app\web\vendor" "app\src\main\assets\web\vendor\" >nul
if exist "..\app\web\bg" xcopy /y /q /s /i "..\app\web\bg" "app\src\main\assets\web\bg\" >nul
if exist "..\lang" xcopy /y /q "..\lang\*.json" "app\src\main\assets\lang\" >nul
rem Mesin RVC ikut dibundel ke APK. Tanpa berkas ini build dihentikan.
set "RVC=..\dist\TalkCraft\models\rvc"
if not exist "%RVC%\contentvec_int8.onnx" set "RVC=..\models\rvc"
for %%F in (contentvec_int8.onnx swift.onnx) do if not exist "%RVC%\%%F" (echo %%F tidak ada. Jalankan setup.bat tanpa -Fp16, lalu build\quantize_contentvec.py. & pause & exit /b 1)
if exist app\src\main\assets\rvc rmdir /s /q app\src\main\assets\rvc
mkdir app\src\main\assets\rvc
for %%F in (contentvec_int8.onnx swift.onnx) do copy /y "%RVC%\%%F" "app\src\main\assets\rvc\" >nul || (echo Gagal menyalin %%F & pause & exit /b 1)
set "JAVA_HOME=%~dp0.tools\jdk"
set "ANDROID_HOME=%~dp0.tools\sdk"
set "ANDROID_SDK_ROOT=%~dp0.tools\sdk"
call .tools\gradle\bin\gradle.bat assembleDebug
if errorlevel 1 (pause & exit /b 1)
copy /y app\build\outputs\apk\debug\app-debug.apk TalkCraft.apk >nul
echo APK jadi: %~dp0TalkCraft.apk
"%ANDROID_HOME%\platform-tools\adb.exe" install -r TalkCraft.apk && "%ANDROID_HOME%\platform-tools\adb.exe" shell am start -n com.talkcraft.app/.MainActivity
pause

@echo off
cd /d "%~dp0"
set "ADB=%~dp0.tools\sdk\platform-tools\adb.exe"
echo [1/4] Cek koneksi HP...
"%ADB%" devices
echo.
echo [2/4] Bersihkan log lama
"%ADB%" logcat -c
"%ADB%" forward tcp:8081 tcp:8081
echo.
echo [3/4] Tes langsung ke Piper (tanpa UI)
curl -s http://127.0.0.1:8081/voice/health > health.txt
type health.txt
echo.
curl -s -X POST http://127.0.0.1:8081/speak -H "Content-Type: application/json" -d "{\"text\":\"halo, ini tes suara piper\"}" -o tes.wav
for %%F in (tes.wav) do echo ukuran tes.wav: %%~zF byte
echo.
echo ==> Sekarang di HP: matikan mic, naikkan volume media, tekan "Tes suara",
echo     lalu kirim 1 pesan chat. Setelah itu tekan tombol apa saja di sini.
pause >nul
echo.
echo [4/4] Simpan log ke log.txt
"%ADB%" logcat -d -v time > log_penuh.txt
findstr /i "talkcraft sherpa chromium console AudioTrack MediaPlayer speak" log_penuh.txt > log.txt
echo Selesai. Kirim isi health.txt, log.txt, dan beri tahu apakah tes.wav berbunyi.
pause

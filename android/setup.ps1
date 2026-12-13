$ErrorActionPreference='Stop'; $ProgressPreference='SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol='Tls12'
$R=$PSScriptRoot; $T="$R\.tools"; $M="$R\app\src\main"
New-Item -ItemType Directory -Force $T | Out-Null
function Get-Zip($url,$dest){ if(Test-Path $dest){return}
  Write-Host "Download $url"; $z="$T\dl.zip"; $x="$T\x"
  Invoke-WebRequest $url -OutFile $z -UseBasicParsing
  Expand-Archive $z $x -Force
  New-Item -ItemType Directory -Force (Split-Path $dest) | Out-Null
  Move-Item (Get-ChildItem $x | Select-Object -First 1).FullName $dest
  Remove-Item $z,$x -Recurse -Force }
Get-Zip "https://api.adoptium.net/v3/binary/latest/17/ga/windows/x64/jdk/hotspot/normal/eclipse" "$T\jdk"
Get-Zip "https://services.gradle.org/distributions/gradle-8.9-bin.zip" "$T\gradle"
Get-Zip "https://dl.google.com/android/repository/commandlinetools-win-11076708_latest.zip" "$T\sdk\cmdline-tools\latest"
$env:JAVA_HOME="$T\jdk"; $sm="$T\sdk\cmdline-tools\latest\bin\sdkmanager.bat"
Write-Host "Ketik y untuk menyetujui lisensi Android SDK"
& $sm --licenses
& $sm "platform-tools" "platforms;android-35" "build-tools;34.0.0"
if($LASTEXITCODE){throw "sdkmanager gagal"}
$lib="$M\jniLibs\arm64-v8a"
if(!(Test-Path "$lib\libllama_server.so")){
  $a=(Invoke-RestMethod "https://api.github.com/repos/ggml-org/llama.cpp/releases?per_page=30").assets |
     Where-Object {$_.name -like "*bin-android-arm64.tar.gz"} | Select-Object -First 1
  if(!$a){throw "Rilis llama.cpp android-arm64 tidak ditemukan"}
  Write-Host "Download $($a.name)"
  Invoke-WebRequest $a.browser_download_url -OutFile "$T\llama.tgz" -UseBasicParsing
  New-Item -ItemType Directory -Force "$T\llama",$lib | Out-Null
  tar -xzf "$T\llama.tgz" -C "$T\llama"
  Get-ChildItem "$T\llama" -Recurse -Filter *.so | Copy-Item -Destination $lib
  $s=Get-ChildItem "$T\llama" -Recurse -Filter llama-server | Select-Object -First 1
  if(!$s){throw "llama-server tidak ada di arsip"}
  Copy-Item $s.FullName "$lib\libllama_server.so" }
$libs="$R\app\libs"; New-Item -ItemType Directory -Force $libs | Out-Null
$sv="1.13.8"
if(!(Test-Path "$libs\sherpa-$sv.ok")){
  Write-Host "Download sherpa-onnx $sv"
  Invoke-WebRequest "https://github.com/k2-fsa/sherpa-onnx/releases/download/v$sv/sherpa-onnx-static-link-onnxruntime-$sv.aar" -OutFile "$T\sherpa.aar" -UseBasicParsing
  Move-Item "$T\sherpa.aar" "$libs\sherpa-onnx.aar" -Force
  New-Item "$libs\sherpa-$sv.ok" -ItemType File -Force | Out-Null }
$tts="$M\assets\tts"
if(!(Test-Path "$tts\tokens.txt")){
  $n="vits-piper-id_ID-news_tts-medium"
  Write-Host "Download suara Piper Indonesia"
  Invoke-WebRequest "https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/$n.tar.bz2" -OutFile "$T\tts.tar.bz2" -UseBasicParsing
  tar -xjf "$T\tts.tar.bz2" -C $T
  if($LASTEXITCODE){throw "Ekstrak suara Piper gagal"}
  Get-ChildItem "$T\$n\espeak-ng-data\*_dict" | Where-Object {$_.Name -notin "id_dict","en_dict"} | Remove-Item
  New-Item -ItemType Directory -Force "$M\assets" | Out-Null
  if(Test-Path $tts){Remove-Item $tts -Recurse -Force}
  Move-Item "$T\$n" $tts }
New-Item -ItemType Directory -Force "$M\assets\lang" | Out-Null
Copy-Item "$R\..\app\web\realtime_input.html" "$M\assets\index.html" -Force
Copy-Item "$R\..\lang\*.json" "$M\assets\lang" -Force
New-Item -ItemType Directory -Force "$M\assets\web" | Out-Null
foreach($d in "vrm","vendor","bg"){ $t="$M\assets\web\$d"; if(Test-Path $t){Remove-Item $t -Recurse -Force}; Copy-Item "$R\..\app\web\$d" $t -Recurse -Force }   # avatar VRM + three.js
Write-Host "Setup selesai. Jalankan run.bat"

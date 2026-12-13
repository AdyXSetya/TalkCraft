<div align="center">

# TalkCraft

**Asisten suara lokal dan privat dengan avatar 3D: bicara dengan LLM dan dengarkan jawabannya, dalam suara pilihanmu, lewat karakter yang bergerak dan berbicara.**

Mikrofon → LLM → text-to-speech → konversi suara (RVC) → avatar, semuanya di komputer atau HP-mu sendiri.

[![Versi](https://img.shields.io/badge/versi-2.0.0-7c6cf0)](CHANGELOG.md)
[![Windows](https://img.shields.io/badge/Windows-didukung-0078d4)](#dukungan-platform)
[![Linux](https://img.shields.io/badge/Linux-CPU%20%2B%20CUDA-e95420)](#dukungan-platform)
[![Android](https://img.shields.io/badge/Android-arm64-3ddc84)](#android)
[![Lisensi](https://img.shields.io/badge/lisensi-GPL--3.0--or--later-blue)](LICENSE)

[English](README.md) · **Bahasa Indonesia**

[Fitur](#keunggulan) · [Platform](#dukungan-platform) · [Mulai cepat](#mulai-cepat) · [Avatar](#avatar) · [Android](#android) · [Teknologi](#teknologi-yang-dipakai)

<p>
<img src="https://img.shields.io/badge/Python-3776AB?logo=python&logoColor=white" alt="Python">
<img src="https://img.shields.io/badge/Kotlin-7F52FF?logo=kotlin&logoColor=white" alt="Kotlin">
<img src="https://img.shields.io/badge/JavaScript-F7DF1E?logo=javascript&logoColor=black" alt="JavaScript">
<img src="https://img.shields.io/badge/three.js-000000?logo=threedotjs&logoColor=white" alt="three.js">
<img src="https://img.shields.io/badge/ONNX%20Runtime-005CED?logo=onnx&logoColor=white" alt="ONNX Runtime">
<img src="https://img.shields.io/badge/llama.cpp-local%20LLM-444444" alt="llama.cpp">
<img src="https://img.shields.io/badge/Android-3DDC84?logo=android&logoColor=white" alt="Android">
</p>

<table align="center">
<tr>
<td align="center" valign="middle"><img src="docs/screenshot.png" alt="TalkCraft di desktop" width="640"><br><sub>Desktop (Windows / Linux)</sub></td>
<td align="center" valign="middle"><img src="docs/screenshot-mobile.png" alt="TalkCraft di Android" width="230"><br><sub>Android</sub></td>
</tr>
</table>

</div>

---

## Apa fungsinya

TalkCraft adalah *mesin*, bukan model. Kamu membawa model bahasa (file GGUF apa pun yang bisa dijalankan [llama.cpp](https://github.com/ggml-org/llama.cpp)) dan, kalau mau, suara RVC. TalkCraft menyatukan semuanya di balik antarmuka web yang bersih:

1. **Mendengar** – hidupkan mikrofon (ambang suara dan jeda diam bisa diatur) atau cukup mengetik.
2. **Berpikir** – LLM berjalan lokal lewat `llama-server`. Input audio dan gambar bisa dipakai bila modelmu punya berkas `mmproj`. Mode berpikir bisa dihidupkan atau dimatikan per pesan.
3. **Berbicara** – jawaban dibacakan suara dasar [Piper](https://github.com/OHF-Voice/piper1-gpl) (bahasa apa pun) lalu diubah ke suara RVC pilihanmu.
4. **Tampil** – avatar 3D opsional (VRM atau PMX/MMD) menggerakkan mulut mengikuti suara, menampilkan emosi yang dipilih AI, dan bisa menari dengan animasimu.

### Keunggulan

- **Sepenuhnya lokal.** Setelah build satu kali, tidak perlu internet untuk menjalankannya.
- **Model dibawa sendiri.** LLM, suara RVC, dan suara Piper adalah *data*: pilih dari dropdown atau arahkan ke folder mana pun di drive mana pun. Tidak ada yang dibundel.
- **RVC tanpa PyTorch saat berjalan.** Konversi suara memakai ONNX Runtime (ContentVec + pitch Swift + suaramu), jadi aplikasi jadinya kecil dan portabel.
- **Impor suara dari UI.** Seret `.pth` RVC (dan `.index`) ke kartu suara; otomatis dikonversi ke ONNX (sekitar 25–60 dtk per suara).
- **Avatar 3D.** Muat model VRM atau PMX (MMD) dan animasi `.vrma` / `.vmd` / `.bvmd` milikmu sendiri, lengkap dengan sinkron bibir, ekspresi, musik opsional per animasi, dan fisika rambut/pakaian. Lihat [Avatar](#avatar).
- **Aplikasi Android.** Alur yang sama berjalan offline di HP arm64. Lihat [Android](#android).
- **Teks sinkron dengan suara.** Opsional: tiap kalimat muncul tepat saat suaranya mulai diputar.
- **"Siap" benar-benar siap.** Lampu status hijau baru menyala setelah LLM termuat, suara dipanaskan, dan uji otomatis Piper → RVC lulus.
- **Obrolan yang menyembuhkan diri.** Generasi yang macet atau berputar-putar dideteksi, dibatalkan, dan diulang otomatis.
- **UI multibahasa.** Inggris dan Indonesia sudah ada; tambah bahasa dengan menyalin satu berkas JSON ([lang/README.md](lang/README.md)). Tema terang dan gelap.
- **Portabel.** Hasil build satu folder dengan Python dan `llama-server` sendiri; Python sistem tidak diperlukan.

## Teknologi yang dipakai

| Lapisan | Desktop (Windows / Linux) | Android |
|---|---|---|
| **Bahasa** | Python 3 (runtime mandiri pribadi, `http.server` bawaan Python), JavaScript | Kotlin 2.0 di JDK 17 |
| **Antarmuka** | Satu halaman HTML/CSS/JavaScript, tanpa framework, i18n Inggris dan Indonesia | Halaman yang sama di dalam `WebView` Android |
| **LLM** | [llama.cpp](https://github.com/ggml-org/llama.cpp) `llama-server` (CUDA, Vulkan, atau CPU), API kompatibel OpenAI | llama.cpp untuk arm64, dijalankan sebagai proses native |
| **Text-to-speech** | [Piper](https://github.com/OHF-Voice/piper1-gpl) (`piper-tts`) | [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx) yang menjalankan suara Piper |
| **Konversi suara** | RVC di [ONNX Runtime](https://onnxruntime.ai/) (DirectML di Windows): ContentVec + pitch SWIFT + suaramu, dengan NumPy dan soxr; tanpa PyTorch saat berjalan | Rantai RVC yang sama diporting ke Kotlin di ONNX Runtime Android 1.22 (CPU, INT8 opsional) |
| **Avatar** | WebGL dengan [three.js](https://threejs.org/) 0.169 dan [three-vrm](https://github.com/pixiv/three-vrm) 3.3; kode PMX, VMD/BVMD, dan fisika buatan sendiri | Kode yang sama di WebView |
| **Server lokal** | `ThreadingHTTPServer` di `127.0.0.1` | Server Kotlin kecil di atas `ServerSocket` (endpoint sama) |
| **Build** | Skrip PowerShell dan Bash, [uv](https://github.com/astral-sh/uv) | Gradle 8.9, Android Gradle Plugin 8.7, `compileSdk` 35, `minSdk` 28, `arm64-v8a` |

Tanpa Electron, Flutter, atau React Native: aplikasi desktop adalah proses Python dengan jendela browser, dan APK-nya cangkang Kotlin tipis di sekitar UI web yang sama, jadi keduanya tetap kecil.

### Cara kerjanya

```mermaid
flowchart LR
    IN["Mikrofon atau teks"] --> UI["UI web"]
    UI --> SRV["Server lokal"]
    SRV --> LLM["LLM · llama.cpp"]
    LLM --> TTS["Piper TTS"]
    TTS --> RVC["RVC · ONNX Runtime"]
    RVC --> OUT["Suara"]
    RVC --> AV["Avatar 3D · three.js"]
    LLM -. tag emosi dan pose .-> AV
```

## Dukungan platform

| Platform | Status | Catatan |
|---|---|---|
| **Windows 10/11 (x64)** | Dirilis | Konversi suara di GPU lewat DirectML (GPU merek apa pun, otomatis jatuh ke CPU). Varian `llama-server` dipilih otomatis: CUDA, Vulkan, atau CPU. |
| **Linux, CPU** | Diuji di WSL2 (Ubuntu) | Build, jalan, suara, alat impor, dan pengemasan terverifikasi. |
| **Linux, NVIDIA CUDA** | Diuji di WSL2 (RTX 3050 Laptop, 4 GB) | LLM berjalan di GPU; konversi suara berjalan di CPU. |
| **Android 9+ (arm64)** | Baru di 2.0 | Chat offline, mikrofon, Piper, dan konversi suara di CPU langsung di HP. Baru diuji di HP penulis; lihat [Android](#android). |
| Linux, AMD (Vulkan / ROCm) | **Belum diuji** | Skrip setup bisa mengunduh varian llama.cpp ini, tetapi belum ada yang memverifikasinya. |
| Desktop Linux asli, aarch64, konversi suara di GPU (`--ort cuda`) | **Belum diuji** | Eksperimental atau belum terverifikasi. |

"Diuji" berarti diukur di laptop penulis (RTX 3050 Laptop, 4 GB). Contohnya sekitar **60 token/dtk** untuk model 2,7 GB di CUDA lewat WSL2, dan konversi suara di CPU sekitar **0,5× durasi audio** setelah pemanasan sekali. Angka di perangkatmu akan berbeda.

## Mulai cepat

TalkCraft mengunduh semua yang dibutuhkan saat pertama kali dirakit (llama.cpp, berkas pendukung RVC dari Applio, satu suara Piper, dan Python pribadi). Siapkan **beberapa GB unduhan dan sekitar 8 GB ruang kosong** untuk build pertama; folder `dist/TalkCraft` hasil akhirnya sekitar 3 GB.

### Windows

Klik dua kali `setup.bat`, atau jalankan dari terminal:

```bat
setup.bat                  :: siapkan semuanya, lalu build
setup.bat -Llama cpu       :: llama-server khusus CPU (PC tanpa GPU yang didukung)
setup.bat -Llama vulkan    :: AMD / Intel Arc
setup.bat -SetupOnly       :: hanya unduh bahan build
```

Setelah selesai, jalankan `dist\TalkCraft\start.bat`. Build memakai PowerShell bawaan Windows; tidak perlu memasang Python. Jendela aplikasi dibuka di Microsoft Edge bila tersedia; kalau tidak, TalkCraft mencetak alamat yang bisa dibuka di browser mana pun.

### Linux / WSL2

```bash
sudo apt install curl ca-certificates tar libgomp1    # minimum Ubuntu / Debian
cd TalkCraft
./setup.sh                                            # memilih varian llama.cpp otomatis
./setup.sh --llama cpu                                # paksa CPU
./setup.sh --llama cuda                               # NVIDIA (driver 570+ untuk CUDA 12.8)
./dist/TalkCraft/start.sh
```

Taruh proyek di dalam filesystem Linux (misalnya `~/TalkCraft`), bukan di `/mnt/c`, kalau tidak build akan lambat.

**Tips WSL2**

- Jalankan `./dist/TalkCraft/start.sh --no-browser`, lalu buka alamat `http://127.0.0.1:<port>` yang tercetak di browser Windows.
- Untuk memastikan GPU terlihat di WSL2, jalankan `nvidia-smi`. Kalau kartumu terdaftar, `--llama cuda` bisa memakainya.
- Mikrofon diambil oleh browser *Windows*-mu, jadi mikrofon fisik yang tidak muncul di sana juga tidak akan jalan di TalkCraft.

### Pertama kali dijalankan

1. **Pilih LLM.** Klik tombol folder di kartu **Model AI** lalu pilih folder berisi berkas `.gguf` (atau subfolder seperti `<nama>/model.gguf` plus `mmproj.gguf` opsional). Foldernya boleh di drive mana pun.
2. **Tambah suara (opsional).** Pakai **Tambah suara…** (atau seret berkas `.pth` dan `.index` ke kartu). Tanpa suara, kamu mendengar suara Piper apa adanya.
3. **Pilih suara dasar Piper.** Taruh berkas `<nama>.onnx` dan `<nama>.onnx.json` dari [daftar suara Piper](https://huggingface.co/rhasspy/piper-voices) ke `models/tts` lalu pilih salah satu. Bahasa jawaban yang diucapkan mengikuti suara ini.
4. Ketik pesan atau hidupkan mikrofon. Balasan pertama setelah start lebih lambat karena suara sedang dipanaskan (bilah status menunjukkan progresnya).

> Pakai headset atau earphone supaya suara asisten tidak masuk kembali ke mikrofon.

## Avatar

Buka tab **Chat** untuk melihat avatar di samping percakapan (seret pembatas untuk mengubah ukuran, atau sembunyikan dengan tombol ikon orang di header chat). Semuanya diatur di **Setelan → Avatar**; berkas yang kamu tambahkan disimpan di `data/avatar/`.

| Apa | Format | Catatan |
|---|---|---|
| Model | `.vrm`, atau model PMX dalam `.zip` | Satu VRM kecil sudah disertakan. Untuk PMX, zip folder modelnya (`.pmx` beserta tekstur). Zip berisi beberapa `.pmx` memakai yang paling lengkap sebagai karakter; sisanya (payung, senjata, aksesori) bisa dipegang di tangan atau dipasang di punggung. |
| Animasi | `.vrma`, `.vmd`, `.bvmd` | Gerakan MMD dipetakan ke model VRM dan diputar di model PMX dengan IK. Tambahkan berkas musik dengan nama yang sama agar diputar sinkron. |
| Latar | gambar, GIF, video | Video dibisukan, diulang, dan dijeda saat tersembunyi. |

- **Ekspresi dari AI.** Asisten bisa menaruh tag emosi seperti `[[happy]]` dan tag pose `{{pose}}` di jawabannya; tag dihapus dari teks yang tampil dan dipakai untuk wajah dan pose. Bentuk mulut mengikuti audio suara yang sebenarnya.
- **Fisika PMX.** Rambut dan pakaian memakai rigid body dan joint yang tersimpan di modelnya, jadi tidak perlu setelan per model. Kalau model yang berat bergerak terlalu liar, turunkan **Ayunan** dan naikkan **Redaman** di Setelan → Avatar (disimpan per model).
- **Isi model PMX.** Morph pakaian (misalnya melepas jas hujan), sakelar kacamata, dan daftar tampil/sembunyi untuk setiap material model.
- Di **Android** avatar mati secara bawaan; nyalakan dengan tombol ikon orang di header chat.

Model dan animasi tidak dibundel dan tetap memiliki lisensinya sendiri. Periksa aturan pembuatnya sebelum memakai atau membagikannya.

## Android

TalkCraft 2.0 menyertakan aplikasi Android (Kotlin + WebView) di [`android/`](android/README.md) yang memakai ulang UI desktop dan menjalankan alurnya di HP tanpa internet: llama.cpp untuk LLM, Piper lewat sherpa-onnx, dan RVC lewat ONNX Runtime di CPU.

1. Build APK di PC Windows dengan `android\setup.bat` dan `android\run.bat` (rincian di [android/README.md](android/README.md)).
2. Buka aplikasinya lalu impor LLM (dan berkas `mmproj` bila ingin input mikrofon dan gambar), suara Piper, dan suara RVC lewat pemilih berkas. Tidak perlu menyalin apa pun secara manual.
3. Suara RVC diimpor dalam bentuk ONNX (`.zip` berisi `voice.onnx` + `meta.json`); konversi `.pth` di PC dulu. Tanpa suara RVC, kamu mendengar suara Piper biasa.

Batasan: hanya arm64, konversi suara hanya di CPU dan bisa lebih lambat dari waktu nyata di HP kelas menengah (coba berkas INT8), belum ada pencarian `index.npy`, suara Piper terbatas pada fonem Indonesia dan Inggris, dan belum ada foreground service, jadi biarkan aplikasi tetap terbuka saat bekerja.

## Konfigurasi

Pengaturan ada di `config.json` di samping `start.bat` / `start.sh`. Pilihan dari UI (folder, bahasa, tema) disimpan di `data/settings.json` dan menang atas `config.json`.

| Kunci | Arti |
|---|---|
| `ui_port` | Port UI yang diinginkan (port bebas dipilih otomatis bila terpakai). |
| `llm.ctx` | Ukuran konteks. |
| `llm.ngl_override` | Paksa jumlah layer yang dipindah ke GPU (`0` = otomatis). |
| `llm.cpu_only` | Jalankan LLM hanya di CPU. |
| `llm.models_dir` | Folder LLM (bisa juga diubah dari UI). |
| `llm.think_budget`, `llm.no_think` | Biarkan `-1` / `false`: mode berpikir diatur dari UI per permintaan. Batas di level server akan menimpanya. |
| `voice.enabled` | Hidupkan atau matikan balasan bersuara. |
| `voice.provider` | Provider ONNX Runtime: `auto`, `dml` (Windows), `cuda` (eksperimental), `cpu`. |
| `voice.warmup`, `voice.warmup_max_sec` | Pra-kompilasi suara untuk input sepanjang ini supaya balasan pertama tidak lambat. |
| `voice.index_rate`, `voice.protect`, `voice.pitch` | Kekuatan retrieval RVC, perlindungan konsonan, dan geser nada (semiton). |

Log ditulis ke `data/logs/` (`start.log`, `server.log`, `llama.log`).

## Membuat paket untuk dibagikan

*Paket* adalah mesin saja: runtime, app, bahasa, berkas pendukung konversi suara, model Piper, dan alat impor suara. **Tidak ada LLM dan tidak ada model suara di dalamnya**, jadi tidak ada yang tidak boleh kamu sebarkan ikut terbawa.

```bash
./build/pack.sh --tar             # Linux: dist/TalkCraft-paket + .tar.gz
./build/pack.sh --no-tools --tar  # lebih kecil: tanpa alat impor suara
```

```powershell
powershell -ExecutionPolicy Bypass -File .\build\pack.ps1 -Zip      # Windows
```

Paket mengikuti varian `llama-server` yang kamu build (CUDA, Vulkan, atau CPU), jadi buat paket terpisah per varian. Pengemasan memeriksa bahwa tidak ada `.pth`, `.index`, atau `.gguf` yang terselip, lalu menulis `SHA256SUMS.txt`.

## Susunan proyek

```
setup.bat / setup.sh     build satu langkah (Windows / Linux)
start.bat / start.sh     jalankan hasil build (dari dist/TalkCraft)
config.json              pengaturan bawaan
app/                     launcher, server, pengelola LLM, RVC ONNX, UI web, avatar (app/web/vrm)
lang/                    bahasa UI (en, id)
build/                   skrip build, setup, pengemasan, dan uji
android/                 aplikasi Android (Kotlin) dan skrip bantunya
docs/                    screenshot dan catatan rilis
```

Folder hasil `deps/` (bahan build yang diunduh) dan `dist/` (hasil build) diabaikan git.

## Pemecahan masalah

| Gejala | Yang dilakukan |
|---|---|
| "No model" di kartu Model AI | Klik **Pilih folder model…** dan pilih folder berisi `.gguf`. |
| Balasan pertama lambat | Wajar: suara dipanaskan sekali tiap start (sekitar 40 dtk di CPU). Tunggu lampu status hijau. |
| `--llama cuda` tetapi LLM terasa lambat | Cek `nvidia-smi` menunjukkan `llama-server` memakai memori GPU. Di WSL2 perlu driver NVIDIA Windows yang baru (570+ untuk CUDA 12.8). |
| Meter mikrofon diam di WSL2 | Browser Windows yang memegang mikrofon; cek pengaturan input Windows dan izin browser. |
| Folder suara berupa symlink menampilkan ".pth belum dikonversi" | Sudah diperbaiki di 1.0.0 (symlink diikuti); perbarui lalu tekan refresh. |
| Rambut atau pakaian avatar PMX bergetar atau terbang | Setelan → Avatar: turunkan **Ayunan** (coba 50–70%) dan naikkan **Redaman** (coba 150–200%), atau matikan fisika. |
| `start.bat` mengeluh berkas app tidak ada | `dist`-mu lebih lama dari source. Jalankan `refresh-dist.bat`, atau build ulang. |
| Unduhan build gagal | Jalankan perintah yang sama lagi; unduhan yang selesai dipakai ulang. `--force` / `-Force` memasang ulang bahan build. |

## Pakai suara dengan bertanggung jawab

Konversi suara bisa meniru orang sungguhan. Pakai hanya suara RVC yang kamu buat sendiri atau yang kamu punya izin eksplisit untuk memakainya, jangan menyamar atau menyesatkan orang lain, dan beri tahu orang bila suaranya sintetis. Bila kamu memakai kode Applio resmi (seperti yang dilakukan build TalkCraft), kamu juga terikat [Terms of Use Applio](https://github.com/IAHispano/Applio/blob/main/TERMS_OF_USE.md). Suara dan model yang kamu muat tetap memiliki lisensinya sendiri.

## Kredit dan perangkat lunak pihak ketiga

TalkCraft berdiri di atas [llama.cpp](https://github.com/ggml-org/llama.cpp), [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx) (Android), [three.js](https://threejs.org/) dan [three-vrm](https://github.com/pixiv/three-vrm) (avatar), [Applio / RVC](https://github.com/IAHispano/Applio), [Piper](https://github.com/OHF-Voice/piper1-gpl), [ONNX Runtime](https://onnxruntime.ai/), [uv](https://github.com/astral-sh/uv), dan [PyTorch](https://pytorch.org/) (hanya saat build). Pustaka avatar disertakan di `app/web/vendor` supaya avatar jalan offline; sisanya tidak disimpan di repositori ini dan diunduh oleh skrip setup. Lihat [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) untuk lisensinya.

## Lisensi

Hak cipta © 2026 AdyXSetya. TalkCraft adalah perangkat lunak bebas di bawah **GNU General Public License v3.0 atau lebih baru**; lihat [LICENSE](LICENSE).

Pilihan ini mengikuti salah satu dependensi: runtime Piper (`piper-tts`) yang dipasang dan dipakai TalkCraft berlisensi GPL-3.0-or-later, begitu juga fonemizer espeak-ng yang tertanam di dalamnya. Model dan suara yang kamu muat *tidak* tercakup lisensi ini.

Perubahan dicatat di [CHANGELOG.md](CHANGELOG.md).

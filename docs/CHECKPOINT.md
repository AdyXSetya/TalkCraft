# CHECKPOINT (selalu snapshot penuh; BACA SELURUH FILE INI + app/rvc_onnx.py + build/build.ps1 SEBELUM bertindak)

## ATURAN KERJA (dari kesalahan sesi sebelumnya)
- Jangan menulis kode paralel/tiruan untuk hal yang sudah ada di zip (mis. rantai contentvec+swift+voice sudah ada: app/rvc_onnx.py).
- Semua langkah manual HARUS masuk build\build.ps1 / skrip di zip. User tidak boleh copy-paste file/perintah manual.
- Setiap sesi berakhir dengan zip baru yang berisi SEMUA file + CHECKPOINT.md ini diperbarui (status jujur: apa yang diuji, di mana).
- Bahasa: Indonesia.

## Lingkungan user (Windows) - FAKTA
- Proyek: C:\Users\User\Downloads\namaapp (zip ini). Instalasi lama: C:\Users\User\Downloads\modelai\llm  (= argumen -Llm).
- Ada 3 python berbeda, jangan tertukar:
  1) modelai\llm\voice\venv   = venv SUARA (setup_voice.ps1): torch+transformers cocok dgn Applio. DIPAKAI untuk ekspor ONNX.
  2) modelai\llm\venv          = venv pangkas LLM. JANGAN dipakai ekspor.
  3) dist\TalkCraft\runtime\python = python embeddable hasil build (onnxruntime-directml, soxr, numpy, piper). Jangan dipasangi apa pun manual; pakai untuk uji akhir.
- Model suara user: zeta.pth (RVC v2, f0, 40 kHz) ada di dist\TalkCraft\models\voices\zeta.pth (sisa build torch).
- Applio asli ada di modelai\llm\voice\applio (ekspor memerlukannya; paket onnx tidak menyertakan Applio).

## STATUS (CP5) - yang SUDAH TERBUKTI
- Ekspor di mesin user BERHASIL (log asli): embedder -> contentvec.onnx (378 MB) + swift.onnx; voice zeta.pth -> voice.onnx (111 MB), sr 40000,
  waktu ekspor 25 s, panjang keluaran 80000 (sesuai), korelasi spektrum ONNX vs torch 0.9970. Fix LayerNorm (export_rvc_onnx.py) BEKERJA.
  Warning DeprecationWarning/TracerWarning/constant-folding aman (kini disenyapkan di skrip).
- Prasyarat ekspor yang sempat kurang: `onnx` + `onnxruntime` di venv suara -> kini dipasang OTOMATIS oleh build.ps1.
- Signature model hasil ekspor (diperiksa dari file asli):
  contentvec: wav[1,n] float -> feats[1,t,768];  swift: audio[1,samples], fmin, fmax (skalar -> kirim np.asarray 0-dim) -> pitch(double), confidence;
  voice: phone[1,t,768], phone_lengths[1], sid[1], pitch[1,t] int64, nsff0[1,t] float -> audio[1,1,s]   (input `rate` ikut terbuang oleh tracing; Runner.run menyaring feed).
  Semua panjang-dinamis (diuji 0.5-12 s).
- Uji OnnxRVC.convert ASLI dengan model ekspor user (sandbox, CPU saja): panjang keluaran cocok, tanpa NaN, selftest_rvc_onnx.py LULUS.
  Kecepatan CPU sandbox: ~1.6-3x durasi audio (+ warmup ~12-16 s). Belum real-time di CPU -> alasan DirectML/GPU.
- Catatan teknis: swift berjalan ~62.5 fps (hop 256@16k); rvc_onnx.py sudah menginterpolasi ke grid 100 fps (swift_f0). Jangan memasangkan f0 swift langsung ke feats.

## BELUM DIUJI
- Kualitas suara (A/B didengar vs jalur torch Applio), DirectML/GPU nyata di mesin user, X-Rvc-Ms di server asli, index.npy/retrieval (ekspor tanpa --index),
  build.ps1 versi CP5 ini (perubahan ditulis di sandbox Linux, sintaks belum dijalankan PowerShell), hapus Applio dari paket final.

## YANG BERUBAH DI CP5
- build/build.ps1 (engine onnx): ekspor sepenuhnya otomatis. Python ekspor = <Llm>\voice\venv (fallback voice\applio\venv; TIDAK lagi <Llm>\venv); cek torch+transformers,
  pasang onnx+onnxruntime otomatis bila kurang; ekspor embedder+swift ke dist\TalkCraft\models\rvc; tanpa -Voices otomatis mengekspor tiap .pth
  yang ditemukan di dist\TalkCraft\models\voices dan <Llm>\voice\models ke models\voices\<nama>\ (lewati yang sudah ada kecuali -Force);
  di akhir menjalankan build\test_rvc_real.py dgn python embeddable (lewati dgn -SkipTest). Python ekspor tidak ketemu = build berhenti dgn pesan jelas.
- build/test_rvc_real.py (BARU): uji OnnxRVC asli + model ekspor sungguhan; mencetak device (DirectML aktif atau jatuh ke CPU), waktu per panjang, faktor RT; opsi --wav.
- build/export_rvc_onnx.py: warning torch disenyapkan (tidak ada perubahan logika).

## LANGKAH BERIKUTNYA (urut)
1) User: `powershell -ExecutionPolicy Bypass -File .\build\build.ps1 -Llm C:\Users\User\Downloads\modelai\llm` lalu kirim seluruh output (termasuk blok "Uji RVC": device + ms).
   Bila build.ps1 error sintaks/jalur, perbaiki di zip (jangan minta langkah manual).
2) A/B suara: jalankan start.bat, bandingkan engine onnx vs torch (config voice.engine), baca X-Rvc-Ms.
3) DirectML: pastikan device "DmlExecutionProvider" di log/test; kalau jatuh ke CPU kirim log; tuning bucket/provider/threads/fp16.
4) Index/retrieval: sertakan .index bersama .pth lalu uji index_rate.
5) Hapus Applio dari paket final (engine onnx sudah tidak menyalinnya).

## CP6 (sesi log pertama dari mesin user)
BUKTI dari log asli: ONNX jalan; embedder+voice = DmlExecutionProvider (GPU), f0 (swift) = CPU. Warmup 3477 ms; TTS 164 / RVC 728 ms (kalimat pendek, suara default kobo).
Di UI "Tes suara" suara zeta: RVC 2826 ms -> dugaan: suara kedua belum dipanaskan (kompilasi DML saat pertama dipakai) dan/atau rebutan GPU dgn llama (ngl 99). BELUM dipastikan: uji ulang Tes suara 2x.
llama.log: tg 70-75 t/s, token pertama ~0.4-0.5 s. Saat TTS/RVC berjalan di akhir generasi tg_3s turun ke 4-19 t/s (rebutan GPU).
BUG: jawaban terpotong di max_tokens 512 karena thinking menghabiskan token (contoh 'kegiatan ser').
Perubahan CP6: server._send menelan ConnectionAborted (log berisik); warmup semua suara + max_voices 4; teks nvidia-smi dihapus dari UI; config llm.no_think=true (kembalikan false bila mau thinking).
Belum diuji (disunting di sandbox Linux, py_compile OK saja).

## CP6b
UI: default ambang 0.025, jeda 2 dtk, max token 4096, system prompt persona gadis natural (tanpa menyebut AI). Checkbox Berpikir + budget (per-request: chat_template_kwargs.enable_thinking + thinking_budget_tokens; sumber: diskusi/PR llama.cpp, BELUM diuji di build user).
config.json: no_think=false, think_budget=-1 (jangan set di server: --reasoning-budget menimpa per-request).

## CP6c - hasil uji di mesin user (log asli)
- Kedua suara (kobo, zeta) dipanaskan di DmlExecutionProvider; RVC 850-1100 ms (sebelumnya 2826 ms = kompilasi dingin zeta). f0 swift di CPU.
- Per-request thinking BEKERJA: think on budget 256 -> ~267 token, 4.5 dtk utk jawaban 6 kata; think off -> 14 token, 0.5 dtk, token pertama 300 ms. tg stabil ~70 t/s, tidak ada jawaban terpotong lagi.
- Persona (gadis natural, tanpa menyebut AI) terdengar sesuai.
- Rekomendasi: default thinking OFF untuk obrolan suara (belum diubah; tunggu keputusan user).
- BARU: build/measure.ps1 (Fase 0: ukuran per folder/file/paket, sisa torch/Applio/.pth, opsi -Net cek koneksi keluar). BELUM dijalankan (pwsh tidak ada di sandbox).
- LANGKAH BERIKUTNYA: jalankan measure.ps1 (+ -Net saat app jalan), kirim output -> tentukan pemangkasan (fp16 contentvec, buang sisa, index.npy), lalu Fase 3 (LLM/llama.cpp) dan Fase 4 (pengemasan).

## CP6d - hasil measure.ps1 di mesin user (9328 MB total)
- runtime\python 4030 MB: nvidia 2375, torch 425, onnxruntime 374 (termasuk onnxruntime_providers_cuda.dll 306 -> sisa onnxruntime-gpu, bentrok dgn -directml), llvmlite/scipy/torchcrepe/faiss/transformers/sklearn/matplotlib/numba = SISA build torch lama. build.ps1 TIDAK membersihkan site-packages -> HARUS dibuat bersih (buang folder lalu pip install hanya yang perlu).
- runtime\llama 1361 MB: ggml-cuda.dll 761 + cublasLt 452 + cublas 95. Keputusan CUDA vs Vulkan belum diambil (Fase 3).
- models 3486 MB: model.gguf 1642, mmproj 940, contentvec.onnx 360 (fp16 -> ~180), voice.onnx ~110 x2, index.npy ~26 x2, Piper 60. Sisa .pth/.index lama ~215 MB.
- data\browser 451 MB = profil Edge hasil runtime (bukan paket). Ada component_crx_cache -> Edge sendiri mengakses jaringan; tambah flag --disable-component-update --disable-background-networking. Kosongkan data\ saat pengemasan.
- Belum dijalankan: measure.ps1 -Net.
## KEPUTUSAN DESAIN (usulan, menunggu persetujuan user)
- Ganti LLM: models\llm\<nama>\model.gguf (+mmproj.gguf opsional, model.json opsional); dropdown + rescan di UI; ganti = restart llama-server; HAPUS -ngl 99 tetap (biarkan llama fit VRAM). Pengelolaan llama dipindah ke server.py atau launcher dengar perintah.
- Suara baru: (1) folder ONNX drop-in + rescan (sudah ada); (2) impor .pth(+.index) lewat 'Voice Import Tool' terpisah (torch CPU + exporter, tools\, ~0.5 GB, tidak ikut paket utama). Hanya RVC v2 + f0; v1/non-f0 ditolak dgn pesan jelas.

## CP6e - dukungan model RVC v1 (alasan: model komunitas/Discord banyak yang v1)
- export_rvc_onnx.py: embedder kini punya 2 keluaran (feats 768 = v2, feats256 = final_proj(last_hidden_state) = v1; ditulis juga embedder.json). Suara: terima v1 & v2 (hidden 256/768); tanpa-f0 tetap ditolak dgn pesan jelas.
- rvc_onnx.py: VoiceModel membaca meta.version; v1 memakai keluaran feats256; index.npy dgn dimensi tak cocok diabaikan (log); embedder lama tanpa feats256 + suara v1 -> RuntimeError jelas ('build.ps1 -Force'); suara v2 tetap jalan dgn embedder lama.
- build.ps1: embedder diekspor ulang otomatis bila embedder.json belum ada (jadi build berikutnya otomatis memperbarui contentvec.onnx).
- selftest_rvc_onnx.py diperluas (v1, embedder lama): SEMUA LULUS di sandbox (CPU, model tiruan).
- ASUMSI BELUM DIVERIFIKASI: Applio v1 = final_proj(last_hidden_state) (sesuai ingatan jalur pipeline Applio); HubertModelWithFinalProj punya atribut final_proj; Synthesizer menerima text_enc_hidden_dim=256. Perlu uji dgn model v1 asli + dengarkan.
- LANGKAH: jalankan build.ps1 (ekspor ulang embedder otomatis), ekspor satu model v1 asli, dengarkan/A-B.

## Pemilih LLM + UX (sesi ini)
- app/llm_manager.py (baru): memindai models\llm\<nama>\ (model.gguf / .gguf apa saja non-mmproj, mmproj.gguf, model.json opsional: ctx, think_budget, no_think, kv_quant, title). .gguf lepas (susunan lama) tetap dikenali.
- llama-server kini dijalankan & di-restart oleh server.py (bukan launcher). Pilihan tersimpan di data\settings.json. -ngl TIDAK dipatok (auto-fit); bila llama-server tak punya --fit, jatuh ke -ngl 99 + peringatan di log. Patokan manual: llm.ngl_override (atau build.ps1 -Ngl).
- Endpoint: GET /llm (status+daftar), POST /llm/select, POST /app/open {llm|voices} (cek Origin). GET /voices kini memuat `pending` (.pth belum dikonversi).
- UI: dropdown Model AI + ↻ + 📂, status memuat/siap/gagal dgn pesan jelas, kirim diblokir saat belum siap, ganti model mereset obrolan & mematikan mic, badge audio dari /props. Suara: tombol 📂 + peringatan bila ada .pth belum dikonversi.
- build.ps1: model ditaruh di models\llm\<stem>\ (susunan lama model.gguf/mmproj.gguf dimigrasi/dihapus); folder model lain tidak disentuh; config: llm.default_model (+ngl_override bila -Ngl).
- DIUJI: server.py + llama-server PALSU (Linux): ganti model, model rusak -> error jelas, model teks-saja, origin asing 403, llama ikut mati. BELUM diuji di Windows asli / llama.cpp asli (terutama --fit & restart ~5 dtk) dan build.ps1 baru.
- BELUM: Voice Import Tool (.pth -> UI), data\ kosong saat kemas, flag Edge offline, site-packages bersih.

## Voice Import Tool (sesi ini)
- build/make_tools.ps1 (baru, opsional): merakit dist\TalkCraft\tools\ = Python embeddable + torch CPU + onnx + faiss + scikit-learn + Applio (kode saja) + export_rvc_onnx.py. Ada uji impor akhir (torch/onnxruntime/faiss + `from rvc.lib.algorithm.synthesizers import Synthesizer`). Jalankan: `build\make_tools.ps1 -Llm <llm>`. TIDAK ikut paket sebar kalau tidak mau.
- app/voice_import.py (baru): antrean konversi satu-satu di thread latar; memanggil tools\python\python.exe tools\export_rvc_onnx.py voice ...; log per suara di data\logs\import_<nama>.log; ekspor gagal -> folder setengah jadi dihapus; pesan galat diringkas (friendly_error: ditolak non-f0, pickle tak aman, bukan model RVC, modul kurang). Setelah sukses suara dipanaskan (warmup).
- server.py: GET/POST /voice/import, POST /voice/upload?filename= (hanya .pth/.index, basename disaring, maks 600 MB, cek Origin). GET /voices memuat `pending`.
- UI: tombol "＋ Tambah suara…" + seret-lepas ke kartu suara; progres "Mengonversi X… N dtk"; daftar gagal + alasan; tombol "Konversi" untuk .pth yang tertinggal; pesan jelas bila alat belum terpasang.
- DIUJI: server + alat PALSU (Linux): unggah, path traversal ditolak, antrean 4 berkas (sukses/ditolak/pickle/sukses), pending benar. BELUM diuji: make_tools.ps1 di Windows, torch CPU asli, ekspor v1 asli (asumsi final_proj(last_hidden_state) masih perlu didengar).
- Keamanan: torch.load(weights_only=True) dipertahankan di export_rvc_onnx.py (model Discord = pickle tak tepercaya). Jangan diubah ke weights_only=False.
- BELUM: data\ kosong saat kemas, flag Edge offline, site-packages bersih (langkah 1 rencana lama).

## Perbaikan make_tools (hasil log user)
- BUG: pemangkasan torch menghapus torch\testing\_internal -> `import torch` gagal (ModuleNotFoundError torch.testing._internal). Kini hanya torch\include dan lib\*.lib yang dibuang. Marker .tools_ok_v2 memaksa pasang BERSIH (site dihapus dulu) sehingga tools\ rusak lama otomatis diperbaiki.
- torch di tools\ dipin ke versi yang sama dgn <Llm>\voice\venv (torch.__version__ tanpa +cu), kalau venv ada. Uji akhir kini juga menjalankan torch.onnx.export(dynamo=False) kecil.
- make_tools.ps1 kini dipanggil otomatis oleh build.ps1 (engine onnx). -NoTools untuk melewati (paket sebar). Kegagalan tools hanya PERINGATAN, build utama tetap sukses.
- Catatan ukuran: models\llm sekarang berisi SEMUA folder model (e2b + e4b = 7,56 GB); hapus folder yang tak dipakai. runtime\python masih 3,94 GB (sisa torch lama) -> langkah pembersihan berikutnya.

## cp10: tools\ kosong (laporan user)
- Gejala: import_*.log -> No module named 'numpy'; tools\python\Lib\site-packages TIDAK berisi numpy/torch. Dugaan penyebab (belum terbukti): cp9 mengosongkan site lalu memin torch ke versi venv Applio; kalau pin gagal diunduh, pemasangan berhenti dan build hanya mencetak satu baris peringatan.
- Perbaikan: make_tools fallback ke torch tanpa pin; build.ps1 mencetak peringatan kuning + pemeriksaan akhir (.tools_ok_v2); voice_import.tool_ready() kini memeriksa torch & numpy di site-packages (UI jujur bila alat tak lengkap); pesan tertinggal 'make_tools.ps1 -Force' diganti 'build.ps1'.
- Bila masih gagal: jalankan `build\make_tools.ps1 -Llm <llm>` LANGSUNG (keluaran tak tertimbun) dan kirim pesan galatnya.

## cp11: torchaudio
- Log user: torch 2.11.0+cpu terpasang OK, tapi `from rvc.lib.algorithm.synthesizers import Synthesizer` gagal: Applio (generators/refinegan.py) mengimpor torchaudio. Penanda .tools_ok_v2 ditulis SEBELUM uji -> run ulang melewati pemasangan.
- Perbaikan: uji akhir make_tools kini loop (maks 8x): bila "No module named X" -> pasang X otomatis (torchaudio: versi = torch, --no-deps, fallback terbaru; peta sklearn/cv2/yaml/PIL) lalu uji ulang. Penanda kini .tools_ok_v3 dan ditulis HANYA setelah semua uji lulus. Python uji pakai -W ignore.

## cp12: pembersihan & pengemasan
- Hasil user: suara MythiaBatford (v2) berhasil diimpor lewat UI -> alat impor + torchaudio OK. Jalur v1 masih BELUM teruji dgn model v1 asli.
- build.ps1: sisa lama di runtime\python (torch, nvidia, numba, scipy, sklearn, faiss, transformers, onnxruntime-gpu/cuda dll) terdeteksi otomatis -> site-packages dibuang & dipasang ulang bersih (tanpa -Force). Target runtime\python < 0,5 GB.
- launcher.py: Edge dijalankan dgn flag offline (--disable-component-update, --disable-background-networking, dll.) + cache kecil.
- build/pack.ps1 (baru): paket sebar bersih dari dist\TalkCraft -> dist\TalkCraft-paket: tanpa data\ (log/profil Edge/settings), tools\ (kecuali -IncludeTools), models\voices (kecuali -IncludeVoices), folder LLM yang tak dipilih (-Llms); config dibersihkan, VERSION, SHA256SUMS.txt, -Zip (7z / tar.exe). Pemeriksaan: tak ada .pth/.index/voice.onnx/profil Edge, berkas wajib lengkap.
- BELUM DIUJI di Windows: pack.ps1, pembersihan site-packages, flag Edge (cek di Resource Monitor/netstat bahwa msedge tidak membuka koneksi keluar).
- Keputusan terbuka: llama.cpp CUDA (1,33 GB) vs Vulkan; kuantisasi mmproj (940 MB) & contentvec fp16; vocab pruning LLM.

## cp13: paket = mesin saja (keputusan user)
- Prinsip user: exe/mesin dipisah dari data. LLM & model suara TIDAK dibundel; pengguna impor sendiri (universal, bebas). tools\ (alat impor .pth) default IKUT karena kebanyakan model suara berformat .pth -> harus bisa diimpor offline.
- pack.ps1: default tanpa models\llm & models\voices; -Llms hanya opsional; -IncludeTools diganti -NoTools (tools default ikut); BACA-SAYA.txt di models\llm; pemeriksaan tak ada .gguf bila tanpa model. BELUM diuji di Windows (hanya diperiksa struktur).
- Sudah ada & dipakai: llm.models_dir / voices_dir / rvc_dir menerima jalur absolut (_p di server.py & llm_manager.py); tombol buka-folder; UI tanpa model tidak crash (scan() kosong).
- DITAMBAH (cp13): tombol 📁 'Pilih folder' untuk LLM dan suara. POST /app/folder {what: llm|voices, path?|reset?}: tanpa path -> dialog folder Windows (PowerShell FolderBrowserDialog, -EncodedCommand, tanpa paket tambahan). Disimpan di data/settings.json (models_dir, voices_dir), menang atas config.json, bertahan setelah restart; 'kembalikan bawaan' = reset. LLM: set_dir() lalu muat ulang model; suara: voices_dir ditukar langsung (daftar dipindai tiap panggilan, model dimuat saat dipakai). Layar 'belum ada model' dengan tombol Pilih folder. UI menampilkan folder aktif.
- DIUJI (sandbox Linux): py_compile, node --check JS, set_dir/reset/persist, endpoint /app/folder dengan stub (path valid, path salah -> 400, reset). BELUM DIUJI: dialog PowerShell di Windows nyata (jendela bisa muncul di belakang? sudah TopMost), pack.ps1, path dengan spasi/non-ASCII.
- BELUM: drag-drop .gguf; build.ps1 masih menyalin model ke dist (hanya untuk uji lokal; pack.ps1 membuangnya).

## Nama produk
- Nama aplikasi/build: **TalkCraft** (dulu NamaApp). Keluaran: dist\TalkCraft, dist\TalkCraft-paket(.zip). Env dialog folder: TALKCRAFT_*. Folder proyek di mesin user (C:\Users\User\Downloads\namaapp) tidak berubah kecuali user mengganti namanya sendiri; skrip memakai $PSScriptRoot jadi tidak bergantung pada nama folder.

## cp13b: log user setelah rename (hasil nyata)
- Rename dist\NamaApp -> TalkCraft ditolak (Access denied: folder dipakai proses/Explorer) -> build membuat dist\TalkCraft BARU dari nol: tanpa voices (ada di dist\NamaApp lama), tools GAGAL dirakit.
- make_tools.ps1 gagal di langkah 3/5 ('expression after & ... not valid') setelah torch==2.11.0 CPU 'tidak tersedia'. Penyebab pasti belum diketahui; sekarang: jalur uv dipakai sebagai string tervalidasi di awal, install torch pakai Uv-Try (kode keluar, bukan exception), fallback torch tanpa pin. BELUM diuji di Windows.
- pack.ps1: kini mewajibkan tools\python\Lib\site-packages\.tools_ok_v3 (penanda alat lengkap) kecuali -NoTools, supaya paket tidak diam-diam membawa alat setengah jadi.
- Pemulihan: salin models\voices dan tools dari dist\NamaApp lama ke dist\TalkCraft (robocopy), tanpa rebuild alat.
- cp13c: pack.ps1 salah menolak distutils-precedence.pth milik tools\python (pemeriksaan .pth terlalu luas setelah tools ikut paket). Kini hanya memeriksa models\ dan tools\applio.

## cp14: TTS dasar bebas bahasa + README.md
- TTS (Piper) tidak lagi satu jalur tetap. Voice.scan_tts() memindai voice.tts_dir (default models/tts, rekursif) untuk <nama>.onnx + <nama>.onnx.json; piper_model di config hanya cadangan. Pilihan aktif di data/settings.json (tts_model, tts_dir). Model dimuat saat dipilih, cache maks 3. Endpoint: GET /tts, POST /tts/select, /app/folder what=tts, /app/open what=tts. UI: dropdown TTS + 📁/📂 di kartu Suara keluar; bahasa dari .onnx.json (language.code / espeak.voice).
- Batasan: model Piper multi-speaker memakai speaker 0 (belum ada pemilih speaker). RVC bersifat bebas bahasa, kualitas lintas bahasa belum diuji.
- pack.ps1: BACA-SAYA.txt diganti README.md (models\llm, models\voices, models\tts).
- DIUJI (Linux): scan/listing/set_tts/set_tts_dir/orphan ditolak. BELUM: PiperVoice.load nyata untuk model non-Indonesia, dialog 📁 di Windows, pack.ps1 (here-string baru).

## cp15: pengawas macet (dari llama.log + server.log user, paket D:\TalkCraft-paket)
- Bukti log: llama.log satu tugas 1710 token ~2,5 mnt di 12-16 t/s (sebelumnya 70-75 t/s di cp6 -> kemungkinan e4b tidak muat penuh di VRAM 4 GB + rebutan GPU dgn DirectML; log tidak memuat baris offload, perlu verbosity/baris 'offloaded' untuk memastikan), tg_3s sempat jatuh 2,67 t/s (stall ~3 dtk). 'cancel task' = user menekan Stop. server.log: ConnectionAbortedError di _proxy = Stop, bukan hang (kini ditelan).
- Penyebab 'stuck' yang nyata di kode: (1) fetch /speak tanpa timeout -> pumpSpeech menunggu selamanya dan sp.busy tetap true (Stop pun tak membantu); (2) playClip tanpa pengawas (klip tak pernah 'playing'/'ended' menahan antrean dan teks sinkron); (3) stream LLM tanpa deteksi diam/loop.
- Perbaikan: UI: /speak timeout 45 dtk (AbortSignal.timeout); playClip pengawas 1 dtk (tak mulai >10 dtk atau diam >8 dtk -> lewati); stream LLM: input 'deteksi macet (dtk)' default 30 (0=mati), sebelum token pertama batas max(4x,120 dtk), deteksi loop (50 huruf terakhir muncul >=4x dalam 600), otomatis abort + ulang maks 2x memakai pesan user yang sama (loop -> temperature 1.0 + repeat_penalty 1.15), sebelum mengulang cek /health llama, tak menjawab -> POST /llm/restart lalu tunggu siap. Server: /llm/restart, LlmManager._guard (llama mati sendiri setelah siap -> nyala ulang otomatis, maks 3x/10 mnt), _proxy menelan ConnectionAbortedError.
- DIUJI (sandbox): py_compile, node --check, isLooping (normal/loop/pendek), _guard memulai ulang proses mati. BELUM: alur retry sebenarnya di browser, restart llama di Windows, batas 30 dtk cocok/tidak (model dgn thinking panjang bisa diam > 30 dtk -> naikkan).

## cp16: UI baru + multi-bahasa (en/id, bawaan en)
- UI (app/web/realtime_input.html) didesain ulang: sidebar kartu (Model AI, Mikrofon, Suara keluar, Percakapan), top bar dengan pill status model, menu bahasa, tombol tema terang/gelap (pilihan disimpan server), empty state, composer bulat (mic/ketik/stop/kirim), ikon SVG, toggle switch, drawer di layar sempit. Logika JS lama (VAD, antrean suara, sinkron teks, pengawas macet, retry) dipertahankan apa adanya; hanya string yang diganti t()/th().
- i18n: lang/en.json (acuan, 134 kunci), lang/id.json, lang/README.md. Server (server.py): GET /lang (daftar hasil pindai + pilihan + tema), GET /lang/<kode> (regex kode ketat, anti path traversal, batas 512 KB, berkas rusak dilewati + log), POST /app/pref {key: lang|theme} (cek origin, validasi nilai, disimpan ke data/settings.json), /app/open what=lang. Pilihan disimpan di server karena port UI bisa berubah (localStorage tidak andal). Kunci kurang -> fallback Inggris; system prompt (persona) default per bahasa, hanya diterapkan bila kotak prompt belum diedit.
- build.ps1 menyalin lang\ ke dist (en/id ditimpa, bahasa tambahan pengguna tidak disentuh); pack.ps1 mewajibkan lang\en.json + id.json.
- DIUJI (Linux): py_compile, node --check, skrip cek: 134 kunci terpakai = 134 kunci ada, en/id placeholder sama; server nyata via HTTP: daftar bahasa (+fr buatan, berkas rusak & _template dilewati), traversal 404, pref valid/invalid/origin asing, persist; browser headless (Chromium) dengan stub: render desktop/mobile terang/gelap, ganti en->id, tema & bahasa diingat setelah reload.
- BELUM DIUJI: di Windows/Edge asli dengan llama.cpp & suara sungguhan, build.ps1/pack.ps1 baru (sintaks PowerShell tidak dijalankan), rtl nyata.
- BATASAN: pesan galat dari server/llama.cpp (llm_manager, voice_import, server.py) masih Indonesia; kalimat tes suara memakai bahasa UI (model Piper bahasa lain akan membacanya dengan aksen model itu).
- cp16b (log user): pack.ps1 gagal "lang\\en.json hilang" karena dist\\TalkCraft belum dibuild ulang (lang\\ + UI/server baru belum ada di sana). Perbaikan: pack.ps1 kini menyalin app\\*.py, app\\web\\realtime_input.html dan lang\\ dari folder proyek ke paket setelah robocopy (paket selalu berisi kode terbaru). dist\\TalkCraft untuk dijalankan lokal tetap perlu build.ps1. BELUM diuji di Windows.

## CP7 - "siap" = LLM + suara, pemanasan + uji otomatis saat startup
Keluhan user (screenshot): pil "siap" hijau padahal suara belum siap -> pesan pertama kena `503 suara belum siap (masih memuat)`; di sesi lain
`Suara gagal: signal timed out` (fetch /speak 45 dtk) + `Macet (tidak ada token baru 30 dtk)` (LLM ikut macet).
Dugaan sebab (BELUM dipastikan di GPU user): pemanasan lama hanya 2 bentuk input; contentvec menerima panjang sampel bebas dan voice.onnx
hanya kelipatan bucket, jadi kalimat dengan panjang baru memicu kompilasi DirectML SAAT LLM sedang menghasilkan token (rebutan GPU) -> lama/macet.
Perubahan:
- rvc_onnx.py: panjang total audio (setelah bantalan 1 dtk) dibulatkan ke kelipatan bucket (refleksi di kanan, hanya bila < 41 dtk) -> contentvec dan voice
  hanya melihat himpunan bentuk terbatas; keluaran dipotong ke panjang asli. `warmup(vdir, max_sec, progress)` kini memanaskan SEMUA bentuk bucket
  sampai max_sec ucapan (default 8 dtk = 16 bentuk per suara). Diuji dengan model tiruan: panjang keluaran sama (selisih <= 2 frame di ekor, jalur baru lebih tepat),
  200 ucapan acak <= 8 dtk tidak menghasilkan bentuk baru di luar pemanasan.
- server.py: Voice punya fase idle/loading/warming/testing/ready/error + progres; `_selftest()` (Piper->RVC, kalimat pendek+panjang, cek kosong/NaN, 2 percobaan)
  sebelum `ready`; gagal = fase error dengan pesan jelas. `/voice/health` membawa phase+progress juga saat 503. `POST /voice/warm` (ensure_warm).
  Thread `llm_warm_loop`: setelah LLM siap DAN suara selesai (agar tak rebutan GPU) kirim permintaan kecil teks (+audio bila mmproj); gagal/timeout tidak memblokir.
  `/llm` menyertakan `warm` (wait|warming|done). Config baru: voice.warmup, voice.warmup_max_sec, (opsional) selftest_short/selftest_long.
- realtime_input.html: pil hijau + log "Model siap" hanya bila LLM + pemanasan LLM + suara siap; selama itu pil kuning menampilkan "Memanaskan suara... d/t".
  Kirim teks/suara diblokir dgn pesan (teks yang diketik tidak hilang); mikrofon tidak merekam sebelum siap; ganti suara memanggil /voice/warm dulu; polling 1 dtk selama pemanasan.
  Suara error -> teks tetap bisa dipakai. lang/id.json + en.json: 10 kunci baru.
STATUS UJI: py_compile + node --check OK; uji tiruan (model/llama palsu) untuk alur fase, gating pemanasan LLM, panjang keluaran, cakupan bentuk. BELUM diuji: GPU/DirectML nyata,
waktu pemanasan sebenarnya (belum diukur; 16 bentuk x jumlah suara), dan apakah macet benar hilang. Minta user kirim log server (baris "Pemanasan selesai", "Uji otomatis lulus", "Pemanasan LLM selesai").

## cp18: tombol mic + jalur tanpa CUDA
- UI: tombol "Hidupkan mikrofon" di panel Mikrofon (selain tombol bulat di kolom ketik); label berganti Matikan saat aktif.
- llm.cpu_only (+ llm.threads) di config.json -> llama-server -ngl 0. voice.provider: auto|dml|cuda|cpu (sudah ada); voice.cpu tetap.
- DIUJI (sandbox): rantai provider ONNX untuk NVIDIA / AMD(DML saja) / tanpa GPU; Runner jatuh ke CPU; args llama cpu_only.
- BELUM DIUJI: GPU AMD/Intel nyata, PC tanpa GPU nyata, llama.cpp varian Vulkan/CPU (runtime\llama sekarang build CUDA 1,3 GB; di PC tanpa NVIDIA biasanya jatuh ke CPU sendiri, belum dibuktikan).
- cp18b: build.ps1 tanpa -Force kini menambahkan kunci baru (mis. llm.cpu_only, voice.warmup) ke config.json yang sudah ada tanpa mengubah nilai lama. Sintaks PowerShell TIDAK dijalankan (tidak ada pwsh di sandbox). Kode tetap jalan tanpa kunci itu (default: cpu_only mati, warmup nyala).

## cp19: build mandiri (setup.bat)
- MASALAH: build/make_tools wajib -Llm (folder llm\ Fase 1: llama.cpp, voice\applio, voice\venv, voice\piper, .gguf) -> proyek tak bisa dibangun dari nol.
- BARU: setup.bat -> build\setup.ps1 menyiapkan deps\ dengan susunan SAMA seperti llm\ lama (jadi build.ps1 tak berubah banyak): deps\bin\uv.exe, deps\llama.cpp (rilis resmi, varian auto: NVIDIA->cuda 12.x(+cudart), AMD/Arc->vulkan, lainnya->cpu; -Llama/-LlamaTag), deps\voice\applio (codeload zip, -ApplioRef), deps\voice\venv (uv Python 3.12 + requirements-engine.txt Applio TANPA onnxruntime-gpu/nvidia-*/server, + onnxruntime + onnxconverter-common, torch CPU), deps\voice\piper, model pendukung RVC. Rilis llama.cpp dicari lewat halaman releases + expanded_assets (API GitHub kena rate limit; tag "latest" repo itu = placeholder v1.1.0 tanpa biner).
- build.ps1 / make_tools.ps1: -Llm opsional (default deps\); .gguf opsional (tanpa = tanpa model, default_model tidak ditimpa kosong); uv diambil dari deps\bin bila ada.
- DIUJI (sandbox, pwsh 7.7 Linux): parse semua .ps1; Get-LlamaTags/Assets/Select terhadap GitHub asli (b12931: cpu, vulkan, cuda 12.4+cudart, cuda 13.5, rocm); deteksi GPU; filter requirements -> uv pip compile Windows py3.12 (86 paket, tanpa konflik); isi zip llama (datar, llama-server.exe 10 KB + llama-server-impl.dll, build menyalin semua dll); jalur gguf ada/tidak.
- BELUM DIUJI: seluruh setup.bat di Windows nyata (uv.exe, pembuatan venv, pemasangan torch dari download.pytorch.org, unduh model RVC dari HuggingFace, ekspor embedder ONNX dgn Applio main terbaru yang TIDAK di-pin), build penuh dari deps\. Applio main bisa berubah: bila ekspor gagal, pakai -ApplioRef <commit>.
- prune_pipeline.ps1 / prune_model.py (membuat GGUF dari model asli) = alat terpisah, bukan bagian build aplikasi.

## CP21 - dukungan Linux (termasuk WSL2)
Status JUJUR:
- DITULIS + diuji di sandbox Linux: app/platform_util.py (semua beda Windows/Linux di satu tempat), launcher.py/llm_manager.py/server.py/voice_import.py memakainya,
  start.sh. Uji nyata di sandbox: start.sh -> launcher -> server -> llama-server (palsu) jalan, UI 200, SIGTERM ke launcher mematikan SEMUA proses anak.
- DITULIS, py_compile/bash -n OK, BELUM DIJALANKAN penuh (butuh internet + WSL/Linux user): build/setup.sh, build/build.sh, build/make_tools.sh, build/lib.sh.
  Letak: semua .sh di build/ (lib.sh menghitung PKG = induk folder build/). Di root hanya setup.sh (pembungkus) dan start.sh.
- BELUM DIUJI: browser mode --app di desktop Linux asli, dialog zenity/kdialog/tkinter, GPU (CUDA/Vulkan/ROCm), mic/audio Linux, impor suara (tools/) di Linux.
- Linux: suara ONNX CPU (onnxruntime biasa); DirectML tidak ada. --ort cuda = eksperimental. AMD di Linux: llama.cpp varian vulkan/rocm (setup.sh --llama vulkan).
- BELUM ADA: build/pack.sh (padanan pack.ps1).
LANGKAH BERIKUTNYA (di WSL Ubuntu, proyek di ~/talkcraft BUKAN /mnt/c):
  sudo apt install curl ca-certificates tar libgomp1   ->   ./setup.sh --llama cpu --gguf /jalur/model.gguf   ->   ./dist/TalkCraft/start.sh --no-browser
  lalu buka http://127.0.0.1:8081 dari Edge Windows. Kirim seluruh output kalau ada error.

## CP21b - temuan uji WSL (log asli user)
- Ada berkas VERSION (dicetak start.sh) supaya versi build bisa dicek tanpa perintah manual.
- BUG (diperbaiki): pemindai suara (os.walk di server.py) tidak mengikuti symlink -> folder suara yang di-symlink dari /mnt/d tidak terbaca (error "model suara masih .pth"). Kini followlinks=True.
- Terbukti di WSL: setup.sh+build.sh penuh, start.sh, UI, dialog folder tkinter, LLM e2b_4_K_M termuat.

## CP21c - HASIL UJI NYATA di mesin user (WSL2 Ubuntu, CPU saja; log + screenshot asli)
TERBUKTI:
- Build penuh dari nol: ./setup.sh --llama cpu (uv, llama.cpp b12931 CPU, Applio, venv torch CPU, Piper, model RVC) + build.sh + make_tools.sh (alat impor, 1,12 GB) tanpa error.
- start.sh: UI terbuka (browser Windows ke 127.0.0.1:8081), LLM e2b_4_K_M (audio: yes) memuat dan menjawab, TTS Piper + RVC ONNX (provider CPU) bersuara.
- Dialog 📁 (fallback tkinter) muncul; tombol "Add voice..." memakai pemilih file browser: impor zeta.pth(+index) -> voice zeta_test (model v2) BERHASIL, suara dipakai untuk balasan.
- BUG ditemukan+diperbaiki: pemindai suara tidak mengikuti symlink (os.walk tanpa followlinks) -> kini followlinks=True.
- Kode mic di UI diuji di Chromium Linux dengan mikrofon palsu: meter naik 0-100%.
BELUM TERUJI / CATATAN:
- Mic fisik di WSL: tidak masuk (browser = Chrome Windows; masalah perangkat input Windows, bukan kode).
- GPU (CUDA/Vulkan/ROCm), mode --app di desktop Linux asli, zenity/kdialog, build/pack.sh (belum ada), aarch64.
- Teks status "Ready: <suara>" di bawah Pitch tidak langsung ikut berganti setelah impor (kosmetik, belum diselidiki).
- Kecepatan: CPU ~ lambat (balasan 15 dtk utk kalimat pendek); wajar tanpa GPU.
LABEL (CP21c; DIGANTIKAN oleh CP21d di bawah): "Mendukung Linux (CPU, diuji di WSL2)".
Langkah GPU NVIDIA di WSL2: rm -rf deps/llama.cpp ; ./setup.sh --llama cuda ; lalu start.sh. Periksa data/logs/llama.log (cari "CUDA"/"offloaded").

## CP21d - HASIL UJI NYATA: CUDA di WSL2 (RTX 3050 Laptop 4 GB; log + nvidia-smi asli user)
TERBUKTI:
- ./setup.sh --llama cuda (llama.cpp b12935, ubuntu-cuda-12.8 + cudart) + build ulang berhasil tanpa error; torch/Applio/model suara tidak diunduh ulang.
- Driver Windows NVIDIA 610.x (KMD 610.91), CUDA UMD 13.3 (syarat minimum 570 untuk CUDA 12.8 terpenuhi). nvidia-smi di WSL melihat GPU.
- nvidia-smi: proses llama-server tipe C (compute), memori GPU terpakai 2399 MiB dari 4096 MiB (model e2b_4_K_M ~2,7 GB).
- llama.log (print_timing): generate 60,28 tok/dtk (287 token / 4,74 dtk) dan 52,41 tok/dtk (4 token); prompt eval 334,77 tok/dtk (152 token) dan 110,14 tok/dtk (36 token). Setara Windows CUDA (~70 tok/dtk) dan jauh di atas CPU.
- RVC ONNX di CPU (uji otomatis build/test_rvc_real.py LULUS): warmup 38,7 dtk (sekali), lalu 0,51-0,90x durasi audio (8 dtk audio diproses 4,1 dtk) = lebih cepat dari real-time.
- Layar UI: first token 518 ms, balasan ~5,2 dtk (screenshot).
CATATAN:
- grep "cuda|offload|using device" di llama.log TIDAK menghasilkan baris (log hanya memuat baris slot/print_timing; baris init perangkat tidak tercatat di berkas itu). Kesimpulan CUDA bersandar pada nvidia-smi + kecepatan, bukan pada baris log init.
- Build user masih dari zip lama + hotfix: start.sh tidak mencetak baris "TalkCraft versi" (VERSION baru ada di zip cp21c/cp21d). Fungsi sama.
- Suara (RVC + Piper) tetap di CPU; sengaja, karena VRAM 4 GB sudah terpakai LLM 2,4 GB.
BELUM TERUJI:
- --ort cuda untuk suara (eksperimental; VRAM sempit), Vulkan/ROCm, mic fisik di WSL (masalah perangkat input Windows), mode --app di desktop Linux asli, zenity/kdialog, build/pack.sh (belum ada), aarch64.
LABEL (CP21d; DIPERSINGKAT oleh CP21e di bawah): "Mendukung Linux (CPU dan NVIDIA CUDA, diuji di WSL2 / RTX 3050)".

## CP21e - build/pack.sh (padanan pack.ps1) + label final
LABEL FINAL (keputusan user): "Linux: CPU dan CUDA didukung (diuji WSL2 / RTX 3050). Selain itu belum diuji."
- Belum diuji, TIDAK diklaim: AMD/Vulkan/ROCm (user tidak punya perangkatnya), suara di GPU (--ort cuda), mic fisik di WSL, desktop Linux asli (mode --app, zenity/kdialog), aarch64.
- BARU: build/pack.sh. Paket = mesin saja (runtime, app, lang, models/rvc, models/tts, tools/); TANPA data/, models/llm, models/voices (kecuali --llms / --include-voices). Opsi: --src --dest --llms --no-tools --include-voices --tar --zip --no-hash --version.
  Salin lewat tar-ke-tar (izin eksekusi + symlink relatif python standalone terjaga); app/*.py, lang/, start.sh selalu diambil dari proyek (sisa lama dibuang); config.json: default_model/default_voice dikosongkan; VERSION mencatat varian llama.cpp (cpu/cuda/vulkan/rocm, dari libggml-*.so); varian selain cpu/cuda memunculkan peringatan "BELUM diuji".
  Pemeriksaan: tak ada .pth/.index/voice.onnx/.gguf bocor, tak ada symlink absolut/rusak, berkas wajib ada (+ penanda tools/.tools_ok_v3), lalu SHA256SUMS.txt. Arsip: --tar (.tar.gz, disarankan) dan --zip (zip -y). Paket CUDA besar dan khusus varian; buat paket terpisah per varian.
- DIUJI (sandbox Linux, dist TIRUAN dengan jebakan): jalur default, --llms, --include-voices, --no-tools, --tar, --zip; symlink + izin eksekusi selamat setelah ekstrak tar dan zip; SHA256SUMS.txt lolos sha256sum -c; GAGAL dengan benar untuk: nama llms salah, .pth nyasar di tools/applio, symlink absolut, penanda tools hilang, --src salah; models/llm berupa symlink ke luar tidak ditulisi; deteksi varian cpu/cuda/vulkan.
- BELUM DIUJI: pack.sh pada dist/TalkCraft ASLI user (berukuran ~3 GB, termasuk uji ekstrak paket di folder lain lalu start.sh). Perintah: ./build/pack.sh --tar ; lalu ekstrak ke folder lain dan jalankan ./start.sh --no-browser.

## CP22 - RILIS 1.0.0 (persiapan repo GitHub: https://github.com/AdyXSetya/TalkCraft)
- Folder proyek diganti nama dari `cp6` menjadi `TalkCraft` (zip kini berisi folder teratas `TalkCraft/`). CHECKPOINT.md dipindah ke `docs/CHECKPOINT.md` (catatan dev; boleh dihapus dari repo publik bila tak ingin dipublikasikan).
- VERSION = `1.0.0` (satu baris; pack.sh menulis "TalkCraft 1.0.0 | pak <tanggal> | llama: <varian>").
- BARU: README.md (Inggris, halaman utama), README.id.md (Indonesia), CHANGELOG.md (Keep a Changelog; [1.0.0] - 2026-12-03 + Known limitations), THIRD_PARTY_NOTICES.md, LICENSE (GPL-3.0 teks resmi), .gitignore (deps/, dist/, data/, model, arsip), .gitattributes (*.sh/*.py LF; *.bat/*.ps1 CRLF), docs/screenshot.png (jalur home dan nama suara disamarkan), docs/release-notes-1.0.0.md.
- KEPUTUSAN LISENSI (dibuat oleh asisten, dapat diubah pemilik): GPL-3.0-or-later. Alasan terverifikasi (pencarian web, Des 2026): piper-tts yang dipasang setup (OHF-Voice/piper1-gpl, versi terbaru 1.8.x) berlisensi GPL-3.0-or-later dan menyertakan espeak-ng (GPL-3.0); app mengimpor `piper` saat berjalan. Applio: MIT + Terms of Use (fork lama ada yang MIT Non-Commercial; setup memakai Applio `main` tanpa pin). Lisensi MODEL_CARD suara id_ID-news_tts-medium TIDAK diverifikasi.
- TERBUKTI di mesin user (screenshot): hasil `./build/pack.sh --tar` diekstrak ke ~/coba/TalkCraft-paket dan UI naik dari sana (kartu Model AI: "No model", folder models/llm milik paket; "(no voices)"), jadi pack.sh berfungsi pada dist asli. Dist terbaru (cp21e) juga menjawab chat bersuara (first token 653 ms, onnx:CPU, LLM e2b_4_K_M). Output teks lengkap pack.sh tidak dilihat.
- Windows: status "sudah dirilis" menurut pemilik; di sesi ini tidak ada uji Windows baru.
- Label final: Windows didukung; Linux CPU + CUDA diuji di WSL2 (RTX 3050 Laptop 4 GB); lainnya (AMD Vulkan/ROCm, desktop Linux asli, aarch64, --ort cuda) belum diuji.
- Pekerjaan lanjutan yang masih terbuka: baris "Ready: <suara>" tidak langsung ikut berganti setelah impor suara (kosmetik); v1 RVC belum diuji dengan model asli; drag-drop .gguf; Piper multi-speaker memakai speaker 0.


# TalkCraft Android (chat, mikrofon, Piper)

1. Taruh folder `android` ini di dalam folder `TalkCraft` (sejajar dengan `app` dan `lang`).
2. Klik dua kali `setup.bat` (sekali saja, butuh internet). Ketik `y` untuk lisensi.
3. Di HP: aktifkan Opsi Developer > USB debugging, sambungkan kabel.
4. Klik dua kali `run.bat`. APK dibuild, dipasang, dan dibuka. Tanpa HP, APK tetap jadi: `TalkCraft.apk`.
5. Salin model `.gguf` kecil ke HP, lalu di aplikasi tekan tombol pilih folder model dan pilih file itu.

Sudah ada: chat, mikrofon (butuh mmproj audio), suara Piper Indonesia.
RVC (CPU, tanpa index.npy): salin model dari PC dengan `push_rvc.bat` (butuh `contentvec.onnx`, `swift.onnx` di `models\rvc`
dan minimal satu folder `models\voices\<nama>` berisi `voice.onnx` + `meta.json`; semuanya hasil export tanpa --fp16).
Tanpa model RVC, suara tetap keluar memakai Piper saja.

Mesin RVC (`contentvec_int8.onnx`, `swift.onnx`; FP32 tetap bisa diimpor lewat "Tambah suara") sekarang ikut dibundel ke APK oleh `run.bat` dan dipasang otomatis saat app dibuka. Jalankan `setup.bat` di folder utama dulu (tanpa `-Fp16`), lalu `python build/quantize_contentvec.py dist/TalkCraft/models/rvc/contentvec.onnx`. `push_rvc.bat` hanya perlu untuk menyalin suara.
Belum ada: index.npy, model fp16, gambar, foreground service.

## Optimasi RVC (v0.2)
- Padding 1 dtk -> 0,2 dtk, hening Piper dipotong, f0 jalan paralel dengan contentvec, resample bertabel, cache 12 kalimat.
- Thread: core besar saja (HP 8 core -> 4). LLM juga `-t 4`; ubah lewat `files/llm_threads.txt` (isi angka).
- INT8 (lebih kecil, biasanya lebih cepat; kualitas suara WAJIB didengar):
  1. Di PC: `python build/quantize_contentvec.py models/rvc/contentvec.onnx` -> `contentvec_int8.onnx` (~100 MB).
  2. Di PC: `python build/quantize_voice.py --voice <nama> --wav <folder WAV>` -> `voice_int8.onnx`, `ab_fp32.wav`/`ab_int8.wav` (dengarkan dulu), dan `models/hp/<nama>.zip`.
  3. Di HP: "Tambah suara..." -> pilih `contentvec_int8.onnx` (sekali) dan zip dari langkah 2 (nama zip = nama suara).
  4. Sakelar "Pakai berkas INT8" muncul di kartu suara. Matikan/nyalakan, tekan Tes suara, bandingkan angka "RVC ... ms" dan telinga.
  Cara lama lewat `push_rvc.bat` tetap bisa.
- Coba XNNPACK: buat berkas kosong `models/rvc/xnnpack` (generator) dan/atau `models/rvc/xnnpack_cv` (contentvec) di HP, mulai ulang app. Hapus kalau tidak lebih cepat.
- Angka waktu tiap tahap ada di header `X-Rvc-Detail` dan logcat (`logs.bat`, cari `rvc:`).

### Uji cepat tanpa build ulang: `models/rvc/rvc.cfg` (di HP)
Contoh isi (satu per baris): `voice=6`, `emb=3`, `spin=1`, `xnn=1`. Tutup paksa app lalu buka lagi tiap kali ganti.

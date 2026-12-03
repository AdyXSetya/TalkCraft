#!/usr/bin/env python3
"""
test_rvc_real.py - uji RVC ONNX ASLI: memakai app/rvc_onnx.py (OnnxRVC.convert) + model hasil ekspor sungguhan.
Bukan tiruan (itu selftest_rvc_onnx.py). Dipanggil otomatis oleh build.ps1 di akhir build (-SkipTest untuk lewati).

  dist\\TalkCraft\\runtime\\python\\python.exe build\\test_rvc_real.py --models dist\\TalkCraft\\models --app dist\\TalkCraft\\app
  python build\\test_rvc_real.py --models test_out                       # folder berisi rvc\\ dan voices\\<nama>\\

Opsi: --provider auto|dml|cuda|cpu  --voice <nama>  --wav masukan.wav (opsional; tanpa ini pakai suara sintetis)
Keluar 0 = lulus. Mencetak device yang dipakai (cek DirectML/GPU benar-benar aktif), waktu per panjang audio, faktor RT.
"""
import argparse, os, sys, time
import numpy as np

here = os.path.dirname(os.path.abspath(__file__))
ap = argparse.ArgumentParser()
ap.add_argument("--models", required=True)
ap.add_argument("--app", default=os.path.join(here, "..", "app"))
ap.add_argument("--provider", default="auto")
ap.add_argument("--voice", default="")
ap.add_argument("--wav", default="")
ap.add_argument("--bucket", type=int, default=50)
a = ap.parse_args()
sys.path.insert(0, os.path.abspath(a.app))
import rvc_onnx as R

rvc_dir = os.path.join(a.models, "rvc")
vroot = os.path.join(a.models, "voices")
voices = {}
for root, _, files in os.walk(vroot, followlinks=True):
    if "voice.onnx" in files and "meta.json" in files:
        voices[os.path.relpath(root, vroot)] = root
if not voices:
    sys.exit(f"GAGAL: tidak ada voice.onnx+meta.json di {vroot}")
name = a.voice if a.voice in voices else sorted(voices)[0]
vdir = voices[name]
print(f"suara: {name}  ({', '.join(sorted(voices))})")
print("provider tersedia:", R.available_providers())

t0 = time.time()
eng = R.OnnxRVC(rvc_dir, a.provider, bucket=a.bucket)
eng.voice(vdir)
print(f"model dimuat {time.time() - t0:.1f}s | device: {eng.devices()}")
print(f"warmup {eng.warmup(vdir) / 1000:.1f}s (panggilan pertama = kompilasi/alokasi)")

ok = True
def run(x, label):
    global ok
    sec = len(x) / R.SR
    t = time.time()
    o, sr = eng.convert(x, vdir, pitch=0, index_rate=0.5, protect=0.33)
    dt = time.time() - t
    good = np.isfinite(o).all() and abs(len(o) / sr - sec) < 0.1 and np.abs(o).max() > 1e-4
    ok &= bool(good)
    print(f"{'OK   ' if good else 'GAGAL'} {label:>8}: keluar {len(o) / sr:.2f}s @{sr} | puncak {np.abs(o).max():.2f} | "
          f"{dt * 1000:.0f} ms ({dt / sec:.2f}x durasi)")
    return o, sr

if a.wav:
    x, sr0 = R.read_wav(open(a.wav, "rb").read())
    o, sr = run(R.resample(x, sr0, R.SR), os.path.basename(a.wav))
    out = os.path.splitext(a.wav)[0] + f"_{name}.wav"
    open(out, "wb").write(R.wav_bytes(o, sr))
    print("ditulis:", out)
else:
    for sec in (1.5, 4.0, 8.0):
        t = np.arange(int(sec * R.SR)) / R.SR
        x = (0.25 * np.sin(2 * np.pi * 140 * t) * (0.6 + 0.4 * np.sin(2 * np.pi * 3 * t))).astype(np.float32)
        run(x, f"{sec}s")
print("LULUS" if ok else "ADA YANG GAGAL")
sys.exit(0 if ok else 1)

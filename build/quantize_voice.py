#!/usr/bin/env python3
"""
quantize_voice.py - bikin voice_int8.onnx (INT8 statis, hanya konvolusi ResBlock generator) supaya RVC di HP lebih cepat.

Pakai (di PC, dari folder TalkCraft):
  pip install onnx onnxruntime numpy
  python build/quantize_voice.py --models models --voice kobo --wav a.wav b.wav c.wav d.wav e.wav

--wav : 5-10 berkas WAV 16-bit berisi ucapan. Paling bagus hasil Piper (itu masukan asli di HP), tapi ucapan apa pun boleh.
Hasil : models/voices/<nama>/voice_int8.onnx  + ab_fp32.wav dan ab_int8.wav (kalimat yang sama, BANDINGKAN DENGAN TELINGA)
Juga: models/hp/<nama>.zip (voice.onnx + meta.json + voice_int8.onnx) untuk diimpor lewat "Tambah suara..." di HP.
App Android memakai voice_int8.onnx kalau ada; sakelar "Pakai berkas INT8" di UI untuk A/B.
"""
import argparse, os, sys, time
import numpy as np

here = os.path.dirname(os.path.abspath(__file__))
ap = argparse.ArgumentParser()
ap.add_argument("--models", default="")
ap.add_argument("--app", default=os.path.join(here, "..", "app"))
ap.add_argument("--voice", default="")
ap.add_argument("--wav", nargs="*", default=[])
ap.add_argument("--max-feeds", type=int, default=12)
a = ap.parse_args()

sys.path.insert(0, os.path.abspath(a.app))
import rvc_onnx as R
import onnx
import onnxruntime as ort
from onnxruntime.quantization import quantize_static, CalibrationDataReader, QuantType, QuantFormat

def find_models():
    cands = [a.models] if a.models else []
    cands += ["models", os.path.join("dist", "TalkCraft", "models"), os.path.join("..", "models"),
              os.path.join("..", "dist", "TalkCraft", "models")]
    for c in cands:
        if c and os.path.isfile(os.path.join(c, "rvc", "contentvec.onnx")) and os.path.isdir(os.path.join(c, "voices")):
            return c
    for root, dirs, files in os.walk("."):                      # cari ke bawah (maks 5 tingkat)
        dirs[:] = [d for d in dirs if d not in (".git", ".tools", "node_modules", "runtime", "venv") and root.count(os.sep) < 5]
        if "contentvec.onnx" in files and os.path.isdir(os.path.join(os.path.dirname(root), "voices")):
            return os.path.dirname(root)
    sys.exit("Folder models tidak ketemu. Jalankan dari folder TalkCraft atau pakai --models <folder yang berisi rvc dan voices>")

a.models = find_models()
voices = sorted(d for d in os.listdir(os.path.join(a.models, "voices"))
                if os.path.isfile(os.path.join(a.models, "voices", d, "voice.onnx")))
if not voices:
    sys.exit(f"Tidak ada voice.onnx di {a.models}\\voices\\<nama>")
if a.voice not in voices:
    if a.voice:
        print(f"suara '{a.voice}' tidak ada; yang ada: {', '.join(voices)}")
    a.voice = voices[0]
print(f"models: {a.models} | suara: {a.voice}")
vdir = os.path.join(a.models, "voices", a.voice)
src = os.path.join(vdir, "voice.onnx")
dst = os.path.join(vdir, "voice_int8.onnx")

SENTENCES = [
    "Halo, apa kabar hari ini?", "Aku lagi santai di rumah sambil minum teh hangat.",
    "Menurutku itu ide yang bagus, tapi kita perlu memikirkannya lebih matang lagi.",
    "Besok pagi aku mau jalan-jalan ke taman bersama teman-teman.",
    "Wah, serius? Aku sama sekali tidak menyangka kalau ceritanya jadi begitu!",
    "Tolong ingatkan aku nanti sore ya, soalnya ada janji penting.",
    "Cuacanya cerah sekali, cocok banget buat ngobrol di luar.",
    "Terima kasih banyak sudah mau mendengarkan ceritaku sampai selesai.",
]

def piper_wavs():
    """Buat WAV kalibrasi dengan Piper (kalau modul piper dan modelnya ada)."""
    try:
        from piper import PiperVoice
    except Exception:
        return None
    import io, wave
    models = []
    for root, dirs, files in os.walk("."):
        dirs[:] = [d for d in dirs if d not in (".git", ".tools", "node_modules", "runtime") and root.count(os.sep) < 6]
        for f in files:
            if f.endswith(".onnx") and f + ".json" in files and "id_ID" in f:
                models.append(os.path.join(root, f))
    if not models:
        return None
    print("Piper:", models[0])
    pv = PiperVoice.load(models[0], use_cuda=False)
    out = []
    for t in SENTENCES:
        bio = io.BytesIO()
        with wave.open(bio, "wb") as wf:
            pv.synthesize_wav(t, wf)
        out.append(bio.getvalue())
    return out

# 1) rekam masukan asli generator dengan menjalankan pipeline RVC yang sudah ada
eng = R.OnnxRVC(os.path.join(a.models, "rvc"), "cpu")
v = eng.voice(vdir)
feeds, orig = [], v.gen.run
def rec(feed, out=None):
    feeds.append({k: np.array(x) for k, x in feed.items() if k in v.gen.inputs})
    return orig(feed, out)
v.gen.run = rec
wavs = []
for w in a.wav:
    if os.path.isdir(w):
        wavs += [os.path.join(w, f) for f in sorted(os.listdir(w)) if f.lower().endswith(".wav")]
    elif os.path.isfile(w):
        wavs.append(w)
    else:
        sys.exit(f"WAV tidak ada: {w}")
blobs = [open(w, "rb").read() for w in wavs]
if not blobs:
    blobs = piper_wavs()
    if not blobs:
        sys.exit("Tidak ada WAV kalibrasi dan Piper tidak tersedia di Python ini.\n"
                 "Jalankan lewat: deps\\voice\\venv\\Scripts\\python.exe build\\quantize_voice.py\n"
                 "atau berikan --wav <folder berisi WAV 16-bit>")
for i, blob in enumerate(blobs):
    x, sr = R.read_wav(blob)
    x = R.resample(x, sr, R.SR).astype(np.float32)
    for k in range(0, len(x), R.SR * 5):                      # potong per 5 dtk supaya contoh lebih banyak
        seg = x[k:k + R.SR * 5]
        if len(seg) > R.SR // 2:
            eng.convert(seg, vdir)
    print(f"  kalibrasi {i + 1}/{len(blobs)}: {len(x) / R.SR:.1f} dtk")
v.gen.run = orig
feeds = feeds[: a.max_feeds]
print(f"{len(feeds)} contoh masukan terekam")

# 2) pilih Conv yang dikuantisasi: hanya ResBlock generator (porsi terbesar kerjanya)
m = onnx.load(src)
convs = [n.name for n in m.graph.node if n.op_type == "Conv"]
keep = [n for n in convs if "resblocks" in n]
if not keep:
    keep = [n for n in convs if not any(s in n for s in ("conv_pre", "conv_post", "noise_conv", "enc_p", "flow"))]
exclude = [n for n in convs if n not in set(keep)]
print(f"Conv total {len(convs)}; dikuantisasi {len(keep)}; dibiarkan fp32 {len(exclude)}")
if not keep:
    sys.exit("Tidak ada Conv yang cocok dikuantisasi (kirim daftar nama node ke Claude).")

class Reader(CalibrationDataReader):
    def __init__(self): self.it = iter(feeds)
    def get_next(self): return next(self.it, None)

pre = os.path.join(vdir, "voice_pre.onnx")
try:
    from onnxruntime.quantization.shape_inference import quant_pre_process
    quant_pre_process(src, pre, skip_symbolic_shape=True)
    qin = pre
except Exception as e:
    print("pre-process dilewati:", str(e)[:120]); qin = src

t0 = time.time()
quantize_static(qin, dst, Reader(), quant_format=QuantFormat.QOperator,
                op_types_to_quantize=["Conv"], nodes_to_exclude=exclude,
                per_channel=True, weight_type=QuantType.QInt8, activation_type=QuantType.QUInt8)
if os.path.isfile(pre): os.remove(pre)
print(f"kuantisasi {time.time() - t0:.0f} dtk: {os.path.getsize(src) / 1e6:.0f} MB -> {os.path.getsize(dst) / 1e6:.0f} MB")

# 3) uji banding: kalimat sama, fp32 vs int8 (waktu di PC TIDAK mewakili HP; yang penting suaranya)
def sess(p):
    so = ort.SessionOptions(); so.log_severity_level = 3
    return ort.InferenceSession(p, so, providers=["CPUExecutionProvider"])
f = max(feeds, key=lambda d: d["phone"].shape[1])
for tag, p in (("fp32", src), ("int8", dst)):
    s = sess(p); feed = {k: x for k, x in f.items() if k in {i.name for i in s.get_inputs()}}
    s.run(None, feed); t = time.time(); out = s.run(None, feed)[0]; dt = time.time() - t
    y = np.asarray(out, np.float32).reshape(-1)
    y = y / max(1.0, np.abs(y).max() / 0.99)
    open(os.path.join(vdir, f"ab_{tag}.wav"), "wb").write(R.wav_bytes(y, v.sr))
    print(f"  {tag}: {dt * 1000:.0f} ms untuk {len(y) / v.sr:.1f} dtk audio (PC)")
# 4) paket untuk HP: <models>/hp/<nama>.zip = voice.onnx + meta.json + voice_int8.onnx (diimpor lewat "Tambah suara..." di app)
import zipfile
hp = os.path.join(a.models, "hp"); os.makedirs(hp, exist_ok=True)
zp = os.path.join(hp, a.voice + ".zip")
with zipfile.ZipFile(zp, "w", zipfile.ZIP_STORED) as z:          # onnx hampir tak bisa dikompres; STORED lebih cepat
    for f in ("voice.onnx", "meta.json", "voice_int8.onnx"):
        z.write(os.path.join(vdir, f), f)
print(f"\nPaket HP: {zp} ({os.path.getsize(zp) / 1e6:.0f} MB)")
print(f"Selesai. Dengarkan {vdir}\\ab_fp32.wav lalu ab_int8.wav. Kalau int8 berdesis/serak, jangan kirim zip-nya ke HP.")
print("Di HP: Tambah suara... -> pilih zip itu (nama zip = nama suara). Lalu pakai sakelar 'Pakai berkas INT8' untuk A/B dan lihat angka 'RVC ... ms'.")

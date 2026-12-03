#!/usr/bin/env python3
"""
export_rvc_onnx.py - ALAT BUILD (tidak ikut paket). Mengubah aset Applio/RVC menjadi format runtime ringan.

Dijalankan dengan Python yang punya torch + transformers + onnx + onnxruntime (+ faiss untuk index), dari mana saja:

  # sekali saja: HuBERT/contentvec -> models/rvc/contentvec.onnx  (+ swift.onnx disalin dari Applio)
  python export_rvc_onnx.py embedder --applio C:\\path\\applio --out dist\\TalkCraft\\models\\rvc

  # tiap suara: .pth + .index -> models/voices/<nama>/{voice.onnx,index.npy,meta.json}
  python export_rvc_onnx.py voice --applio C:\\path\\applio --pth kobo.pth --index kobo.index --out dist\\TalkCraft\\models\\voices\\kobo

Opsi: --fp16 (grafik half; lebih kecil, uji dulu didengar. Untuk voice, fase NSF bisa berderak di fp16),
      --centers 20000 (ukuran index.npy), --opset 17.
Model RVC v1 dan v2 dengan f0 didukung (v1 = fitur 256-dim lewat final_proj, v2 = 768-dim); tanpa-f0 ditolak.
CATATAN: ditulis dari pengetahuan struktur Applio (rvc.lib.utils.get_hubert_model_class, rvc.lib.algorithm.synthesizers.Synthesizer).
Kalau nama modul/argumen di versi Applio-mu berbeda, skrip berhenti dengan pesan jelas; kirim pesannya.
"""
import argparse, inspect, json, os, shutil, sys, time, warnings
import numpy as np

# Deprecation/TracerWarning/constant-folding dari torch.onnx itu normal & tidak berbahaya (terbukti: korelasi 0.997+). Peringatan kita sendiri memakai print().
warnings.filterwarnings("ignore")


def _applio(path):
    path = os.path.abspath(path)
    if not os.path.isfile(os.path.join(path, "core.py")):
        sys.exit(f"Folder Applio tidak valid (core.py tidak ada): {path}")
    os.chdir(path)
    sys.path.insert(0, path)
    return path


def _fp16(src, dst):
    try:
        import onnx
        from onnxconverter_common import float16
    except ImportError:
        sys.exit("--fp16 butuh: pip install onnxconverter-common")
    m = onnx.load(src)
    onnx.save(float16.convert_float_to_float16(m, keep_io_types=True), dst)


def _check(a, b, name):
    a, b = np.asarray(a, np.float64).ravel(), np.asarray(b, np.float64).ravel()
    n = min(len(a), len(b))
    c = np.corrcoef(a[:n], b[:n])[0, 1] if n > 1 else 0
    print(f"  uji {name}: korelasi {c:.4f} (panjang {len(a)} vs {len(b)})")
    return c


# ---------------------------------------------------------------- embedder
def export_embedder(a):
    applio = _applio(a.applio)
    import torch
    from rvc.lib.utils import get_hubert_model_class
    src = os.path.join(applio, "rvc", "models", "embedders", a.embedder)
    if not os.path.isfile(os.path.join(src, "pytorch_model.bin")):
        sys.exit(f"Embedder tidak ada di {src}. Jalankan Applio --prereq sekali (online) dulu.")
    os.makedirs(a.out, exist_ok=True)
    model = get_hubert_model_class().from_pretrained(src).eval()

    class Wrap(torch.nn.Module):
        def __init__(self, m):
            super().__init__()
            self.m = m

        def forward(self, wav):
            h = self.m(wav)["last_hidden_state"]             # [1, T50, 768]  -> v2
            fp = getattr(self.m, "final_proj", None)
            if fp is None:
                return (h,)
            return h, fp(h)                                  # [1, T50, 256]  -> v1 (Applio: final_proj(last_hidden_state))

    w = Wrap(model).eval()
    HAS_V1 = hasattr(model, "final_proj")
    OUT_NAMES = ["feats", "feats256"] if HAS_V1 else ["feats"]
    dummy = torch.randn(1, 16000 * 2)
    dst = os.path.join(a.out, "contentvec.onnx")
    tmp = dst + ".tmp"
    with torch.no_grad():
        torch.onnx.export(w, (dummy,), tmp, input_names=["wav"], output_names=OUT_NAMES,
                          dynamic_axes={"wav": {1: "n"}, **{n: {1: "t"} for n in OUT_NAMES}}, opset_version=a.opset, dynamo=False)
        refs = [r.numpy() for r in w(dummy)]
    if a.fp16:
        _fp16(tmp, dst)
        os.remove(tmp)
    else:
        os.replace(tmp, dst)
    import onnxruntime as ort
    outs = ort.InferenceSession(dst, providers=["CPUExecutionProvider"]).run(None, {"wav": dummy.numpy()})
    for nm, r, o in zip(OUT_NAMES, refs, outs):
        if _check(r, o, "contentvec/" + nm) < 0.99:
            print("PERINGATAN: keluaran ONNX menyimpang dari torch:", nm)
    if not HAS_V1:
        print("PERINGATAN: embedder tidak punya final_proj -> model suara v1 TIDAK bisa dipakai.")
    json.dump({"outputs": OUT_NAMES}, open(os.path.join(a.out, "embedder.json"), "w"))
    dstsw = os.path.join(a.out, "swift.onnx")
    sw = os.path.join(applio, "rvc", "models", "predictors", "swift.onnx")
    if os.path.isfile(sw):
        shutil.copy2(sw, dstsw)
        print("  swift.onnx disalin dari Applio")
    elif not os.path.isfile(dstsw):
        # swift.onnx tidak ada di repo Applio; sumbernya HuggingFace (sama dgn prerequisites_download.py)
        import urllib.request
        url = "https://huggingface.co/IAHispano/Applio/resolve/main/Resources/predictors/swift.onnx"
        try:
            urllib.request.urlretrieve(url, dstsw + ".tmp")
            os.replace(dstsw + ".tmp", dstsw)
            print("  swift.onnx diunduh")
        except Exception as e:
            print("PERINGATAN: swift.onnx gagal diunduh (", e, ") - unduh manual dari", url, "ke", a.out)
    print(f"selesai: {dst} ({os.path.getsize(dst) / 1e6:.0f} MB)")


# ---------------------------------------------------------------- suara
def export_voice(a):
    applio = _applio(a.applio)
    import torch
    from rvc.lib.algorithm.synthesizers import Synthesizer
    # FIX LayerNorm: Applio memakai (x.size(-1),) sbg normalized_shape -> tidak konstan saat trace ONNX.
    # Ganti dgn int dari bentuk parameter (konstan). Matematikanya identik; folder Applio tidak diubah.
    from rvc.lib.algorithm.normalization import LayerNorm as _LN

    def _ln_forward(self, x):
        x = x.transpose(1, -1)
        x = torch.nn.functional.layer_norm(x, (int(self.gamma.shape[0]),), self.gamma, self.beta, self.eps)
        return x.transpose(1, -1)
    _LN.forward = _ln_forward
    pth = os.path.abspath(a.pth) if not os.path.isabs(a.pth) else a.pth
    cpt = torch.load(pth, map_location="cpu", weights_only=True)
    version, use_f0 = cpt.get("version", "v1"), int(cpt.get("f0", 1))
    if version not in ("v1", "v2") or not use_f0:
        sys.exit(f"Ditolak: {os.path.basename(pth)} adalah {version}, f0={use_f0}. Hanya v1/v2 dengan f0 yang didukung "
                 "(model tanpa f0 jarang dan butuh jalur ekspor lain).")
    hidden = 256 if version == "v1" else 768
    print(f"  model {version}, f0, fitur {hidden}-dim")
    cfg = list(cpt["config"])
    cfg[-3] = cpt["weight"]["emb_g.weight"].shape[0]
    sr = int(cfg[-1])
    kw = dict(use_f0=True, text_enc_hidden_dim=hidden, vocoder=cpt.get("vocoder", "HiFi-GAN"), checkpointing=False)
    sig = inspect.signature(Synthesizer.__init__).parameters
    kw = {k: v for k, v in kw.items() if k in sig or any(p.kind == p.VAR_KEYWORD for p in sig.values())}
    net = Synthesizer(*cfg, **kw)
    if hasattr(net, "enc_q"):
        del net.enc_q
    net.load_state_dict(cpt["weight"], strict=False)
    net.eval()

    inf = inspect.signature(net.infer).parameters
    pf_name = next((n for n in ("nsff0", "pitchf") if n in inf), None)
    if pf_name is None or "pitch" not in inf:
        sys.exit(f"Synthesizer.infer punya argumen tak dikenal: {list(inf)}. Kirim ke Claude.")

    class Wrap(torch.nn.Module):
        def __init__(self, n):
            super().__init__()
            self.n = n

        def forward(self, phone, phone_lengths, sid, rate, pitch, nsff0):
            r = self.n.infer(phone, phone_lengths, **{"pitch": pitch, pf_name: nsff0, "sid": sid})
            r = r[0] if isinstance(r, (tuple, list)) else r
            return r.reshape(1, 1, -1)

    w = Wrap(net).eval()
    T = 200
    g = torch.Generator().manual_seed(0)
    phone = torch.randn(1, T, hidden, generator=g) * 0.5
    pitch = torch.randint(20, 200, (1, T), generator=g)
    nsff0 = 100 + torch.rand(1, T, generator=g) * 200
    args = (phone, torch.tensor([T]), torch.tensor([0]), torch.tensor([1.0]), pitch, nsff0)
    os.makedirs(a.out, exist_ok=True)
    dst = os.path.join(a.out, "voice.onnx")
    tmp = dst + ".tmp"
    t0 = time.time()
    with torch.no_grad():
        ref = w(*args).numpy()
        torch.onnx.export(w, args, tmp,
                          input_names=["phone", "phone_lengths", "sid", "rate", "pitch", "nsff0"], output_names=["audio"],
                          dynamic_axes={"phone": {1: "t"}, "pitch": {1: "t"}, "nsff0": {1: "t"}, "audio": {2: "s"}},
                          opset_version=a.opset, dynamo=False)
    print(f"  ekspor {time.time() - t0:.0f} s")
    if a.fp16:
        _fp16(tmp, dst)
        os.remove(tmp)
    else:
        os.replace(tmp, dst)
    import onnxruntime as ort
    sess = ort.InferenceSession(dst, providers=["CPUExecutionProvider"])
    feed = {"phone": phone.numpy(), "phone_lengths": np.array([T], np.int64), "sid": np.array([0], np.int64),
            "rate": np.array([1.0], np.float32), "pitch": pitch.numpy().astype(np.int64), "nsff0": nsff0.numpy()}
    out = sess.run(None, {k: v for k, v in feed.items() if k in {i.name for i in sess.get_inputs()}})[0]
    print(f"  panjang keluaran {out.size} (harapan {T * (sr // 100)})")
    if out.size != T * (sr // 100):
        print("PERINGATAN: panjang keluaran tidak sama dengan T*hop; cek upsample_rates model.")
    # noise flow acak -> bandingkan spektrum rata-rata, bukan bentuk gelombang
    def spec(x):
        x = np.asarray(x, np.float64).ravel()
        n = len(x) // 2048 * 2048
        return np.log(np.abs(np.fft.rfft(x[:n].reshape(-1, 2048), axis=1)).mean(0) + 1e-6)
    c = _check(spec(ref), spec(out), "spektrum rata-rata")
    if c < 0.9 or not np.isfinite(out).all():
        print("PERINGATAN: keluaran ONNX mencurigakan. Dengarkan hasilnya sebelum dipakai.")

    meta = {"version": version, "sr": sr, "f0": 1, "hidden": hidden, "fp16": bool(a.fp16), "source": os.path.basename(pth)}
    json.dump(meta, open(os.path.join(a.out, "meta.json"), "w"))
    if a.index:
        export_index(a.index, os.path.join(a.out, "index.npy"), a.centers)
    print(f"selesai: {dst} ({os.path.getsize(dst) / 1e6:.0f} MB), sr {sr}")


def export_index(path, out, centers):
    try:
        import faiss
    except ImportError:
        print("PERINGATAN: faiss tidak ada, index dilewati (suara tetap jalan tanpa index).")
        return
    ix = faiss.read_index(path)
    big = ix.reconstruct_n(0, ix.ntotal).astype(np.float32)
    n0 = len(big)
    if centers and n0 > centers:
        try:
            from sklearn.cluster import MiniBatchKMeans
            big = MiniBatchKMeans(n_clusters=centers, batch_size=8192, init="random", n_init=1,
                                  random_state=0, compute_labels=False).fit(big).cluster_centers_.astype(np.float32)
        except ImportError:
            print("  sklearn tidak ada: memakai subsampel acak (kualitas sedikit di bawah k-means)")
            big = big[np.random.default_rng(0).choice(n0, centers, replace=False)]
    np.save(out, big.astype(np.float16))
    print(f"  index {n0} -> {len(big)} vektor, {os.path.getsize(out) / 1e6:.0f} MB")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    e = sub.add_parser("embedder")
    e.add_argument("--applio", required=True)
    e.add_argument("--out", required=True)
    e.add_argument("--embedder", default="contentvec")
    e.add_argument("--fp16", action="store_true")
    e.add_argument("--opset", type=int, default=17)
    e.set_defaults(fn=export_embedder)
    v = sub.add_parser("voice")
    v.add_argument("--applio", required=True)
    v.add_argument("--pth", required=True)
    v.add_argument("--index", default="")
    v.add_argument("--out", required=True)
    v.add_argument("--fp16", action="store_true")
    v.add_argument("--centers", type=int, default=20000)
    v.add_argument("--opset", type=int, default=17)
    v.set_defaults(fn=export_voice)
    a = ap.parse_args()
    for k in ("applio", "out", "pth", "index"):      # absolutkan SEBELUM os.chdir(applio)
        if getattr(a, k, ""):
            setattr(a, k, os.path.abspath(getattr(a, k)))
    a.fn(a)


if __name__ == "__main__":
    main()

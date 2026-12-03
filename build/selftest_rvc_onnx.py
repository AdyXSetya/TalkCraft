#!/usr/bin/env python3
"""
selftest_rvc_onnx.py - uji PIPA (bukan kualitas suara): membuat model ONNX tiruan dengan signature yang sama
seperti hasil export_rvc_onnx.py, lalu menjalankan app/rvc_onnx.py. Butuh: numpy onnx onnxruntime (scipy opsional).
  python build/selftest_rvc_onnx.py
"""
import json, os, sys, tempfile, time
import numpy as np
import onnx
from onnx import helper as h, TensorProto as TP, numpy_helper as nh

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "app"))
import rvc_onnx as R


def save(nodes, ins, outs, inits, path):
    g = h.make_graph(nodes, "g", ins, outs, inits)
    m = h.make_model(g, opset_imports=[h.make_opsetid("", 17)])
    m.ir_version = 8
    onnx.checker.check_model(m)
    onnx.save(m, path)


def fake_contentvec(path, v1=True):
    """v1=True: dua keluaran (feats 768, feats256) seperti hasil export baru; False: embedder lama (hanya feats)."""
    w = nh.from_array(np.random.randn(768, 1, 400).astype(np.float32) * 0.01, "w")
    w2 = nh.from_array(np.random.randn(256, 1, 400).astype(np.float32) * 0.01, "w2")
    nodes = [h.make_node("Unsqueeze", ["wav", "ax"], ["x3"]),
             h.make_node("Conv", ["x3", "w"], ["y"], kernel_shape=[400], strides=[320]),
             h.make_node("Transpose", ["y"], ["feats"], perm=[0, 2, 1])]
    outs = [h.make_tensor_value_info("feats", TP.FLOAT, [1, "t", 768])]
    ini = [w, nh.from_array(np.array([1], np.int64), "ax")]
    if v1:
        nodes += [h.make_node("Conv", ["x3", "w2"], ["y2"], kernel_shape=[400], strides=[320]),
                  h.make_node("Transpose", ["y2"], ["feats256"], perm=[0, 2, 1])]
        outs.append(h.make_tensor_value_info("feats256", TP.FLOAT, [1, "t", 256]))
        ini.append(w2)
    save(nodes, [h.make_tensor_value_info("wav", TP.FLOAT, [1, "n"])], outs, ini, path)


def fake_swift(path):
    ini = [nh.from_array(np.zeros((1, 1, 256), np.float32), "w"), nh.from_array(np.array([150.0], np.float32), "bp"),
           nh.from_array(np.array([0.9], np.float32), "bc"), nh.from_array(np.array([1], np.int64), "ax")]
    nodes = [h.make_node("Unsqueeze", ["audio", "ax"], ["x3"]),
             h.make_node("Conv", ["x3", "w", "bp"], ["p3"], kernel_shape=[256], strides=[256]),
             h.make_node("Conv", ["x3", "w", "bc"], ["c3"], kernel_shape=[256], strides=[256]),
             h.make_node("Squeeze", ["p3", "ax"], ["pitch"]), h.make_node("Squeeze", ["c3", "ax"], ["confidence"]),
             h.make_node("Identity", ["fmin"], ["fmin_o"]), h.make_node("Identity", ["fmax"], ["fmax_o"])]
    save(nodes, [h.make_tensor_value_info("audio", TP.FLOAT, [1, "n"]), h.make_tensor_value_info("fmin", TP.FLOAT, []),
                 h.make_tensor_value_info("fmax", TP.FLOAT, [])],
         [h.make_tensor_value_info("pitch", TP.FLOAT, [1, "t"]), h.make_tensor_value_info("confidence", TP.FLOAT, [1, "t"]),
          h.make_tensor_value_info("fmin_o", TP.FLOAT, []), h.make_tensor_value_info("fmax_o", TP.FLOAT, [])], ini, path)


def fake_voice(path, hop, hidden=768):
    ini = [nh.from_array(np.ones((1, 1, hop), np.float32) * 0.001, "w"), nh.from_array(np.array([1], np.int64), "ax")]
    nodes = [h.make_node("Unsqueeze", ["nsff0", "ax"], ["f3"]),
             h.make_node("ConvTranspose", ["f3", "w"], ["audio"], kernel_shape=[hop], strides=[hop])]
    ins = [h.make_tensor_value_info("phone", TP.FLOAT, [1, "t", hidden]), h.make_tensor_value_info("phone_lengths", TP.INT64, [1]),
           h.make_tensor_value_info("sid", TP.INT64, [1]), h.make_tensor_value_info("rate", TP.FLOAT, [1]),
           h.make_tensor_value_info("pitch", TP.INT64, [1, "t"]), h.make_tensor_value_info("nsff0", TP.FLOAT, [1, "t"])]
    save(nodes, ins, [h.make_tensor_value_info("audio", TP.FLOAT, [1, 1, "s"])], ini, path)


def main():
    d = tempfile.mkdtemp()
    rv, vd = os.path.join(d, "rvc"), os.path.join(d, "v", "tes")
    os.makedirs(rv)
    os.makedirs(vd)
    vd1 = os.path.join(d, "v", "tes_v1")
    os.makedirs(vd1)
    fake_contentvec(os.path.join(rv, "contentvec.onnx"))
    fake_swift(os.path.join(rv, "swift.onnx"))
    sr = 40000
    fake_voice(os.path.join(vd, "voice.onnx"), sr // 100)
    json.dump({"version": "v2", "sr": sr, "f0": 1, "hidden": 768}, open(os.path.join(vd, "meta.json"), "w"))
    np.save(os.path.join(vd, "index.npy"), np.random.randn(500, 768).astype(np.float16))
    fake_voice(os.path.join(vd1, "voice.onnx"), sr // 100, hidden=256)
    json.dump({"version": "v1", "sr": sr, "f0": 1, "hidden": 256}, open(os.path.join(vd1, "meta.json"), "w"))
    np.save(os.path.join(vd1, "index.npy"), np.random.randn(500, 256).astype(np.float16))

    ok = True
    def check(name, cond, info=""):
        nonlocal ok
        ok &= bool(cond)
        print(("OK   " if cond else "GAGAL"), name, info)

    # highpass vs scipy
    x = (np.random.randn(48000) * 0.1 + np.sin(np.arange(48000) / 30)).astype(np.float32)
    y = R.highpass_48(x)
    try:
        from scipy import signal
        bh, ah = signal.butter(5, 48, "high", fs=16000)
        ref = signal.filtfilt(bh, ah, x)
        e = np.abs(y[2000:-2000] - ref[2000:-2000]).max()
        check("highpass == scipy.filtfilt (tengah sinyal)", e < 1e-3, f"selisih maks {e:.1e}")
    except ImportError:
        print("lewati perbandingan scipy")

    eng = R.OnnxRVC(rv, "cpu", bucket=50)
    for sec in (0.4, 1.0, 2.37, 6.0):
        a = (np.sin(np.arange(int(sec * 16000)) / 20) * 0.3).astype(np.float32)
        t0 = time.time()
        o, osr = eng.convert(a, vd, pitch=2, index_rate=0.5, protect=0.33)
        exp = int(sec * sr)
        check(f"panjang {sec}s", abs(len(o) - exp) <= sr // 50 and osr == sr, f"keluar {len(o)} vs ~{exp} ({(time.time()-t0)*1000:.0f} ms)")
        check("  tanpa NaN", np.isfinite(o).all())
    # ---- v1 (fitur 256-dim) ----
    for sec in (0.4, 2.37):
        a = (np.sin(np.arange(int(sec * 16000)) / 20) * 0.3).astype(np.float32)
        o, osr = eng.convert(a, vd1, pitch=0, index_rate=0.5, protect=0.33)
        check(f"v1 panjang {sec}s", abs(len(o) - int(sec * sr)) <= sr // 50 and osr == sr, f"keluar {len(o)}")
        check("  v1 tanpa NaN", np.isfinite(o).all())
    # embedder lama (tanpa feats256) + suara v1 -> pesan jelas, suara v2 tetap jalan
    rv_old = os.path.join(d, "rvc_old")
    os.makedirs(rv_old)
    fake_contentvec(os.path.join(rv_old, "contentvec.onnx"), v1=False)
    fake_swift(os.path.join(rv_old, "swift.onnx"))
    eng_old = R.OnnxRVC(rv_old, "cpu", bucket=50)
    a = (np.sin(np.arange(16000) / 20) * 0.3).astype(np.float32)
    o, _ = eng_old.convert(a, vd, index_rate=0)
    check("embedder lama + suara v2 tetap jalan", np.isfinite(o).all() and len(o) > 0)
    try:
        eng_old.convert(a, vd1, index_rate=0)
        check("embedder lama + suara v1 -> error jelas", False)
    except RuntimeError as e:
        check("embedder lama + suara v1 -> error jelas", "feats256" in str(e))
    eng2 = R.OnnxRVC(rv, "cpu", bucket=0)
    a = (np.sin(np.arange(32000) / 20) * 0.3).astype(np.float32)
    o1, _ = eng.convert(a, vd, index_rate=0)
    o2, _ = eng2.convert(a, vd, index_rate=0)
    n = min(len(o1), len(o2))
    check("bucket == tanpa bucket", np.abs(o1[:n] - o2[:n]).max() < 1e-4, f"{len(o1)} vs {len(o2)}")
    t0 = time.time()
    long_a = (np.sin(np.arange(16000 * 95) / 20) * 0.3).astype(np.float32)
    o, _ = eng.convert(long_a, vd)
    check("audio 95 detik (jalur potong)", abs(len(o) - 95 * sr) <= sr // 10, f"{len(o)} ({(time.time()-t0):.1f}s)")
    w = R.wav_bytes(o[:sr], sr)
    x2, s2 = R.read_wav(w)
    check("WAV bolak-balik", s2 == sr and len(x2) == sr)
    print("device:", eng.devices())
    print("SEMUA LULUS" if ok else "ADA YANG GAGAL")
    sys.exit(0 if ok else 1)


if __name__ == "__main__":
    main()

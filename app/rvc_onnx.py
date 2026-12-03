#!/usr/bin/env python3
"""
rvc_onnx.py - mesin RVC ringan: ONNX Runtime saja. TANPA torch, faiss, librosa, scipy, Applio.

Jalur data (semua di memori, tanpa file sementara):
  audio 16 kHz mono -> highpass 48 Hz -> pad -> SWIFT (f0, ONNX kecil, CPU) + contentvec.onnx (GPU/CPU)
  -> (opsional) retrieval index.npy (numpy) -> x2 upsample -> protect -> voice.onnx (GPU/CPU) -> audio tgt_sr

Logika meniru rvc/infer/pipeline.py milik Applio (x_pad=1, split titik senyap untuk audio panjang).
Sesi ONNX GPU (DirectML/CUDA) otomatis jatuh ke CPU kalau gagal dibuat/dijalankan.

Berkas yang dibutuhkan (hasil build/export_rvc_onnx.py):
  models/rvc/contentvec.onnx, models/rvc/swift.onnx
  models/voices/<nama>/voice.onnx, index.npy (opsional), meta.json
"""
import json, os, threading, time
import numpy as np

SR = 16000
WINDOW = 160                       # 10 ms @16k  -> 100 frame/detik
F0_MIN, F0_MAX = 50.0, 1100.0
MEL_MIN = 1127 * np.log(1 + F0_MIN / 700)
MEL_MAX = 1127 * np.log(1 + F0_MAX / 700)

# konstanta SWIFT (sama dengan rvc/lib/predictors/Swift.py)
S_HOP, S_FMIN, S_FMAX = 256, 46.875, 2093.75
S_LOOK, S_LEFT, S_WIN, S_SIL = 10, 11, 1875, 1e-3


def _log(*a):
    print(time.strftime("%H:%M:%S"), "[rvc]", *a, flush=True)


# ------------------------------------------------------------------ util audio
def resample(x, sr_in, sr_out):
    if sr_in == sr_out:
        return x.astype(np.float32, copy=False)
    try:
        import soxr
        return soxr.resample(x.astype(np.float32), sr_in, sr_out, quality="VHQ")
    except ImportError:  # cadangan kasar; paket build selalu membawa soxr
        n = int(round(len(x) * sr_out / sr_in))
        return np.interp(np.linspace(0, len(x) - 1, n), np.arange(len(x)), x).astype(np.float32)


def highpass_48(x, fc=48.0, order=5):
    """Padanan filtfilt(butter(5, 48Hz, highpass)): fase nol, |H|^2 = 1/(1+(fc/f)^(2N)). Tanpa scipy."""
    n = len(x)
    pad = min(n - 1, 4000)
    xp = np.pad(x.astype(np.float64), (pad, pad), mode="reflect") if pad > 0 else x.astype(np.float64)
    m = 1 << (len(xp) - 1).bit_length()
    X = np.fft.rfft(xp, m)
    f = np.fft.rfftfreq(m, 1.0 / SR)
    g = np.zeros_like(f)
    nz = f > 0
    g[nz] = 1.0 / (1.0 + (fc / f[nz]) ** (2 * order))
    y = np.fft.irfft(X * g, m)[:len(xp)]
    return y[pad:pad + n]


def wav_bytes(audio, sr):
    import io, wave
    pcm = (np.clip(audio, -1, 1) * 32767.0).astype("<i2")
    bio = io.BytesIO()
    with wave.open(bio, "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(int(sr))
        w.writeframes(pcm.tobytes())
    return bio.getvalue()


def read_wav(data):
    import io, wave
    with wave.open(io.BytesIO(data), "rb") as w:
        sr, ch, sw, n = w.getframerate(), w.getnchannels(), w.getsampwidth(), w.getnframes()
        raw = w.readframes(n)
    if sw != 2:
        raise ValueError(f"WAV {sw * 8}-bit tidak didukung (harus 16-bit)")
    x = np.frombuffer(raw, "<i2").astype(np.float32) / 32768.0
    if ch > 1:
        x = x.reshape(-1, ch).mean(axis=1)
    return x, sr


# ------------------------------------------------------------------ sesi ONNX (GPU -> CPU otomatis)
def available_providers():
    import onnxruntime as ort
    return ort.get_available_providers()


def provider_chain(pref):
    """pref: auto | cuda | dml | cpu  -> daftar provider yang dicoba berurutan."""
    av = available_providers()
    cuda, dml, cpu = "CUDAExecutionProvider", "DmlExecutionProvider", "CPUExecutionProvider"
    want = {"auto": [cuda, dml], "cuda": [cuda], "dml": [dml], "directml": [dml], "cpu": []}.get(str(pref).lower(), [cuda, dml])
    return [p for p in want if p in av] + [cpu]


class Runner:
    def __init__(self, path, pref="auto", threads=0, name=""):
        self.path, self.name, self.threads = path, name or os.path.basename(path), int(threads or 0)
        self.chain = provider_chain(pref)
        self.sess = None
        self._build(self.chain)

    def _build(self, chain):
        import onnxruntime as ort
        so = ort.SessionOptions()
        so.log_severity_level = 3
        so.add_session_config_entry("session.intra_op.allow_spinning", "0")
        if self.threads > 0:
            so.intra_op_num_threads = self.threads
        if chain[0] == "DmlExecutionProvider":      # wajib untuk DirectML
            so.enable_mem_pattern = False
            so.execution_mode = ort.ExecutionMode.ORT_SEQUENTIAL
        self.sess = ort.InferenceSession(self.path, so, providers=chain)
        self.active = self.sess.get_providers()[0]
        self.inputs = {i.name: i for i in self.sess.get_inputs()}
        self.outs = [o.name for o in self.sess.get_outputs()]

    def dtype(self, name):
        return np.float16 if "float16" in self.inputs[name].type else np.float32

    def run(self, feed, out=None):
        feed = {k: v for k, v in feed.items() if k in self.inputs}     # model ter-slim bisa membuang input
        try:
            return self.sess.run(out, feed)
        except Exception as e:
            if self.active == "CPUExecutionProvider":
                raise
            _log(f"{self.name}: {self.active} gagal ({type(e).__name__}: {str(e)[:160]}) -> pindah ke CPU")
            self._build(["CPUExecutionProvider"])
            return self.sess.run(out, feed)


# ------------------------------------------------------------------ SWIFT f0 (port numpy dari Applio)
def _swift_run(run, audio, fmin, fmax):
    pitch, conf = run.run({"audio": audio[None, :].astype(np.float32),
                           "fmin": np.asarray(fmin, np.float32), "fmax": np.asarray(fmax, np.float32)},
                          ["pitch", "confidence"])
    pitch = np.asarray(pitch[0], np.float64)
    conf = np.asarray(conf[0], np.float64)
    n = len(conf)
    hops = audio[:n * S_HOP].reshape(n, S_HOP) if len(audio) >= S_HOP else audio[None, :]
    conf[np.abs(hops).max(axis=1) < S_SIL] = 0.0
    return pitch, conf


def _swift_detect(run, sig, fmin, fmax):
    fmin, fmax = max(S_FMIN, float(fmin)), min(S_FMAX, float(fmax))
    if fmax <= fmin:
        fmin, fmax = S_FMIN, S_FMAX
    n = max(1, len(sig) // S_HOP)
    P, C = [], []
    for start in range(0, n, S_WIN):
        end = min(start + S_WIN, n)
        left = max(0, start - S_LEFT)
        win = sig[left * S_HOP:(end + S_LOOK) * S_HOP] if end < n else sig[left * S_HOP:]
        p, c = _swift_run(run, win, fmin, fmax)
        P.append(p[start - left:end - left])
        C.append(c[start - left:end - left])
    pitch, conf = np.concatenate(P), np.concatenate(C)
    return np.arange(len(pitch)) * (S_HOP / SR), pitch, conf


def _repair_subharmonics(pitch, conf, frame_period=S_HOP / SR):
    pitch = np.asarray(pitch, np.float64)
    conf = np.asarray(conf, np.float64)
    out = pitch.copy()
    rep = np.zeros(len(pitch), bool)
    i = 1
    while i < len(pitch) - 1:
        if not np.isfinite(pitch[i - 1:i + 1]).all() or np.any(pitch[i - 1:i + 1] <= 0):
            i += 1
            continue
        if conf[i - 1] < 0.5 or not 0.3 <= conf[i] < 0.95:
            i += 1
            continue
        ratio = pitch[i - 1] / pitch[i]
        factor = min((2, 3), key=lambda v: abs(np.log2(ratio / v)))
        if abs(1200 * np.log2(ratio / factor)) > 100:
            i += 1
            continue
        j = i
        while j < len(pitch) and (j - i) * frame_period < 1.0:
            if not np.isfinite(pitch[j]) or pitch[j] <= 0 or not 0.3 <= conf[j] < 0.95:
                break
            prev = pitch[i - 1] if j == i else pitch[j - 1] * factor
            if abs(1200 * np.log2(pitch[j] * factor / prev)) > 100:
                break
            j += 1
        if j > i and j < len(pitch) and np.isfinite(pitch[j]) and pitch[j] > 0 and conf[j] >= 0.5:
            ret_err = abs(1200 * np.log2(pitch[j] / (pitch[j - 1] * factor)))
            anc_err = abs(1200 * np.log2(pitch[j] / pitch[i - 1]))
            if ret_err <= 100 and anc_err <= 150:
                out[i:j] *= factor
                rep[i:j] = True
                i = j + 1
                continue
        i += 1
    return out, rep


def swift_f0(run, audio, p_len, f0_min=F0_MIN, f0_max=F0_MAX, thred=0.5):
    """f0 (Hz, 0 = tak bersuara) pada grid 10 ms sepanjang p_len."""
    if p_len <= 0:
        return np.zeros(0)
    ts, pitch, conf = _swift_detect(run, audio.astype(np.float32), f0_min, f0_max)
    if len(ts) == 0:
        return np.zeros(p_len)
    tgt = np.arange(p_len) * (WINDOW / SR)
    corr, rep = _repair_subharmonics(pitch, conf)
    rep &= (corr >= f0_min) & (corr <= f0_max)
    pitch = np.where(rep, corr, pitch)
    conf = np.where(rep, np.maximum(conf, thred), conf)
    conf_i = np.interp(tgt, ts, conf, left=0.0, right=0.0)
    voiced = (conf >= thred) & np.isfinite(pitch) & (pitch > 0)
    if not np.any(voiced):
        return np.zeros(p_len)
    f0 = np.exp2(np.interp(tgt, ts[voiced], np.log2(pitch[voiced])))
    f0[conf_i < thred] = 0.0
    return f0


def coarse_f0(f0, semitones):
    f0 = f0 * (2.0 ** (semitones / 12.0))
    mel = 1127 * np.log(1 + f0 / 700)
    pos = mel > 0
    mel[pos] = (mel[pos] - MEL_MIN) * 254 / (MEL_MAX - MEL_MIN) + 1
    mel[mel <= 1] = 1
    mel[mel > 255] = 255
    return np.rint(mel).astype(np.int64), f0.astype(np.float32)


# ------------------------------------------------------------------ model suara
class VoiceModel:
    def __init__(self, vdir, pref, threads):
        self.dir = vdir
        with open(os.path.join(vdir, "meta.json"), "r", encoding="utf-8") as f:
            self.meta = json.load(f)
        self.version = self.meta.get("version", "v2")
        if self.version not in ("v1", "v2") or not self.meta.get("f0", 1):
            raise RuntimeError(f"{vdir}: hanya model v1/v2 dengan f0 yang didukung mesin ONNX")
        self.hidden = 256 if self.version == "v1" else 768
        self.sr = int(self.meta["sr"])
        self.hop = self.sr // 100
        self.gen = Runner(os.path.join(vdir, "voice.onnx"), pref, threads, "voice.onnx")
        ip = os.path.join(vdir, "index.npy")
        self.big = self.big_sq = None
        if os.path.isfile(ip):
            big = np.load(ip).astype(np.float32)
            if big.ndim == 2 and big.shape[1] == self.hidden:
                self.big, self.big_sq = big, (big ** 2).sum(1)
            else:
                _log(f"{vdir}: index.npy berdimensi {big.shape}, model {self.version} butuh {self.hidden} -> index diabaikan")
        self.last_used = time.time()

    def retrieve(self, feats, rate, k=8):
        """feats [T,768] -> campuran dengan 8 tetangga terdekat (bobot (1/jarak^2)^2), padanan faiss.search."""
        q = feats.astype(np.float32)
        d = (q ** 2).sum(1, keepdims=True) - 2.0 * (q @ self.big.T) + self.big_sq[None, :]
        np.maximum(d, 1e-9, out=d)
        k = min(k, d.shape[1])
        ix = np.argpartition(d, k - 1, axis=1)[:, :k]
        sc = np.take_along_axis(d, ix, axis=1)
        w = np.square(1.0 / sc)
        w /= w.sum(axis=1, keepdims=True)
        near = (self.big[ix] * w[:, :, None]).sum(axis=1)
        return near * rate + (1.0 - rate) * q


# ------------------------------------------------------------------ mesin utama
class OnnxRVC:
    def __init__(self, rvc_dir, provider="auto", threads=0, bucket=50, max_voices=4):
        self.dir = rvc_dir
        self.provider, self.threads, self.bucket = provider, threads, int(bucket)
        self.max_voices = max_voices
        self.lock = threading.Lock()
        self.voices = {}
        for f in ("contentvec.onnx", "swift.onnx"):
            if not os.path.isfile(os.path.join(rvc_dir, f)):
                raise RuntimeError(f"{f} tidak ada di {rvc_dir} (jalankan build/export_rvc_onnx.py embedder)")
        self.emb = Runner(os.path.join(rvc_dir, "contentvec.onnx"), provider, threads, "contentvec.onnx")
        self.f0 = Runner(os.path.join(rvc_dir, "swift.onnx"), "cpu", 2, "swift.onnx")   # model 135 KB: CPU paling cepat

    def devices(self):
        return {"embedder": self.emb.active, "f0": self.f0.active,
                "voice": {n: v.gen.active for n, v in self.voices.items()}}

    def voice(self, vdir):
        v = self.voices.get(vdir)
        if v is None:
            if len(self.voices) >= self.max_voices:
                old = min(self.voices, key=lambda k: self.voices[k].last_used)
                del self.voices[old]
            v = self.voices[vdir] = VoiceModel(vdir, self.provider, self.threads)
        v.last_used = time.time()
        return v

    # ---- satu segmen (padanan Pipeline.voice_conversion) ----
    def _segment(self, v, audio, pitch, pitchf, index_rate, protect):
        if v.version == "v1":                      # v1: fitur 256-dim (final_proj); v2: 768-dim
            if "feats256" not in self.emb.outs:
                raise RuntimeError("contentvec.onnx lama tidak punya keluaran v1 (feats256). Ekspor ulang embedder: build.ps1 -Force")
            want = "feats256"
        else:
            want = "feats"
        feats = self.emb.run({"wav": audio[None, :].astype(self.emb.dtype("wav"))}, [want])[0].astype(np.float32)   # [1,T50,hidden]
        f0_ = feats.copy()
        if v.big is not None and index_rate > 0:
            feats = v.retrieve(feats[0], index_rate)[None]
        feats = np.repeat(feats, 2, axis=1)
        f0_ = np.repeat(f0_, 2, axis=1)
        p_len = min(len(audio) // WINDOW, feats.shape[1])
        feats, f0_ = feats[:, :p_len], f0_[:, :p_len]
        pitch, pitchf = pitch[:, :p_len], pitchf[:, :p_len]
        if protect < 0.5:
            ff = pitchf.copy()
            ff[pitchf > 0] = 1
            ff[pitchf < 1] = protect
            feats = feats * ff[..., None] + f0_ * (1 - ff[..., None])
        # bucket: samakan panjang ke kelipatan B frame -> bentuk input tetap (GPU tak perlu kompilasi ulang)
        T = p_len
        if self.bucket > 1:
            T = -(-p_len // self.bucket) * self.bucket
            if T > p_len:
                z = T - p_len
                feats = np.pad(feats, ((0, 0), (0, z), (0, 0)))
                pitch = np.pad(pitch, ((0, 0), (0, z)), constant_values=1)
                pitchf = np.pad(pitchf, ((0, 0), (0, z)))
        g = v.gen
        out = g.run({
            "phone": feats.astype(g.dtype("phone")),
            "phone_lengths": np.array([p_len], np.int64),
            "sid": np.array([0], np.int64),
            "rate": np.array([1.0], g.dtype("rate") if "rate" in g.inputs else np.float32),
            "pitch": pitch.astype(np.int64),
            "nsff0": pitchf.astype(g.dtype("nsff0") if "nsff0" in g.inputs else np.float32),
        })[0]
        return np.asarray(out, np.float32).reshape(-1)[:p_len * v.hop]

    # ---- konversi penuh (padanan Pipeline.pipeline) ----
    def convert(self, audio16, vdir, pitch=0, index_rate=0.5, protect=0.33):
        """audio16: float32 mono @16 kHz. Mengembalikan (audio float32, sr_keluaran)."""
        with self.lock:
            v = self.voice(vdir)
            audio = np.asarray(audio16, np.float32)
            mx = np.abs(audio).max() / 0.95 if len(audio) else 0
            if mx > 1:
                audio = audio / mx
            audio = highpass_48(audio).astype(np.float32)
            t_pad, t_pad_tgt = SR * 1, v.sr * 1
            t_query, t_center, t_max = SR * 6, SR * 38, SR * 41
            opt_ts = []
            if len(audio) + WINDOW > t_max:       # audio panjang: potong di titik paling senyap
                ap = np.pad(audio, (WINDOW // 2, WINDOW // 2), mode="reflect")
                asum = np.zeros_like(audio)
                for i in range(WINDOW):
                    asum += ap[i:i - WINDOW]
                for t in range(t_center, len(audio), t_center):
                    seg = np.abs(asum[t - t_query:t + t_query])
                    opt_ts.append(t - t_query + int(np.argmin(seg)))
            apad = np.pad(audio, (t_pad, t_pad), mode="reflect")
            extra = 0
            if self.bucket > 1 and not opt_ts:
                # samakan panjang total ke kelipatan bucket (refleksi di ujung kanan): contentvec dan voice hanya
                # pernah melihat himpunan bentuk yang terbatas, jadi semuanya bisa dipanaskan lebih dulu
                blk = self.bucket * WINDOW
                extra = -len(apad) % blk
                if extra:
                    apad = np.pad(apad, (0, extra), mode="reflect")
            p_len = len(apad) // WINDOW
            xn = apad / q if (q := np.quantile(np.abs(apad), 0.999)) > 0 else apad      # normalisasi khusus f0
            f0 = swift_f0(self.f0, xn, p_len)
            pitch_c, pitch_f = coarse_f0(f0, pitch)
            pitch_c, pitch_f = pitch_c[None, :p_len], pitch_f[None, :p_len]
            outs, s, t = [], 0, None
            for t in opt_ts:
                t = t // WINDOW * WINDOW
                o = self._segment(v, apad[s:t + 2 * t_pad + WINDOW],
                                  pitch_c[:, s // WINDOW:(t + 2 * t_pad) // WINDOW],
                                  pitch_f[:, s // WINDOW:(t + 2 * t_pad) // WINDOW], index_rate, protect)
                outs.append(o[t_pad_tgt:-t_pad_tgt])
                s = t
            tt = t if t is not None else 0
            o = self._segment(v, apad[tt:], pitch_c[:, tt // WINDOW:], pitch_f[:, tt // WINDOW:], index_rate, protect)
            if extra:                              # buang bantalan kiri 1 dtk + semua yang melebihi panjang asli
                outs.append(o[t_pad_tgt:t_pad_tgt + (len(audio) // WINDOW) * v.hop])
            else:
                outs.append(o[t_pad_tgt:-t_pad_tgt])
            res = np.concatenate(outs)
            m = np.abs(res).max() / 0.99 if len(res) else 0
            if m > 1:
                res = res / m
            return res.astype(np.float32), v.sr

    def warm_shapes(self, max_sec=8.0):
        """Panjang audio sintetis (sampel @16k) yang masing-masing jatuh tepat di satu bucket, dari terpendek sampai
        max_sec detik ucapan. Tanpa bucket (bucket<=1) hanya dua panjang contoh."""
        if self.bucket <= 1:
            return [int(1.5 * SR), int(4.0 * SR)]
        blk, pad2 = self.bucket * WINDOW, 2 * SR
        k0 = (pad2 + 80) // blk + 1
        k1 = max(k0, -(-(int(max_sec * SR) + pad2) // blk))
        return [k * blk - pad2 - 80 for k in range(k0, k1 + 1)]

    def warmup(self, vdir, max_sec=8.0, progress=None):
        """Jalankan audio sintetis di SETIAP bentuk bucket supaya kompilasi GPU / alokasi terjadi sebelum pengguna menunggu.
        progress(selesai, total) dipanggil tiap bentuk. Kembali: milidetik."""
        t0 = time.time()
        shapes = self.warm_shapes(max_sec)
        for i, n in enumerate(shapes):
            tt = np.arange(n) / SR
            x = (0.2 * np.sin(2 * np.pi * 140 * tt) * (0.6 + 0.4 * np.sin(2 * np.pi * 3 * tt))).astype(np.float32)
            self.convert(x, vdir)
            if progress:
                progress(i + 1, len(shapes))
        return (time.time() - t0) * 1000

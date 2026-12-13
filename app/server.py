#!/usr/bin/env python3
"""
server.py - gabungan ui_server.py + voice_server.py dalam SATU proses.

  /                      -> web/realtime_input.html
  /v1/*, /props, /health -> diteruskan (proxy) ke llama-server
  /speak                 -> teks -> Piper (offline) -> RVC (ONNX, cadangan Applio/torch) -> WAV
  /voices, /voice/health -> daftar suara & status
  /llm, /llm/select      -> daftar model LLM, status, ganti model (llama-server dikelola llm_manager.py)
  /voice/import, /voice/upload -> impor .pth (+.index) jadi voice.onnx lewat alat di tools\\ (lihat voice_import.py)
  /app/open              -> buka folder models/llm, models/voices, models/tts atau lang di Explorer
  /lang, /lang/<kode>    -> daftar bahasa UI (dipindai dari folder lang\\*.json) dan isi satu bahasa
  /app/pref              -> simpan pilihan UI (bahasa, tema) di data/settings.json

Dijalankan oleh launcher.py (bukan langsung oleh pengguna). Model suara dimuat di thread latar,
jadi UI langsung terbuka; /speak membalas 503 sampai suara siap.
Fase 2: RVC lewat ONNX Runtime (GPU DirectML/CUDA, jatuh ke CPU otomatis); Applio/torch hanya cadangan.
Tidak ada akses internet: edge-tts dan unduhan --prereq sudah dihapus.
"""
import argparse, http.client, json, os, re, shutil, subprocess, sys, tempfile, threading, time, traceback, uuid

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))   # Python embeddable tidak menambah folder skrip sendiri
from http.server import ThreadingHTTPServer, BaseHTTPRequestHandler
from urllib.parse import urlparse, parse_qs, unquote, quote
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import platform_util as pu
from llm_manager import LlmManager
from voice_import import VoiceImporter

PROXY_EXACT = {"/props", "/health", "/slots", "/metrics"}
VOICE_PATHS = {"/speak", "/voice/health", "/voices"}
MAX_UPLOAD = 600 * 1024 * 1024   # batas satu berkas unggahan (.pth/.index)
MAX_AVATAR = 500 * 1024 * 1024   # batas satu berkas avatar (.vrm / gambar / gif / video)
# Aset avatar: kind -> (subfolder di data/avatar, ekstensi yang boleh)
AV_KINDS = {"model": ("models", {".vrm", ".zip"}),
            "anim": ("anims", {".vrma", ".bvmd", ".vmd", ".mp3", ".ogg", ".wav", ".m4a"}),
            "bg": ("backgrounds", {".png", ".jpg", ".jpeg", ".webp", ".gif", ".svg", ".avif", ".mp4", ".webm"})}
AV_VIDEO = {".mp4", ".webm"}
SKIP_HEADERS = {"content-length", "transfer-encoding", "connection", "keep-alive"}


def log(*a):
    print(time.strftime("%H:%M:%S"), *a, flush=True)


# ============================================================ suara
class Voice:
    """Dua mesin RVC. engine=onnx (default bila model ONNX ada): onnxruntime saja, semua di memori.
    engine=torch: Applio + torch seperti Fase 1 (cadangan). engine=auto: onnx dulu, gagal -> torch."""

    def __init__(self, cfg, root):
        self.cfg, self.root = cfg, root
        self.ready, self.error, self.loading = False, None, False
        self.phase = "idle"               # idle | loading | warming | testing | ready | error
        self.progress = (0, 0)            # (langkah pemanasan selesai, total)
        self.warmed = set()               # folder suara yang sudah dipanaskan
        self.warm_ms, self.selftest = 0.0, None
        self.warm_lock = threading.Lock()
        self.lock = threading.Lock()      # satu konversi pada satu waktu (jalur torch)
        self.mode = None                  # "onnx" | "torch" setelah dimuat
        self.applio = os.path.join(root, "app", "applio")
        self.rvc_dir = self._p(cfg.get("rvc_dir", "models/rvc"))
        self.default_voices_dir = self._p(cfg.get("voices_dir", "models/voices"))
        self.voices_dir = self.default_voices_dir
        self.voices_custom = False
        self.piper_model = self._p(cfg.get("piper_model", ""))          # cadangan/legacy; daftar TTS sebenarnya dipindai dari tts_dir
        self.default_tts_dir = self._p(cfg.get("tts_dir", "models/tts"))
        self.tts_dir = self.default_tts_dir
        self.tts_custom = False
        self.tts_name = ""
        self.tts_cache = {}
        self.tmp = None
        self.onnx = None
        self.vc = None
        self.tts_bytes = None

    def _p(self, p):
        return "" if not p else (p if os.path.isabs(p) else os.path.normpath(os.path.join(self.root, p)))

    def set_dir(self, path, save):
        """Ganti folder suara (kosong = bawaan). Daftar suara dipindai tiap dipanggil dan model dimuat saat dipakai, jadi langsung berlaku."""
        if path:
            path = os.path.normpath(path)
            if not os.path.isabs(path) or not os.path.isdir(path):
                raise ValueError("folder tidak ditemukan: " + str(path))
        self.voices_dir, self.voices_custom = (path, True) if path else (self.default_voices_dir, False)
        save("voices_dir", path)
        log("folder suara ->", self.voices_dir)

    # ---- daftar suara: discan ulang tiap dipanggil, jadi model baru langsung muncul ----
    def _onnx_ready(self):
        return all(os.path.isfile(os.path.join(self.rvc_dir, f)) for f in ("contentvec.onnx", "swift.onnx"))

    def _onnx_voices(self):
        out = {}
        if not os.path.isdir(self.voices_dir):
            return out
        for root, _, files in os.walk(self.voices_dir, followlinks=True):
            if "voice.onnx" in files and "meta.json" in files:
                name = os.path.basename(root)
                if name in out:
                    name = os.path.relpath(root, self.voices_dir)
                out[name] = (root, "index.npy" if "index.npy" in files else "")
        return out

    def _torch_voices(self):
        out = {}
        if not os.path.isdir(self.voices_dir):
            return out
        for root, _, files in os.walk(self.voices_dir, followlinks=True):
            idx = [f for f in files if f.lower().endswith(".index")]
            for f in sorted(files):
                if not f.lower().endswith(".pth"):
                    continue
                stem = f[:-4]
                m = (next((i for i in idx if i[:-6].lower() == stem.lower()), None)
                     or next((i for i in idx if stem.lower() in i.lower()), None))
                name = stem if stem not in out else os.path.relpath(os.path.join(root, stem), self.voices_dir)
                out[name] = (os.path.join(root, f), os.path.join(root, m) if m else "")
        return out

    def scan_voices(self):
        if self.mode == "onnx":
            return self._onnx_voices()
        if self.mode == "torch":
            return self._torch_voices()
        if str(self.cfg.get("engine", "auto")).lower() != "torch":
            ov = self._onnx_voices()
            if ov:
                return ov
        return self._torch_voices()

    def pending(self):
        """.pth yang belum punya voice.onnx (perlu dikonversi lewat build.ps1)."""
        if self.mode == "torch":
            return []
        done = set(self._onnx_voices())
        return sorted(n for n in self._torch_voices() if n not in done)

    def default_name(self):
        v = self.scan_voices()
        want = self.cfg.get("default_voice", "")
        if want in v:
            return want
        return sorted(v)[0] if v else ""

    def resolve(self, name):
        v = self.scan_voices()
        if not v:
            raise RuntimeError("tidak ada model suara di " + self.voices_dir + " (voice.onnx atau .pth)")
        if name and name in v:
            return name, v[name]
        n = self.default_name()
        return n, v[n]

    # ---- muat mesin (thread latar) ----
    def start(self):
        threading.Thread(target=self._load_safe, daemon=True).start()

    def _load_safe(self):
        self.loading, self.phase = True, "loading"
        try:
            self._load()
            self.phase = "ready"
        except BaseException as e:
            self.phase = "error"
            self.error = f"{type(e).__name__}: {e}"
            log("SUARA GAGAL DIMUAT:", self.error)
            traceback.print_exc()
        finally:
            self.loading = False

    def _load(self):
        pref = str(self.cfg.get("engine", "auto")).lower()
        if not self.scan_tts():
            raise RuntimeError(f"tidak ada model TTS (Piper .onnx + .onnx.json) di {self.tts_dir}")
        why = ""
        if pref in ("auto", "onnx"):
            try:
                return self._load_onnx()
            except BaseException as e:
                if pref == "onnx":
                    raise
                why = f"{type(e).__name__}: {e}"
                log("Mesin ONNX tidak dipakai (" + why + ") -> coba Applio/torch")
                self.onnx, self.mode = None, None
        if not os.path.isfile(os.path.join(self.applio, "core.py")):
            raise RuntimeError("tidak ada mesin RVC yang bisa dipakai. ONNX: " + (why or "tidak dicoba")
                               + f" | Applio: core.py tidak ada di {self.applio}")
        self._load_torch()

    # ---- TTS dasar (Piper): bebas model/bahasa; pengguna taruh <nama>.onnx + <nama>.onnx.json di folder TTS ----
    def scan_tts(self):
        out = {}
        if os.path.isdir(self.tts_dir):
            for root, _, files in os.walk(self.tts_dir, followlinks=True):
                for f in sorted(files):
                    if f.lower().endswith(".onnx") and os.path.isfile(os.path.join(root, f + ".json")):
                        out.setdefault(f[:-5], os.path.join(root, f))
        if self.piper_model and os.path.isfile(self.piper_model) and os.path.isfile(self.piper_model + ".json"):
            out.setdefault(os.path.basename(self.piper_model)[:-5], self.piper_model)
        return out

    def tts_listing(self):
        res = []
        for n, p in sorted(self.scan_tts().items()):
            lang = ""
            try:
                with open(p + ".json", "r", encoding="utf-8") as f:
                    j = json.load(f)
                lang = (j.get("language") or {}).get("code") or (j.get("espeak") or {}).get("voice") or ""
            except (OSError, ValueError):
                pass
            res.append({"name": n, "lang": lang, "size_mb": round(os.path.getsize(p) / 1e6)})
        return res

    def tts_default(self):
        ms = self.scan_tts()
        for cand in (_read_settings().get("tts_model", ""), os.path.basename(self.piper_model or "")[:-5]):
            if cand and cand in ms:
                return cand
        return sorted(ms)[0] if ms else ""

    def _tts_fn(self, name):
        fn = self.tts_cache.get(name)
        if fn:
            return fn
        import io, wave
        from piper import PiperVoice, SynthesisConfig
        ms = self.scan_tts()
        if name not in ms:
            raise RuntimeError("model TTS tidak ada: " + str(name))
        pv = PiperVoice.load(ms[name], use_cuda=False)      # TTS di CPU
        rate = int(self.cfg.get("tts_rate", 0))
        scale = 1.0 / max(0.3, 1 + rate / 100.0)

        def tts_bytes(text):
            bio = io.BytesIO()
            with wave.open(bio, "wb") as wf:
                pv.synthesize_wav(text, wf, syn_config=SynthesisConfig(length_scale=scale))
            return bio.getvalue()

        while len(self.tts_cache) >= 3:                      # batasi memori: buang yang paling lama
            self.tts_cache.pop(next(iter(self.tts_cache)))
        self.tts_cache[name] = tts_bytes
        return tts_bytes

    def set_tts(self, name):
        if name not in self.scan_tts():
            raise ValueError("model TTS tidak ada: " + str(name))
        self._tts_fn(name)                                  # muat sekarang supaya error ketahuan di sini
        self.tts_name = name
        save_setting("tts_model", name)
        log("TTS dasar ->", name)

    def set_tts_dir(self, path):
        if path:
            path = os.path.normpath(path)
            if not os.path.isabs(path) or not os.path.isdir(path):
                raise ValueError("folder tidak ditemukan: " + str(path))
        self.tts_dir, self.tts_custom = (path, True) if path else (self.default_tts_dir, False)
        save_setting("tts_dir", path)
        self.tts_cache.clear()
        self.tts_name = self.tts_default()
        log("folder TTS ->", self.tts_dir)

    def _load_piper(self):
        self.tts_name = self.tts_default()
        if not self.tts_name:
            raise RuntimeError(f"tidak ada model TTS (Piper .onnx + .onnx.json) di {self.tts_dir}")
        self._tts_fn(self.tts_name)
        self.tts_bytes = lambda text: self._tts_fn(self.tts_name or self.tts_default())(text)

    def _load_onnx(self):
        c = self.cfg
        import rvc_onnx
        if not self._onnx_ready():
            raise RuntimeError(f"contentvec.onnx / swift.onnx tidak ada di {self.rvc_dir} (jalankan build/export_rvc_onnx.py embedder)")
        if not self._onnx_voices() and self._torch_voices():
            raise RuntimeError("model suara masih .pth, belum ada voice.onnx (jalankan build/export_rvc_onnx.py voice)")
        log("Memuat Piper + RVC (ONNX)...")
        self._load_piper()
        self.onnx = rvc_onnx.OnnxRVC(self.rvc_dir, provider=c.get("provider", "auto"),
                                     threads=int(c.get("threads", 0)), bucket=int(c.get("bucket", 50)))
        self.mode = "onnx"
        ov = self._onnx_voices()
        if ov:
            first = self.default_name()
            order = [first] + [n for n in sorted(ov) if n != first]
            order = order[:self.onnx.max_voices]          # hanya sebanyak yang muat di cache
            if c.get("warmup", True):
                self.phase = "warming"
                per = len(self.onnx.warm_shapes(float(c.get("warmup_max_sec", 8))))
                total = per * len(order)
                self.progress = (0, total)
                t0 = time.time()
                for i, nm in enumerate(order):
                    base = i * per
                    self.onnx.warmup(ov[nm][0], float(c.get("warmup_max_sec", 8)),
                                     progress=lambda d, _t, base=base: setattr(self, "progress", (base + d, total)))
                    self.warmed.add(ov[nm][0])
                self.warm_ms = (time.time() - t0) * 1000
                log(f"Pemanasan selesai: {total} langkah ({len(order)} suara x {per} bentuk) dalam {self.warm_ms / 1000:.1f} dtk")
            self._selftest()
            log(f"Suara siap (ONNX). Device: {self.onnx.devices()}")
        else:
            log("Suara siap, tapi BELUM ADA model suara di", self.voices_dir)
        self.ready = True

    def ensure_warm(self, name):
        """Panaskan satu suara bila belum (mis. suara baru diimpor, atau tergeser dari cache). Aman dipanggil berulang."""
        if self.mode != "onnx" or not self.onnx or not self.ready or not self.cfg.get("warmup", True):
            return 0.0
        _, (vdir, _i) = self.resolve(name)
        with self.warm_lock:
            if vdir in self.warmed and vdir in self.onnx.voices:
                return 0.0
            ms = self.onnx.warmup(vdir, float(self.cfg.get("warmup_max_sec", 8)))
            self.warmed.add(vdir)
            log(f"suara dipanaskan: {os.path.basename(vdir)} ({ms / 1000:.1f} dtk)")
            return ms

    def _selftest(self):
        """Uji jalur penuh (Piper -> RVC) dengan kalimat pendek lalu panjang, sebelum dinyatakan siap.
        Gagal dua kali = fase error dengan pesan yang jelas (bukan macet diam-diam saat obrolan pertama)."""
        if not self.scan_voices():
            return
        self.phase = "testing"
        short = self.cfg.get("selftest_short", "Halo, tes suara.")
        long_ = self.cfg.get("selftest_long", "Halo, ini pengujian suara otomatis sebelum aplikasi dipakai, supaya percakapan pertama tidak macet.")
        last = None
        for attempt in (1, 2):
            try:
                res = []
                for tx in (short, long_):
                    wav, t1, t2 = self.synth(tx)
                    if len(wav) < 2000:
                        raise RuntimeError("keluaran suara kosong")
                    if self.mode == "onnx":
                        import numpy as np, rvc_onnx
                        x, _sr = rvc_onnx.read_wav(wav)
                        if not np.isfinite(x).all():
                            raise RuntimeError("keluaran suara berisi NaN")
                    res.append({"chars": len(tx), "tts_ms": round(t1), "rvc_ms": round(t2)})
                self.selftest = res
                log("Uji otomatis lulus: " + " | ".join(f"{r['chars']} huruf: TTS {r['tts_ms']} ms, RVC {r['rvc_ms']} ms" for r in res))
                return
            except Exception as e:
                last = e
                log(f"Uji otomatis GAGAL (percobaan {attempt}/2): {type(e).__name__}: {e}")
        raise RuntimeError(f"uji otomatis suara gagal: {type(last).__name__}: {last}")

    def _load_torch(self):
        c = self.cfg
        if c.get("cpu"):
            os.environ["CUDA_VISIBLE_DEVICES"] = ""
        os.chdir(self.applio)               # Applio memakai path relatif; semua path kita sudah absolut
        sys.path.insert(0, self.applio)
        import torch  # noqa: F401  (dimuat lebih dulu supaya urutan DLL stabil)
        from rvc.infer.infer import VoiceConverter

        class WarmConverter(VoiceConverter):
            def cleanup_model(self):     # bawaan Applio membuang model tiap konversi
                pass

        log("Memuat Piper + RVC (torch/Applio)...")
        self.vc = WarmConverter()
        self._load_piper()
        data_tmp = os.environ.get("TEMP") or tempfile.gettempdir()
        for d in os.listdir(data_tmp):      # sisa sesi sebelumnya
            if d.startswith("voice_"):
                shutil.rmtree(os.path.join(data_tmp, d), ignore_errors=True)
        self.tmp = tempfile.mkdtemp(prefix="voice_", dir=data_tmp)
        self.mode = "torch"
        if self.scan_voices():
            self._selftest()
            log(f"Suara siap (torch). Device: {getattr(self.vc.config, 'device', '?')}")
        else:
            log("Suara siap, tapi BELUM ADA model RVC di", self.voices_dir)
        self.ready = True

    def synth(self, text, voice=None, pitch=None):
        c = self.cfg
        _, (vmodel, vindex) = self.resolve(voice)
        pitch = int(c.get("pitch", 0)) if pitch is None else pitch
        t0 = time.time()
        wav = self.tts_bytes(text)
        t_tts = (time.time() - t0) * 1000
        log(f"/speak TTS selesai {t_tts:.0f} ms, lanjut RVC")
        t1 = time.time()
        if self.mode == "onnx":
            import rvc_onnx
            x, sr = rvc_onnx.read_wav(wav)
            audio, osr = self.onnx.convert(rvc_onnx.resample(x, sr, 16000), vmodel, pitch=pitch,
                                           index_rate=float(c.get("index_rate", 0.5)),
                                           protect=float(c.get("protect", 0.33)))
            out = rvc_onnx.wav_bytes(audio, osr)
            return out, t_tts, (time.time() - t1) * 1000
        uid = uuid.uuid4().hex
        base, outp = (os.path.join(self.tmp, f"{uid}{s}") for s in ("_base.wav", "_rvc.wav"))
        try:
            with open(base, "wb") as f:
                f.write(wav)
            t1 = time.time()
            with self.lock:
                self.vc.convert_audio(
                    audio_input_path=base, audio_output_path=outp,
                    model_path=vmodel, index_path=vindex, pitch=pitch,
                    f0_method=c.get("f0_method", "rmvpe"),
                    index_rate=float(c.get("index_rate", 0.5)), protect=float(c.get("protect", 0.33)),
                    embedder_model="contentvec", export_format="WAV")
            t_rvc = (time.time() - t1) * 1000
            with open(outp, "rb") as f:
                return f.read(), t_tts, t_rvc
        finally:
            for p in (base, outp):
                try:
                    os.remove(p)
                except OSError:
                    pass

    def health(self):
        if self.mode == "onnx" and self.onnx:
            d = self.onnx.devices()
            dev = "onnx:" + str(d["embedder"]).replace("ExecutionProvider", "")
        else:
            dev = str(getattr(getattr(self.vc, "config", None), "device", "?"))
        return {"ok": self.ready, "model": self.default_name(), "tts": self.tts_name,
                "device": dev, "engine": self.mode, "rvc": True, "loading": self.loading, "error": self.error,
                "phase": self.phase, "progress": {"done": self.progress[0], "total": self.progress[1]},
                "warm_ms": round(self.warm_ms), "selftest": self.selftest}


# ============================================================ HTTP
SETTINGS = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "data", "settings.json")


def _read_settings():
    try:
        with open(SETTINGS, "r", encoding="utf-8") as f:
            return json.load(f)
    except (OSError, ValueError):
        return {}


def save_setting(key, value):
    d = _read_settings()
    if value:
        d[key] = value
    else:
        d.pop(key, None)
    try:
        os.makedirs(os.path.dirname(SETTINGS), exist_ok=True)
        with open(SETTINGS, "w", encoding="utf-8") as f:
            json.dump(d, f, ensure_ascii=False, indent=1)
    except OSError as e:
        raise ValueError("gagal menyimpan pengaturan: " + str(e))


def pick_folder(title, initial=""):
    """Dialog pilih folder (Windows: PowerShell; Linux: zenity/kdialog/tkinter). "" kalau dibatalkan."""
    try:
        return pu.pick_folder(title, initial)
    except ValueError as e:
        if str(e) == pu.NODIALOG:
            raise ValueError("tidak ada dialog pilih folder di sistem ini; ketik jalurnya manual di kotak isian")
        raise


# ============================================================ bahasa UI (folder lang\\*.json)
LANG_RE = re.compile(r"^[A-Za-z]{2,3}(?:[-_][A-Za-z0-9]{2,8})?$")
MAX_LANG_BYTES = 512 * 1024
DEFAULT_LANG = "en"
PREFS = {"lang": None, "theme": ("light", "dark")}   # kunci yang boleh disimpan lewat /app/pref


def lang_dir(root):
    return os.path.join(root, "lang")


def _read_lang(fp):
    """Baca satu berkas bahasa; None bila rusak / terlalu besar / bukan objek JSON."""
    try:
        if os.path.getsize(fp) > MAX_LANG_BYTES:
            return None
        with open(fp, "r", encoding="utf-8-sig") as f:
            j = json.load(f)
        return j if isinstance(j, dict) else None
    except (OSError, ValueError):
        return None


def scan_langs(root):
    """Pindai folder lang: setiap <kode>.json yang valid = satu bahasa. Berkas rusak dilewati (dicatat di log)."""
    out, d = [], lang_dir(root)
    try:
        names = sorted(os.listdir(d))
    except OSError:
        return out
    for fn in names:
        code, ext = os.path.splitext(fn)
        if ext.lower() != ".json" or not LANG_RE.match(code):
            continue
        j = _read_lang(os.path.join(d, fn))
        if j is None:
            log("lang: berkas dilewati (rusak/terlalu besar):", fn)
            continue
        meta = j.get("_meta") if isinstance(j.get("_meta"), dict) else {}
        out.append({"code": code, "name": str(meta.get("name") or code), "native": str(meta.get("native") or meta.get("name") or code),
                    "dir": "rtl" if meta.get("dir") == "rtl" else "ltr",
                    "keys": sum(1 for k, v in j.items() if k != "_meta" and isinstance(v, str))})
    out.sort(key=lambda x: (x["code"].lower() != DEFAULT_LANG, x["native"].lower()))   # English dulu, sisanya urut nama
    return out


def load_lang(root, code):
    if not LANG_RE.match(code or ""):
        return None
    return _read_lang(os.path.join(lang_dir(root), code + ".json"))


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.0"   # tutup koneksi tiap respons -> streaming SSE aman
    upstream = None                 # urlparse(llama-server)
    voice = None                    # Voice atau None
    llm = None                      # LlmManager
    importer = None                 # VoiceImporter atau None
    llm_warm = {"gen": -1, "state": ""}   # diisi oleh thread pemanasan LLM: wait | warming | done
    root = ""
    html_path = ""

    def log_message(self, fmt, *args):
        pass

    def _send(self, code, body, ctype, extra=None):
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        for k, v in (extra or {}).items():
            self.send_header(k, v)
        self.end_headers()
        try:
            self.wfile.write(body)
        except (ConnectionAbortedError, ConnectionResetError, BrokenPipeError):
            pass                         # klien (jendela Edge) menutup/menyambung ulang; bukan error

    def _json(self, code, obj):
        self._send(code, json.dumps(obj).encode(), "application/json")

    def _path(self):
        return self.path.split("?", 1)[0]

    def _same_origin(self):
        """Tolak POST dari halaman web lain (mis. tab browser lain yang menembak 127.0.0.1)."""
        o = self.headers.get("Origin")
        return not o or urlparse(o).netloc == self.headers.get("Host")

    # ---- proxy ke llama-server (streaming) ----
    def _proxy(self, body=None):
        u = self.upstream
        try:
            conn = http.client.HTTPConnection(u.hostname, u.port or 80, timeout=900)
            headers = {"Content-Type": self.headers.get("Content-Type", "application/json")}
            conn.request(self.command, self.path, body=body, headers=headers)
            resp = conn.getresponse()
        except Exception as e:
            return self._send(502, f"LLM belum siap / tidak bisa dihubungi di {u.geturl()}: {e}".encode(),
                              "text/plain; charset=utf-8")
        self.send_response(resp.status)
        for k, v in resp.getheaders():
            if k.lower() not in SKIP_HEADERS:
                self.send_header(k, v)
        self.end_headers()
        try:
            while True:
                chunk = resp.read1(4096)
                if not chunk:
                    break
                self.wfile.write(chunk)
                self.wfile.flush()
        except (BrokenPipeError, ConnectionResetError, ConnectionAbortedError):
            pass  # browser menekan Stop / pengawas macet membatalkan; menutup koneksi ke llama = tugasnya dibatalkan
        finally:
            conn.close()

    STATIC_TYPES = {".js": "text/javascript; charset=utf-8", ".json": "application/json; charset=utf-8",
                    ".vrm": "model/gltf-binary", ".zip": "application/zip", ".vrma": "model/gltf-binary", ".bvmd": "application/octet-stream", ".vmd": "application/octet-stream", ".mp3": "audio/mpeg", ".ogg": "audio/ogg", ".wav": "audio/wav", ".m4a": "audio/mp4", ".glb": "model/gltf-binary", ".txt": "text/plain; charset=utf-8",
                    ".svg": "image/svg+xml", ".png": "image/png", ".jpg": "image/jpeg", ".jpeg": "image/jpeg",
                    ".webp": "image/webp", ".gif": "image/gif", ".avif": "image/avif",
                    ".mp4": "video/mp4", ".webm": "video/webm"}

    def _serve_file(self, fp, ext):
        """Kirim berkas dialirkan per 1 MB, dengan dukungan Range (video <video loop> di Chromium butuh ini)."""
        size = os.path.getsize(fp)
        start, end, code = 0, size - 1, 200
        m = re.match(r"bytes=(\d*)-(\d*)$", (self.headers.get("Range") or "").strip())
        if m and (m.group(1) or m.group(2)):
            if m.group(1):
                start = int(m.group(1))
                if m.group(2):
                    end = min(end, int(m.group(2)))
            else:
                start = max(0, size - int(m.group(2)))
            if start > end or start >= size:
                self.send_response(416)
                self.send_header("Content-Range", f"bytes */{size}")
                self.send_header("Content-Length", "0")
                return self.end_headers()
            code = 206
        try:
            with open(fp, "rb") as f:
                self.send_response(code)
                self.send_header("Content-Type", self.STATIC_TYPES[ext])
                self.send_header("Accept-Ranges", "bytes")
                self.send_header("Content-Length", str(end - start + 1))
                if code == 206:
                    self.send_header("Content-Range", f"bytes {start}-{end}/{size}")
                self.send_header("Cache-Control", "no-cache")
                self.end_headers()
                f.seek(start)
                left = end - start + 1
                while left > 0:
                    chunk = f.read(min(1 << 20, left))
                    if not chunk:
                        break
                    self.wfile.write(chunk)
                    left -= len(chunk)
        except (ConnectionAbortedError, ConnectionResetError, BrokenPipeError):
            pass

    def _within(self, base, parts):
        """Path di bawah base saja (tanpa ../). Mengembalikan path nyata atau None."""
        base = os.path.realpath(base)
        fp = os.path.realpath(os.path.join(base, *parts))
        try:
            return fp if os.path.commonpath([base, fp]) == base else None
        except ValueError:                                   # Windows: beda drive
            return None

    def _static(self, p):
        """Berkas bawaan (app/web/vrm, vendor, bg): hanya folder itu, path dikunci agar tidak bisa keluar (../)."""
        fp = self._within(os.path.join(self.root, "app", "web"), unquote(p).split("/"))
        ext = os.path.splitext(fp)[1].lower() if fp else ""
        if not fp or ext not in self.STATIC_TYPES or not os.path.isfile(fp):
            return self.send_error(404)
        return self._serve_file(fp, ext)

    # ---------- avatar: model VRM + background (bawaan + milik pengguna di data/avatar) ----------
    def _av_dir(self, kind):
        return os.path.join(self.root, "data", "avatar", AV_KINDS[kind][0])

    def _av_list(self):
        web = os.path.join(self.root, "app", "web")
        def scan(kind, builtin_dir, builtin_url):
            exts = AV_KINDS[kind][1]
            items = []
            for builtin, d in ((True, os.path.join(web, builtin_dir)), (False, self._av_dir(kind))):
                try:
                    names = sorted(os.listdir(d), key=str.lower)
                except OSError:
                    continue
                for n in names:
                    ext = os.path.splitext(n)[1].lower()
                    fp = os.path.join(d, n)
                    if ext not in exts or not os.path.isfile(fp):
                        continue
                    url = f"/{builtin_url}/{quote(n)}" if builtin else f"/avatar/file/{AV_KINDS[kind][0]}/{quote(n)}"
                    items.append({"id": ("b:" if builtin else "u:") + n, "name": os.path.splitext(n)[0], "file": n,
                                  "url": url, "builtin": builtin, "type": "video" if ext in AV_VIDEO else "image",
                                  "size_mb": round(os.path.getsize(fp) / 1e6, 1)})
            return items
        return {"models": scan("model", "vrm", "vrm"), "backgrounds": scan("bg", "bg", "bg"),
                "animations": scan("anim", "anim", "anim")}

    def _av_name(self, kind, raw):
        n = re.sub(r"[^\w.() -]", "_", os.path.basename(unquote(raw).replace("\\", "/")), flags=re.U).strip().lstrip(".")[:120]
        if os.path.splitext(n)[1].lower() not in AV_KINDS[kind][1]:
            raise ValueError("jenis berkas tidak didukung: " + (os.path.splitext(n)[1] or "(tanpa ekstensi)"))
        return n

    def _av_upload(self):
        """POST /avatar/upload?kind=model|bg&filename=...  (isi berkas mentah; dialirkan ke disk, tidak ke RAM)."""
        if not self._same_origin():
            return self._send(403, b"origin ditolak", "text/plain")
        q = parse_qs(urlparse(self.path).query)
        kind = (q.get("kind") or [""])[0]
        n = int(self.headers.get("Content-Length", 0))
        try:
            if kind not in AV_KINDS:
                raise ValueError("kind tidak dikenal")
            name = self._av_name(kind, (q.get("filename") or [""])[0])
            if n <= 0 or n > MAX_AVATAR:
                raise ValueError(f"ukuran berkas tidak valid (maks {MAX_AVATAR // 1048576} MB)")
        except ValueError as e:
            return self._json(400, {"error": str(e)})
        d = self._av_dir(kind)
        os.makedirs(d, exist_ok=True)
        dest, tmp = os.path.join(d, name), os.path.join(d, name + ".part")
        left = n
        try:
            with open(tmp, "wb") as f:
                while left > 0:
                    chunk = self.rfile.read(min(1 << 20, left))
                    if not chunk:
                        break
                    f.write(chunk)
                    left -= len(chunk)
            if left:
                raise ValueError("unggahan terputus")
            os.replace(tmp, dest)
        except (OSError, ValueError) as e:
            try:
                os.remove(tmp)
            except OSError:
                pass
            return self._json(500, {"error": str(e)})
        return self._json(200, {"ok": True, "id": "u:" + name, "name": name})

    def do_GET(self):
        p = self._path()
        if p in ("/", "/index.html"):
            with open(self.html_path, "rb") as f:
                return self._send(200, f.read(), "text/html; charset=utf-8")
        if p.startswith(("/vrm/", "/vendor/", "/bg/")):
            return self._static(p)
        if p == "/avatar/list":
            return self._json(200, self._av_list())
        if p.startswith("/avatar/file/"):
            parts = unquote(p[len("/avatar/file/"):]).split("/")
            kind = {v[0]: k for k, v in AV_KINDS.items()}.get(parts[0]) if len(parts) == 2 else None
            fp = self._within(self._av_dir(kind), parts[1:]) if kind else None
            ext = os.path.splitext(fp)[1].lower() if fp else ""
            if not fp or ext not in AV_KINDS[kind][1] or not os.path.isfile(fp):
                return self.send_error(404)
            return self._serve_file(fp, ext)
        if p == "/lang":
            st = _read_settings()
            return self._json(200, {"languages": scan_langs(self.root), "current": st.get("lang") or DEFAULT_LANG,
                                    "default": DEFAULT_LANG, "theme": st.get("theme") or ""})
        if p.startswith("/lang/"):
            j = load_lang(self.root, p[6:])
            if j is None:
                return self._json(404, {"error": "language not found"})
            return self._send(200, json.dumps(j, ensure_ascii=False).encode("utf-8"), "application/json; charset=utf-8",
                              {"Cache-Control": "no-store"})
        if p == "/voice/health":
            v = self.voice
            if v is None:
                return self._json(503, {"ok": False, "phase": "off", "error": "suara dimatikan"})
            h = v.health()
            return self._json(200 if h["ok"] else 503, h)
        if p == "/voices":
            v = self.voice
            if v is None:
                return self._json(200, {"voices": [], "current": "", "pitch": 0})
            vs = v.scan_voices()
            return self._json(200, {"dir": v.voices_dir, "custom": v.voices_custom,
                                    "voices": [{"name": n, "index": bool(i)} for n, (_, i) in sorted(vs.items())],
                                    "current": v.default_name(), "pitch": int(v.cfg.get("pitch", 0)),
                                    "pending": v.pending()})
        if p == "/tts":
            v = self.voice
            if v is None:
                return self._json(200, {"models": [], "current": "", "dir": "", "custom": False})
            return self._json(200, {"models": v.tts_listing(), "current": v.tts_name or v.tts_default(),
                                    "dir": v.tts_dir, "custom": v.tts_custom})
        if p == "/voice/import":
            if self.importer is None:
                return self._json(200, {"tool": False, "running": False, "results": {}, "pending": [], "queue": []})
            return self._json(200, self.importer.status())
        if p == "/llm":
            m = self.llm
            return self._json(200, {**m.status(), "warm": self.llm_warm.get("state", ""), "models": m.listing(), "dir": m.dir, "custom": m.custom})
        if p.startswith("/v1/") or p in PROXY_EXACT:
            return self._proxy()
        self.send_error(404)

    def do_POST(self):
        p = self._path()
        if p == "/avatar/upload":
            return self._av_upload()
        n = int(self.headers.get("Content-Length", 0))
        if n > MAX_UPLOAD:
            return self._send(413, b"berkas terlalu besar", "text/plain")
        body = self.rfile.read(n) if n else b""
        if p == "/app/folder":
            if not self._same_origin():
                return self._send(403, b"origin ditolak", "text/plain")
            try:
                req = json.loads(body or b"{}")
                what = req.get("what")
                if what not in ("llm", "voices", "tts"):
                    return self._json(400, {"error": "tujuan tidak dikenal"})
                v = self.voice
                if what in ("voices", "tts") and v is None:
                    return self._json(503, {"error": "suara dimatikan"})
                if req.get("reset"):
                    path = ""
                else:
                    path = str(req.get("path") or "") or pick_folder(
                        {"llm": "Pilih folder model LLM (berisi .gguf)", "voices": "Pilih folder model suara (voice.onnx / .pth)",
                         "tts": "Pilih folder TTS dasar (Piper: .onnx + .onnx.json)"}[what],
                        {"llm": lambda: self.llm.dir, "voices": lambda: v.voices_dir, "tts": lambda: v.tts_dir}[what]())
                    if not path:
                        return self._json(200, {"ok": True, "cancelled": True})
                if what == "llm":
                    self.llm.set_dir(path)
                elif what == "tts":
                    v.set_tts_dir(path)
                else:
                    v.set_dir(path, save_setting)
                return self._json(200, {"ok": True, "path": path or "(bawaan)"})
            except ValueError as e:
                return self._json(400, {"error": str(e)})
        if p == "/avatar/delete":
            if not self._same_origin():
                return self._send(403, b"origin ditolak", "text/plain")
            try:
                req = json.loads(body or b"{}")
                kind = req.get("kind")
                if kind not in AV_KINDS:
                    return self._json(400, {"error": "kind tidak dikenal"})
                fp = self._within(self._av_dir(kind), [self._av_name(kind, str(req.get("name") or ""))])
                if not fp or not os.path.isfile(fp):
                    return self._json(404, {"error": "berkas tidak ada"})
                os.remove(fp)                                # hanya berkas milik pengguna (data/avatar); yang bawaan tidak terjangkau
                return self._json(200, {"ok": True})
            except ValueError as e:
                return self._json(400, {"error": str(e)})
        if p == "/app/pref":
            if not self._same_origin():
                return self._send(403, b"origin ditolak", "text/plain")
            try:
                req = json.loads(body or b"{}")
                key, val = req.get("key"), str(req.get("value") or "")
                if key not in PREFS:
                    return self._json(400, {"error": "unknown preference"})
                if key == "lang" and not any(l["code"] == val for l in scan_langs(self.root)):
                    return self._json(400, {"error": "unknown language"})
                if key == "theme" and val not in PREFS["theme"]:
                    return self._json(400, {"error": "unknown theme"})
                save_setting(key, val)
                return self._json(200, {"ok": True})
            except ValueError as e:
                return self._json(400, {"error": str(e)})
        if p == "/llm/ctx":
            if not self._same_origin():
                return self._send(403, b"origin ditolak", "text/plain")
            try:
                self.llm.set_ctx(json.loads(body or b"{}").get("ctx", 0))
                return self._json(200, self.llm.status())
            except (ValueError, TypeError) as e:
                return self._json(400, {"error": str(e)})
        if p == "/llm/restart":
            if not self._same_origin():
                return self._send(403, b"origin ditolak", "text/plain")
            self.llm.restart()
            return self._json(200, {"ok": True})
        if p in ("/llm/select", "/app/open", "/tts/select"):
            if not self._same_origin():
                return self._send(403, b"origin ditolak", "text/plain")
            try:
                req = json.loads(body or b"{}")
                if p == "/tts/select":
                    if self.voice is None:
                        return self._json(503, {"error": "suara dimatikan"})
                    self.voice.set_tts(str(req.get("name", "")))
                    return self._json(200, {"ok": True, "current": self.voice.tts_name})
                if p == "/llm/select":
                    self.llm.select(str(req.get("name", "")))
                    return self._json(200, self.llm.status())
                folder = {"llm": self.llm.dir, "voices": getattr(self.voice, "voices_dir", ""),
                          "tts": getattr(self.voice, "tts_dir", ""), "lang": lang_dir(self.root)}.get(req.get("what"))
                if not folder:
                    return self._json(400, {"error": "tujuan tidak dikenal"})
                os.makedirs(folder, exist_ok=True)
                pu.open_folder(folder)
                return self._json(200, {"ok": True, "path": folder})
            except ValueError as e:
                return self._json(400, {"error": str(e)})
        if p in ("/voice/import", "/voice/upload"):
            if not self._same_origin():
                return self._send(403, b"origin ditolak", "text/plain")
            if self.importer is None:
                return self._json(503, {"error": "suara dimatikan"})
            try:
                if p == "/voice/upload":
                    return self._upload(body)
                req = json.loads(body or b"{}")
                new = self.importer.submit(req.get("names") or None)
                return self._json(200, {"queued": new, **self.importer.status()})
            except RuntimeError as e:
                return self._json(409, {"error": str(e)})
            except ValueError as e:
                return self._json(400, {"error": str(e)})
        if p == "/voice/warm":
            if not self._same_origin():
                return self._send(403, b"origin ditolak", "text/plain")
            v = self.voice
            if v is None or not v.ready:
                return self._json(503, {"error": "suara belum siap"})
            try:
                req = json.loads(body or b"{}")
                return self._json(200, {"ok": True, "ms": round(v.ensure_warm(req.get("voice") or None))})
            except Exception as e:
                log("ERROR /voice/warm:", repr(e))
                return self._json(500, {"error": str(e)})
        if p == "/speak":
            return self._speak(body)
        if p.startswith("/v1/"):
            return self._proxy(body)
        self.send_error(404)

    def _upload(self, body):
        """Simpan .pth / .index ke models/voices (nama berkas disaring: tanpa path, hanya ekstensi yang diizinkan)."""
        q = parse_qs(urlparse(self.path).query)
        fn = os.path.basename((q.get("filename") or [""])[0].replace("\\", "/"))
        ext = os.path.splitext(fn)[1].lower()
        if not fn or ext not in (".pth", ".index"):
            return self._json(400, {"error": "hanya berkas .pth atau .index"})
        if not body:
            return self._json(400, {"error": "berkas kosong"})
        d = self.voice.voices_dir
        os.makedirs(d, exist_ok=True)
        dst = os.path.join(d, fn)
        tmp = dst + ".part"
        with open(tmp, "wb") as f:
            f.write(body)
        os.replace(tmp, dst)
        return self._json(200, {"saved": fn, "mb": round(len(body) / 1e6, 1)})

    def _speak(self, body):
        v = self.voice
        if v is None or not v.ready:
            msg = (v.error if v and v.error else "suara belum siap (masih memuat)") if v else "suara dimatikan"
            return self._send(503, msg.encode("utf-8", "replace"), "text/plain; charset=utf-8")
        try:
            req = json.loads(body or b"{}")
            text = (req.get("text") or "").strip()[:600]
            if not text:
                return self._send(400, b"teks kosong", "text/plain")
            pitch = req.get("pitch")
            pitch = int(pitch) if isinstance(pitch, (int, float)) or (isinstance(pitch, str) and pitch.lstrip("-").isdigit()) else None
            log(f"/speak mulai: {len(text)} huruf")
            wav, t_tts, t_rvc = v.synth(text, req.get("voice"), pitch)
            log(f"/speak selesai: TTS {t_tts:.0f} ms, RVC {t_rvc:.0f} ms")
            self._send(200, wav, "audio/wav", {"X-Tts-Ms": f"{t_tts:.0f}", "X-Rvc-Ms": f"{t_rvc:.0f}",
                                               "Access-Control-Expose-Headers": "X-Tts-Ms, X-Rvc-Ms"})
        except (BrokenPipeError, ConnectionResetError):
            pass
        except Exception as e:
            log("ERROR /speak:", repr(e))
            try:
                self._send(500, str(e).encode("utf-8", "replace"), "text/plain; charset=utf-8")
            except Exception:
                pass


def _tiny_wav_b64(sec=1.0, sr=16000):
    import base64, io, math, struct, wave
    n = int(sec * sr)
    pcm = b"".join(struct.pack("<h", int(1200 * math.sin(2 * math.pi * 180 * i / sr) * (0.5 + 0.5 * math.sin(2 * math.pi * 3 * i / sr)))) for i in range(n))
    bio = io.BytesIO()
    with wave.open(bio, "wb") as w:
        w.setnchannels(1); w.setsampwidth(2); w.setframerate(sr); w.writeframes(pcm)
    return base64.b64encode(bio.getvalue()).decode()


def _llm_post(port, body, timeout):
    conn = http.client.HTTPConnection("127.0.0.1", port, timeout=timeout)
    try:
        conn.request("POST", "/v1/chat/completions", body=json.dumps(body), headers={"Content-Type": "application/json"})
        r = conn.getresponse()
        data = r.read()
        return r.status, data
    finally:
        conn.close()


def llm_warm_loop(llm, voice, port, state):
    """Setelah LLM siap (dan suara selesai dipanaskan, supaya GPU tidak rebutan), kirim permintaan kecil agar
    permintaan pertama pengguna tidak kena inisialisasi dingin (kernel, cache). Gagal/timeout TIDAK memblokir: state tetap jadi done."""
    while True:
        time.sleep(0.5)
        try:
            st, g = llm.state, llm.gen
            if st != "ready":
                state["state"], state["gen"] = "", -1
                continue
            if state["gen"] != g:
                state["gen"], state["state"] = g, "wait"
            if state["state"] != "wait":
                continue
            if voice is not None and not (voice.ready or voice.error):
                continue                                      # tunggu pemanasan suara selesai dulu
            state["state"] = "warming"
            t0 = time.time()
            base = {"model": "local", "stream": False, "max_tokens": 4, "temperature": 0,
                    "chat_template_kwargs": {"enable_thinking": False}, "thinking_budget_tokens": 0}
            note = []
            try:
                code, _ = _llm_post(port, {**base, "messages": [{"role": "user", "content": "Halo"}]}, 90)
                note.append(f"teks HTTP {code}")
                audio = False
                try:                                          # jalur audio (mmproj) juga dipanaskan bila ada
                    c = http.client.HTTPConnection("127.0.0.1", port, timeout=5)
                    try:
                        c.request("GET", "/props")
                        audio = bool((json.loads(c.getresponse().read()).get("modalities") or {}).get("audio"))
                    finally:
                        c.close()
                except Exception:
                    pass
                if audio:
                    code, _ = _llm_post(port, {**base, "messages": [{"role": "user", "content": [
                        {"type": "input_audio", "input_audio": {"data": _tiny_wav_b64(), "format": "wav"}},
                        {"type": "text", "text": "Halo"}]}]}, 90)
                    note.append(f"audio HTTP {code}")
            except Exception as e:
                note.append(f"gagal: {type(e).__name__}: {e}")
            log(f"Pemanasan LLM selesai ({time.time() - t0:.1f} dtk): " + ", ".join(note))
            if llm.gen == g:
                state["state"] = "done"
        except Exception as e:
            log("pemanasan LLM error:", repr(e))
            state["state"] = "done"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--config", required=True)
    ap.add_argument("--root", required=True)
    ap.add_argument("--port", type=int, required=True)
    ap.add_argument("--llm-port", type=int, required=True)
    ap.add_argument("--no-voice", action="store_true")
    a = ap.parse_args()
    pu.die_with_parent()                       # Linux: ikut berhenti kalau launcher mati mendadak
    if not pu.IS_WIN:                          # SIGTERM -> keluar normal supaya finally (matikan llama-server) jalan
        import signal
        signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))

    with open(a.config, "r", encoding="utf-8-sig") as f:
        cfg = json.load(f)
    html = os.path.join(a.root, "app", "web", "realtime_input.html")
    if not os.path.isfile(html):
        sys.exit(f"UI tidak ditemukan: {html}")

    Handler.html_path = html
    Handler.root = a.root
    Handler.upstream = urlparse(f"http://127.0.0.1:{a.llm_port}")
    Handler.llm = LlmManager(cfg.get("llm", {}), a.root, a.llm_port, os.path.join(a.root, "data"))
    Handler.llm.start()
    if not a.no_voice:
        Handler.voice = Voice(cfg.get("voice", {}), a.root)
        vd = _read_settings().get("voices_dir", "")
        if vd and os.path.isdir(vd):
            Handler.voice.voices_dir, Handler.voice.voices_custom = vd, True
        td = _read_settings().get("tts_dir", "")
        if td and os.path.isdir(td):
            Handler.voice.tts_dir, Handler.voice.tts_custom = td, True
        Handler.voice.start()
        Handler.importer = VoiceImporter(a.root, Handler.voice)

    threading.Thread(target=llm_warm_loop, args=(Handler.llm, Handler.voice, a.llm_port, Handler.llm_warm), daemon=True).start()
    log(f"UI http://127.0.0.1:{a.port}  |  LLM :{a.llm_port}  |  suara {'mati' if a.no_voice else 'dimuat di latar'}")
    try:
        ThreadingHTTPServer(("127.0.0.1", a.port), Handler).serve_forever()
    finally:
        Handler.llm.shutdown()


if __name__ == "__main__":
    main()

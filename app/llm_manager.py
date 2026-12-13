#!/usr/bin/env python3
"""
llm_manager.py - mengelola llama-server: daftar model, ganti model dari UI, auto-fit VRAM.

Susunan folder model (dipindai ulang tiap dipanggil, jadi model baru langsung muncul):
  models/llm/<nama>/model.gguf        (atau .gguf apa saja yang namanya tidak mengandung "mmproj")
  models/llm/<nama>/mmproj.gguf       (opsional; tanpa ini = tanpa input audio/gambar)
  models/llm/<nama>/model.json        (opsional: {"ctx":8192, "think_budget":256, "no_think":false, "kv_quant":"q8_0"})
Berkas .gguf lepas langsung di models/llm/ (susunan lama) tetap dikenali.

Pilihan terakhir disimpan di data/settings.json. -ngl TIDAK dipatok: llama-server memakai auto-fit VRAM
(kalau build llama.cpp-nya mendukung), jadi model besar tidak membuat VRAM penuh lalu crash.
Hanya library bawaan Python.
"""
import json, os, re, subprocess, threading, time, urllib.request
import platform_util as pu


def _log(*a):
    print(time.strftime("%H:%M:%S"), "[llm]", *a, flush=True)


def _is_mmproj(fn):
    return "mmproj" in fn.lower()


def _ggufs(folder):
    try:
        names = os.listdir(folder)
    except OSError:
        return [], []
    ok = [n for n in names if n.lower().endswith(".gguf") and os.path.isfile(os.path.join(folder, n))
          and os.path.getsize(os.path.join(folder, n)) > 1_000_000]
    return sorted(n for n in ok if not _is_mmproj(n)), sorted(n for n in ok if _is_mmproj(n))


def _pick_model(folder, files):
    if not files:
        return ""
    for pref in ("model.gguf",):
        if pref in files:
            return os.path.join(folder, pref)
    shard = next((f for f in files if re.search(r"-0*1-of-\d+\.gguf$", f, re.I)), None)
    if shard:                                   # GGUF terbelah: llama.cpp cukup diberi bagian pertama
        return os.path.join(folder, shard)
    return os.path.join(folder, max(files, key=lambda f: os.path.getsize(os.path.join(folder, f))))


def _read_json(p):
    try:
        with open(p, "r", encoding="utf-8-sig") as f:
            d = json.load(f)
        return d if isinstance(d, dict) else {}
    except (OSError, ValueError):
        return {}


class LlmManager:
    def __init__(self, cfg_llm, root, port, data_dir):
        self.c = cfg_llm or {}
        self.root, self.port = root, int(port)
        self.exe = pu.llama_exe(root)
        self.data = data_dir
        self.logs = os.path.join(data_dir, "logs")
        self.log_path = os.path.join(self.logs, "llama.log")
        self.settings_path = os.path.join(data_dir, "settings.json")
        self.default_dir = self._p(self.c.get("models_dir", "models/llm"))
        user_dir = _read_json(self.settings_path).get("models_dir", "")     # pilihan pengguna (tombol Pilih folder) menang atas config.json
        self.custom = bool(user_dir) and os.path.isdir(user_dir)
        self.dir = user_dir if self.custom else self.default_dir
        os.makedirs(self.logs, exist_ok=True)
        self.lock = threading.RLock()
        self.proc = None
        self.current = ""
        self.state = "idle"             # idle | loading | ready | error | none
        self.error = ""
        self.t_start = 0.0
        self.gen = 0                    # nomor generasi: pengawas lama berhenti kalau model sudah diganti lagi
        threading.Thread(target=self._guard, daemon=True).start()
        self._fit = None

    def _p(self, p):
        return p if os.path.isabs(p) else os.path.normpath(os.path.join(self.root, p))

    # ------------------------------------------------------------ daftar model
    def scan(self):
        out = {}
        if not os.path.isdir(self.dir):
            return out
        for d in sorted(os.listdir(self.dir)):
            full = os.path.join(self.dir, d)
            if os.path.isdir(full):
                models, mms = _ggufs(full)
                m = _pick_model(full, models)
                if m:
                    mm = os.path.join(full, "mmproj.gguf") if "mmproj.gguf" in mms else (os.path.join(full, mms[0]) if mms else "")
                    out[d] = {"model": m, "mmproj": mm, "meta": _read_json(os.path.join(full, "model.json"))}
        models, mms = _ggufs(self.dir)                       # susunan lama: .gguf lepas
        for f in models:
            stem = os.path.splitext(f)[0]
            name = stem if stem not in out else stem + " (lepas)"
            mm = next((x for x in mms if stem.lower() in x.lower()), "")
            if not mm and len(mms) == 1 and len(models) == 1:
                mm = mms[0]
            out[name] = {"model": os.path.join(self.dir, f), "mmproj": os.path.join(self.dir, mm) if mm else "", "meta": {}}
        return out

    def listing(self):
        res = []
        for n, e in sorted(self.scan().items()):
            try:
                size = os.path.getsize(e["model"]) + (os.path.getsize(e["mmproj"]) if e["mmproj"] else 0)
            except OSError:
                size = 0
            res.append({"name": n, "size_mb": round(size / 1e6), "audio": bool(e["mmproj"]),
                        "title": e["meta"].get("title", "")})
        return res

    # ------------------------------------------------------------ pilihan tersimpan
    def _saved(self):
        return _read_json(self.settings_path).get("llm_model", "")

    def _save(self, name):
        self._save_key("llm_model", name)

    def _save_key(self, key, val):
        d = _read_json(self.settings_path)
        if val in (None, "", 0):
            d.pop(key, None)
        else:
            d[key] = val
        tmp = self.settings_path + ".tmp"
        try:
            with open(tmp, "w", encoding="utf-8") as f:
                json.dump(d, f, ensure_ascii=False, indent=1)
            os.replace(tmp, self.settings_path)
        except OSError as e:
            _log("gagal menyimpan settings.json:", e)

    def default_name(self):
        ms = self.scan()
        if not ms:
            return ""
        for cand in (self._saved(), self.c.get("default_model", "")):
            if cand in ms:
                return cand
        legacy = self.c.get("model", "")                      # config lama: path file langsung
        if legacy:
            lp = os.path.normcase(self._p(legacy))
            for n, e in ms.items():
                if os.path.normcase(e["model"]) == lp:
                    return n
        return sorted(ms)[0]

    # ------------------------------------------------------------ argumen llama-server
    def _supports_fit(self):
        if self._fit is None:
            try:
                r = subprocess.run([self.exe, "--help"], capture_output=True, text=True, timeout=30,
                                   cwd=os.path.dirname(self.exe), env=self._env(), **pu.popen_kwargs())
                self._fit = "--fit" in (r.stdout + r.stderr)
            except Exception as e:
                _log("tidak bisa mengecek --help:", e)
                self._fit = False
            if not self._fit:
                _log("PERINGATAN: llama-server ini tidak punya auto-fit VRAM; memakai -ngl 99 (atur ngl_override di config.json bila VRAM kecil)")
        return self._fit

    def args(self, entry):
        c = {**self.c, **{k: v for k, v in entry["meta"].items() if k in
                          ("ctx", "think_budget", "no_think", "kv_quant", "parallel", "extra_args")}}
        c["ctx"] = self.user_ctx() or c.get("ctx", 16384)      # pilihan pengguna di UI (Setelan) menang atas model.json / config.json
        a = [self.exe, "-m", entry["model"], "--host", "127.0.0.1", "--port", str(self.port),
             "-c", str(c.get("ctx", 16384)), "-np", str(c.get("parallel", 1)), "--jinja"]
        ov = int(self.c.get("ngl_override", 0) or 0)
        if self.c.get("cpu_only"):
            a += ["-ngl", "0"]                                # tanpa GPU: semua layer di CPU
            if int(self.c.get("threads", 0) or 0) > 0:
                a += ["-t", str(int(self.c["threads"]))]
        elif ov > 0:
            a += ["-ngl", str(ov)]                            # patokan manual hanya kalau diminta
        elif not self._supports_fit():
            a += ["-ngl", "99"]
        if entry["mmproj"]:
            a += ["--mmproj", entry["mmproj"]]
        if c.get("lora"):
            a += ["--lora", self._p(c["lora"])]
        if c.get("kv_quant"):
            a += ["-fa", "on", "-ctk", c["kv_quant"], "-ctv", c["kv_quant"]]
        budget = 0 if c.get("no_think") else int(c.get("think_budget", -1))
        if budget >= 0:
            a += ["--reasoning-budget", str(budget)]
        if c.get("no_think"):
            a += ["--chat-template-kwargs", '{"enable_thinking":false}']
        return a + list(c.get("extra_args", []))

    # ------------------------------------------------------------ proses
    def _env(self):
        """Linux: .so di folder llama-server dimuat dari situ (LD_LIBRARY_PATH)."""
        env = os.environ.copy()
        if not pu.IS_WIN:
            d = os.path.dirname(self.exe)
            env["LD_LIBRARY_PATH"] = d + (os.pathsep + env["LD_LIBRARY_PATH"] if env.get("LD_LIBRARY_PATH") else "")
        return env

    def _kill(self):
        p, self.proc = self.proc, None
        pu.kill_tree(p, 15)

    def _tail_error(self, n=40):
        try:
            with open(self.log_path, "r", encoding="utf-8", errors="replace") as f:
                lines = f.readlines()[-n:]
        except OSError:
            return ""
        hits = [l.strip() for l in lines if re.search(r"error|failed|unknown model architecture|out of memory|cannot|not found", l, re.I)]
        return " | ".join((hits or [l.strip() for l in lines if l.strip()])[-3:])[:400]

    def start(self, name=None):
        """Mulai (atau ganti) model. Kembali segera; pemuatan berjalan di latar."""
        with self.lock:
            ms = self.scan()
            if not ms:
                self._kill()
                self.current, self.state, self.error = "", "none", ""
                self.gen += 1
                return False
            name = name if name in ms else self.default_name()
            self.gen += 1
            gen = self.gen
            self._kill()
            self.current, self.state, self.error, self.t_start = name, "loading", "", time.time()
            if not os.path.isfile(self.exe):
                self.state, self.error = "error", f"{os.path.basename(self.exe)} tidak ditemukan: {self.exe}"
                return False
            try:
                args = self.args(ms[name])
                _log("memuat", name, "->", " ".join(os.path.basename(x) if os.path.isabs(x) else x for x in args[1:]))
                lf = open(self.log_path, "w", encoding="utf-8", errors="replace")
                self.proc = subprocess.Popen(args, cwd=os.path.dirname(self.exe), stdout=lf, stderr=subprocess.STDOUT,
                                             stdin=subprocess.DEVNULL, env=self._env(), **pu.popen_kwargs())
            except Exception as e:
                self.state, self.error = "error", f"{type(e).__name__}: {e}"
                return False
            proc = self.proc
        threading.Thread(target=self._watch, args=(gen, proc), daemon=True).start()
        return True

    def set_dir(self, path):
        """Ganti folder model (path kosong = kembali ke bawaan config.json). Disimpan di data/settings.json."""
        if path:
            path = os.path.normpath(path)
            if not os.path.isabs(path) or not os.path.isdir(path):
                raise ValueError("folder tidak ditemukan: " + str(path))
        d = _read_json(self.settings_path)
        if path:
            d["models_dir"] = path
        else:
            d.pop("models_dir", None)
        try:
            os.makedirs(self.data, exist_ok=True)
            with open(self.settings_path, "w", encoding="utf-8") as f:
                json.dump(d, f, ensure_ascii=False, indent=1)
        except OSError as e:
            raise ValueError("gagal menyimpan pengaturan: " + str(e))
        self.dir, self.custom = (path, True) if path else (self.default_dir, False)
        _log("folder model ->", self.dir)
        threading.Thread(target=self.start, daemon=True).start()

    def user_ctx(self):
        try:
            return int(_read_json(self.settings_path).get("ctx", 0) or 0)
        except (TypeError, ValueError):
            return 0

    def set_ctx(self, n):
        """Ukuran konteks dari UI (0 = kembali ke config.json). Disimpan di data/settings.json, model dimuat ulang."""
        n = int(n or 0)
        if n and not 1024 <= n <= 1048576:
            raise ValueError("ctx harus 1024..1048576")
        self._save_key("ctx", n)
        _log("ctx ->", n or "bawaan")
        self.restart()

    def restart(self):
        """Mulai ulang model yang sedang aktif (dipakai pengawas macet di UI)."""
        _log("restart diminta")
        threading.Thread(target=self.start, args=(self.current or None,), daemon=True).start()

    def _guard(self):
        """Kalau llama-server mati sendiri setelah siap (crash/OOM), nyalakan lagi otomatis (maks 3x per 10 menit)."""
        hist = []
        while True:
            time.sleep(3)
            with self.lock:
                p, st, gen = self.proc, self.state, self.gen
            if st != "ready" or p is None or p.poll() is None:
                continue
            now = time.time()
            hist = [t for t in hist if now - t < 600]
            if len(hist) >= 3:
                with self.lock:
                    if gen == self.gen:
                        self.state, self.error = "error", f"llama-server berhenti berulang kali. {self._tail_error()}"
                continue
            hist.append(now)
            _log(f"llama-server berhenti (kode {p.returncode}); menyalakan ulang otomatis")
            self.start(self.current or None)

    def select(self, name):
        if name not in self.scan():
            raise ValueError("model tidak ada: " + str(name))
        with self.lock:
            if name == self.current and self.state in ("loading", "ready"):
                return
        self._save(name)
        threading.Thread(target=self.start, args=(name,), daemon=True).start()

    def _watch(self, gen, proc):
        url = f"http://127.0.0.1:{self.port}/health"
        while True:
            time.sleep(0.5)
            if gen != self.gen:
                return
            rc = proc.poll()
            if rc is not None:
                with self.lock:
                    if gen == self.gen:
                        self.state = "error"
                        self.error = f"llama-server berhenti (kode {rc}). {self._tail_error()}"
                        _log(self.error)
                return
            try:
                with urllib.request.urlopen(url, timeout=2) as r:
                    if r.status == 200:
                        with self.lock:
                            if gen == self.gen:
                                self.state = "ready"
                                _log(f"siap: {self.current} ({time.time() - self.t_start:.0f} dtk)")
                        return
            except Exception:
                pass

    def status(self):
        with self.lock:
            return {"state": self.state, "current": self.current, "error": self.error,
                    "ctx": self.user_ctx() or int(self.c.get("ctx", 16384)), "ctx_user": bool(self.user_ctx()),
                    "elapsed": round(time.time() - self.t_start) if self.state == "loading" else 0}

    def shutdown(self):
        with self.lock:
            self.gen += 1
            self._kill()

#!/usr/bin/env python3
"""
voice_import.py - impor model suara RVC (.pth + .index) dari UI, tanpa torch di aplikasi utama.

Konversi dijalankan oleh ALAT TERPISAH di folder tools\\ (Python + torch CPU + Applio, dirakit build\\make_tools.ps1):
  tools\\python\\python.exe tools\\export_rvc_onnx.py voice --applio tools\\applio --pth X.pth --index X.index --out models\\voices\\X
Hasil: models\\voices\\<nama>\\{voice.onnx, meta.json, index.npy}. Daftar suara di UI discan ulang tiap dipanggil,
jadi suara baru langsung muncul. Antrean berjalan satu per satu di thread latar.
Hanya library bawaan Python.
"""
import json, os, re, shutil, subprocess, threading, time

import platform_util as pu


def _log(*a):
    print(time.strftime("%H:%M:%S"), "[impor]", *a, flush=True)


def friendly_error(text):
    """Ubah keluaran alat menjadi pesan singkat yang bisa dimengerti pengguna."""
    t = text or ""
    for line in reversed(t.splitlines()):
        if line.startswith("Ditolak:"):
            return line.strip()
    if re.search(r"weights_only|Unpickl|pickle", t, re.I):
        return ("File .pth ditolak: formatnya bukan model RVC biasa atau berisi objek yang tidak aman "
                "(dibuka dalam mode aman). Jangan dipakai kalau sumbernya tidak dipercaya.")
    if "emb_g.weight" in t or "KeyError: 'weight'" in t or "KeyError: 'config'" in t:
        return "File ini bukan model suara RVC (struktur .pth tidak dikenal). Mungkin file training/checkpoint, bukan model akhir."
    m = re.search(r"ModuleNotFoundError: No module named '([^']+)'", t)
    if m:
        return f"Alat impor kurang modul '{m.group(1)}'. Jalankan ulang build (build.ps1 -Force / build.sh --force)."
    lines = [l.strip() for l in t.splitlines() if l.strip()]
    return (lines[-1] if lines else "gagal tanpa pesan")[:300]


class VoiceImporter:
    def __init__(self, root, voice):
        self.root, self.voice = root, voice            # voice: objek Voice (server.py)
        self.tools = os.path.join(root, "tools")
        self.py = pu.python_exe(os.path.join(self.tools, "python"))
        self.script = os.path.join(self.tools, "export_rvc_onnx.py")
        self.applio = os.path.join(self.tools, "applio")
        self.logs = os.path.join(root, "data", "logs")
        os.makedirs(self.logs, exist_ok=True)
        self.lock = threading.Lock()
        self.queue, self.current, self.t0 = [], "", 0.0
        self.results = {}                                # nama -> {"ok":bool,"msg":str,"version":str}
        self.worker = None
        self.proc = None

    def tool_ready(self):
        """python, skrip, Applio DAN paket kunci (torch, numpy) ada. Penanda .tools_ok_v3 = make_tools selesai."""
        site = pu.site_packages(os.path.join(self.tools, "python"))
        return (os.path.isfile(self.py) and os.path.isfile(self.script) and os.path.isfile(os.path.join(self.applio, "core.py"))
                and os.path.isdir(os.path.join(site, "torch")) and os.path.isdir(os.path.join(site, "numpy")))

    def status(self):
        with self.lock:
            busy = bool(self.current or self.queue)
            return {"tool": self.tool_ready(), "running": busy, "current": self.current,
                    "queue": list(self.queue), "total": len(self.queue) + (1 if self.current else 0),
                    "elapsed": round(time.time() - self.t0) if self.current else 0,
                    "results": dict(self.results), "pending": self.voice.pending()}

    def submit(self, names=None):
        """names kosong = semua .pth yang belum dikonversi. Kembali: daftar yang masuk antrean."""
        if not self.tool_ready():
            raise RuntimeError("Alat impor suara belum terpasang (folder tools\\ tidak ada atau tidak lengkap). Jalankan build lagi (build.ps1 / build.sh, tanpa -NoTools / --no-tools).")
        cand = self.voice._torch_voices()
        done = set(self.voice._onnx_voices())
        want = [n for n in (names or sorted(cand)) if n in cand and n not in done]
        with self.lock:
            new = [n for n in want if n not in self.queue and n != self.current]
            for n in new:
                self.results.pop(n, None)
            self.queue += new
            if new and (self.worker is None or not self.worker.is_alive()):
                self.worker = threading.Thread(target=self._run, daemon=True)
                self.worker.start()
        return new

    def _run(self):
        while True:
            with self.lock:
                if not self.queue:
                    self.current = ""
                    return
                self.current, self.t0 = self.queue.pop(0), time.time()
                name = self.current
            try:
                res = self._one(name)
            except Exception as e:                      # jangan matikan antrean karena satu berkas
                res = {"ok": False, "msg": f"{type(e).__name__}: {e}", "version": ""}
            with self.lock:
                self.results[name] = res
            _log(name, "->", "OK" if res["ok"] else "GAGAL: " + res["msg"])

    def _one(self, name):
        cand = self.voice._torch_voices()
        if name not in cand:
            return {"ok": False, "msg": "file .pth hilang", "version": ""}
        pth, idx = cand[name]
        stem = os.path.splitext(os.path.basename(pth))[0]
        out = os.path.join(self.voice.voices_dir, re.sub(r'[<>:"/\\|?*]', "_", stem))
        existed = os.path.isdir(out)
        cmd = [self.py, self.script, "voice", "--applio", self.applio, "--pth", pth, "--out", out,
               "--centers", str(int(self.voice.cfg.get("index_centers", 20000)))]
        if idx:
            cmd += ["--index", idx]
        env = os.environ.copy()
        env["PATH"] = os.pathsep.join([os.path.dirname(self.py), env.get("PATH", "")])
        env.update({"PYTHONUTF8": "1", "PYTHONIOENCODING": "utf-8"})
        lp = os.path.join(self.logs, "import_" + re.sub(r"[^\w.-]", "_", stem) + ".log")
        with open(lp, "w", encoding="utf-8", errors="replace") as lf:
            self.proc = subprocess.Popen(cmd, cwd=self.tools, env=env, stdout=lf, stderr=subprocess.STDOUT,
                                         stdin=subprocess.DEVNULL, **pu.popen_kwargs())
            rc = self.proc.wait()
        try:
            with open(lp, "r", encoding="utf-8", errors="replace") as f:
                text = f.read()
        except OSError:
            text = ""
        ok = rc == 0 and os.path.isfile(os.path.join(out, "voice.onnx")) and os.path.isfile(os.path.join(out, "meta.json"))
        if not ok:
            if not existed:
                shutil.rmtree(out, ignore_errors=True)  # sisa ekspor setengah jadi jangan tampil sebagai suara
            return {"ok": False, "msg": friendly_error(text), "version": ""}
        version = ""
        try:
            with open(os.path.join(out, "meta.json"), "r", encoding="utf-8") as f:
                version = json.load(f).get("version", "")
        except (OSError, ValueError):
            pass
        try:                                            # panaskan supaya pemakaian pertama tidak menunggu kompilasi GPU
            if self.voice.mode == "onnx" and self.voice.onnx:
                self.voice.onnx.warmup(out)
        except Exception as e:
            _log("warmup gagal (tidak fatal):", e)
        return {"ok": True, "msg": "", "version": version}

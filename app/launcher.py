#!/usr/bin/env python3
"""
launcher.py - satu-satunya titik masuk. Dijalankan oleh start.bat dengan Python embeddable.

Tugas:
  1. baca config.json
  2. atur environment offline + semua folder tulis ke data/
  3. jalankan server.py (UI + suara + pengelola llama-server), port dipilih otomatis kalau bentrok
  4. buka UI (Edge mode aplikasi, atau browser bawaan)
  5. kalau jendela ditutup / Ctrl+C / salah satu proses mati -> matikan SEMUA proses anak

Hanya library bawaan Python.
"""
import argparse, ctypes, json, os, socket, subprocess, sys, time, urllib.request
try:
    from ctypes import wintypes
except (ImportError, ValueError):   # Linux: tidak dipakai
    wintypes = None
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))   # python embed ber-._pth tidak selalu menambah folder skrip
try:
    import platform_util as pu
except ImportError as e:
    sys.exit(f"File aplikasi tidak lengkap ({e}). Salin ulang folder app dari proyek ke dist\\TalkCraft\\app (refresh-dist.bat) atau jalankan build.ps1.")

APP = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(APP)
DATA = os.path.join(ROOT, "data")
LOGS = os.path.join(DATA, "logs")


def log(msg):
    print(time.strftime("%H:%M:%S"), msg, flush=True)


def rel(p):
    """path dari config -> absolut, relatif terhadap folder aplikasi."""
    return p if os.path.isabs(p) else os.path.normpath(os.path.join(ROOT, p))


# ---------- Job Object: anak ikut mati kalau launcher mati (termasuk kalau window console ditutup) ----------
class _IO(ctypes.Structure):
    _fields_ = [(n, ctypes.c_ulonglong) for n in (
        "ReadOperationCount", "WriteOperationCount", "OtherOperationCount",
        "ReadTransferCount", "WriteTransferCount", "OtherTransferCount")]


class _BASIC(ctypes.Structure):
    _fields_ = [("PerProcessUserTimeLimit", ctypes.c_int64), ("PerJobUserTimeLimit", ctypes.c_int64),
                ("LimitFlags", wintypes.DWORD), ("MinimumWorkingSetSize", ctypes.c_size_t),
                ("MaximumWorkingSetSize", ctypes.c_size_t), ("ActiveProcessLimit", wintypes.DWORD),
                ("Affinity", ctypes.c_size_t), ("PriorityClass", wintypes.DWORD),
                ("SchedulingClass", wintypes.DWORD)]


class _EXT(ctypes.Structure):
    _fields_ = [("BasicLimitInformation", _BASIC), ("IoInfo", _IO), ("ProcessMemoryLimit", ctypes.c_size_t),
                ("JobMemoryLimit", ctypes.c_size_t), ("PeakProcessMemoryUsed", ctypes.c_size_t),
                ("PeakJobMemoryUsed", ctypes.c_size_t)]


class KillOnCloseJob:
    def __init__(self):
        self.h = None
        if not pu.IS_WIN:         # Linux: server memakai PR_SET_PDEATHSIG (platform_util.die_with_parent)
            return
        k = ctypes.WinDLL("kernel32", use_last_error=True)
        k.CreateJobObjectW.restype = wintypes.HANDLE
        k.CreateJobObjectW.argtypes = [wintypes.LPVOID, wintypes.LPCWSTR]
        k.SetInformationJobObject.argtypes = [wintypes.HANDLE, ctypes.c_int, wintypes.LPVOID, wintypes.DWORD]
        k.AssignProcessToJobObject.argtypes = [wintypes.HANDLE, wintypes.HANDLE]
        self.k = k
        h = k.CreateJobObjectW(None, None)
        info = _EXT()
        info.BasicLimitInformation.LimitFlags = 0x2000  # JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
        if h and k.SetInformationJobObject(h, 9, ctypes.byref(info), ctypes.sizeof(info)):
            self.h = h

    def add(self, proc):
        if self.h:
            self.k.AssignProcessToJobObject(self.h, int(proc._handle))


def port_free(p):
    with socket.socket() as s:
        try:
            s.bind(("127.0.0.1", p))
            return True
        except OSError:
            return False


def pick_port(preferred):
    if preferred and port_free(preferred):
        return preferred
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def http_ok(url, timeout=2):
    try:
        with urllib.request.urlopen(url, timeout=timeout) as r:
            return 200 <= r.status < 300
    except Exception:
        return False


def tail(path, n=15):
    try:
        with open(path, "r", encoding="utf-8", errors="replace") as f:
            return "".join(f.readlines()[-n:])
    except OSError:
        return ""


def build_env():
    env = os.environ.copy()
    sub = {k: os.path.join(DATA, v) for k, v in {
        "TEMP": "tmp", "TMP": "tmp", "HF_HOME": "hf", "TORCH_HOME": "torch", "MPLCONFIGDIR": "mpl",
        "NUMBA_CACHE_DIR": "numba", "XDG_CACHE_HOME": "cache"}.items()}
    for p in set(sub.values()) | {LOGS}:
        os.makedirs(p, exist_ok=True)
    env.update(sub)
    env.update({"HF_HUB_OFFLINE": "1", "TRANSFORMERS_OFFLINE": "1", "HF_HUB_DISABLE_TELEMETRY": "1",
                "DO_NOT_TRACK": "1", "PYTHONUTF8": "1", "PYTHONIOENCODING": "utf-8", "GRADIO_ANALYTICS_ENABLED": "False"})
    # DLL milik kita didahulukan, PATH sistem jangan sampai menimpa
    llama_dir = os.path.join(ROOT, "runtime", "llama")
    env["PATH"] = os.pathsep.join([os.path.join(ROOT, "runtime", "python"), llama_dir, env.get("PATH", "")])
    if not pu.IS_WIN:         # .so milik llama.cpp (libggml*, libcudart, ...) didahulukan
        env["LD_LIBRARY_PATH"] = llama_dir + (os.pathsep + env["LD_LIBRARY_PATH"] if env.get("LD_LIBRARY_PATH") else "")
    return env


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--config", default=os.path.join(ROOT, "config.json"))
    ap.add_argument("--no-browser", action="store_true")
    ap.add_argument("--no-voice", action="store_true")
    a = ap.parse_args()

    if not pu.IS_WIN:      # SIGTERM / terminal ditutup (SIGHUP) -> keluar normal supaya finally mematikan semua proses anak
        import signal
        for sg in (signal.SIGTERM, signal.SIGHUP):
            signal.signal(sg, lambda *_: sys.exit(0))

    with open(a.config, "r", encoding="utf-8-sig") as f:
        cfg = json.load(f)
    env = build_env()
    job = KillOnCloseJob()
    procs = []  # (nama, Popen, logpath)

    def start(name, args, cwd):
        lp = os.path.join(LOGS, name + ".log")
        lf = open(lp, "w", encoding="utf-8", errors="replace")
        p = subprocess.Popen(args, cwd=cwd, env=env, stdout=lf, stderr=subprocess.STDOUT,
                             stdin=subprocess.DEVNULL, **pu.popen_kwargs(own_session=True))
        job.add(p)
        procs.append((name, p, lp))
        return p

    llm_port = pick_port(cfg["llm"].get("port", 8080))
    ui_port = pick_port(cfg.get("ui_port", 8081))
    url = f"http://127.0.0.1:{ui_port}"

    try:
        exe = pu.llama_exe(ROOT)
        if not os.path.isfile(exe):
            sys.exit(f"{os.path.basename(exe)} tidak ditemukan: {exe}")
        log(f"LLM dijalankan oleh server (port {llm_port}); model dipilih dari UI atau models/llm.")
        log(f"Menjalankan UI + suara (port {ui_port})...")
        srv = [sys.executable, os.path.join(APP, "server.py"), "--config", a.config, "--root", ROOT,
               "--port", str(ui_port), "--llm-port", str(llm_port)]
        if a.no_voice or not cfg.get("voice", {}).get("enabled", True):
            srv.append("--no-voice")
        start("server", srv, ROOT)

        t0 = time.time()
        while not http_ok(url + "/index.html"):
            dead = next(((n, lp) for n, p, lp in procs if p.poll() is not None), None)
            if dead or time.time() - t0 > 60:
                n, lp = dead or ("server", os.path.join(LOGS, "server.log"))
                sys.exit(f"{n} gagal start. Log ({lp}):\n{tail(lp)}")
            time.sleep(0.3)

        browser = None
        mode = "none" if a.no_browser else cfg.get("browser", "app")
        kind, edge = pu.find_app_browser()
        if mode == "app" and edge:
            prof = os.path.join(DATA, "browser")
            os.makedirs(prof, exist_ok=True)
            # Browser Chromium suka mengakses internet (update komponen, telemetri, sinkronisasi): dimatikan supaya klaim "offline" sah
            browser = subprocess.Popen([edge] + pu.app_browser_args(kind, url, prof))
        elif mode != "none":
            if not pu.open_default(url):
                log(f"Tidak ada browser yang bisa dibuka otomatis. Buka manual: {url}")
        log(f"Siap: {url}")
        log("LLM masih memuat model; UI akan aktif begitu selesai. Tutup jendela aplikasi atau tekan Ctrl+C untuk berhenti.")

        llm_ready = False
        while True:
            time.sleep(0.5)
            for n, p, lp in procs:
                if p.poll() is not None:
                    log(f"{n} berhenti (kode {p.returncode}). Log terakhir:\n{tail(lp)}")
                    return 1
            if not llm_ready and http_ok(f"http://127.0.0.1:{llm_port}/health"):
                llm_ready = True
                log("LLM siap.")
            if browser is not None and browser.poll() is not None:
                if time.time() - t0 < 8:      # Edge menyerahkan ke instance lain lalu keluar: jangan ikut berhenti
                    browser = None
                    log("Jendela aplikasi tidak bisa dipantau; tekan Ctrl+C di sini untuk berhenti.")
                else:
                    log("Jendela ditutup, mematikan aplikasi...")
                    return 0
    except KeyboardInterrupt:
        log("Berhenti...")
        return 0
    finally:
        for n, p, lp in procs:
            if p.poll() is None:
                pu.kill_tree(p)


if __name__ == "__main__":
    sys.exit(main())

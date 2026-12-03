#!/usr/bin/env python3
"""
platform_util.py - semua beda Windows / Linux di SATU tempat (cp21).

Dipakai launcher.py, server.py, llm_manager.py, voice_import.py. Modul lain tidak boleh menulis ".exe",
"taskkill", "os.startfile" atau "powershell" langsung; panggil fungsi di sini.

Dukungan: Windows (asli) dan Linux (termasuk WSL2). macOS tidak diuji / tidak didukung.
Hanya library bawaan Python.
"""
import glob, os, shutil, signal, subprocess, sys, time

IS_WIN = os.name == "nt"
IS_LINUX = sys.platform.startswith("linux")
NO_WINDOW = 0x08000000 if IS_WIN else 0          # CREATE_NO_WINDOW
EXE = ".exe" if IS_WIN else ""


def _log(*a):
    print(time.strftime("%H:%M:%S"), "[platform]", *a, flush=True)


# ------------------------------------------------------------------ lokasi berkas
def llama_exe(root):
    return os.path.join(root, "runtime", "llama", "llama-server" + EXE)


def python_exe(base):
    """base = folder Python (runtime/python atau tools/python). Windows: python.exe; Linux: bin/python3(.x)."""
    if IS_WIN:
        return os.path.join(base, "python.exe")
    for n in sorted(glob.glob(os.path.join(base, "bin", "python3.[0-9]*")), reverse=True) + [
            os.path.join(base, "bin", "python3"), os.path.join(base, "bin", "python")]:
        if os.path.isfile(n) and not n.endswith("-config"):
            return n
    return os.path.join(base, "bin", "python3")


def site_packages(base):
    if IS_WIN:
        return os.path.join(base, "Lib", "site-packages")
    hits = sorted(glob.glob(os.path.join(base, "lib", "python3.*", "site-packages")))
    return hits[-1] if hits else os.path.join(base, "lib", "python3", "site-packages")


# ------------------------------------------------------------------ proses
def popen_kwargs(own_session=False):
    """Argumen tambahan subprocess.Popen. own_session=True: proses jadi pemimpin grup sendiri (Linux)
    supaya seluruh pohonnya bisa dimatikan sekaligus."""
    if IS_WIN:
        return {"creationflags": NO_WINDOW}
    return {"start_new_session": True} if own_session else {}


def kill_tree(proc, timeout=15):
    """Matikan proses (dan anak-anaknya) lalu tunggu. Aman dipanggil untuk proses yang sudah mati."""
    if proc is None or proc.poll() is not None:
        return
    if IS_WIN:
        subprocess.run(["taskkill", "/PID", str(proc.pid), "/T", "/F"], capture_output=True, creationflags=NO_WINDOW)
    else:
        _signal_group_or_proc(proc, signal.SIGTERM)
    try:
        proc.wait(timeout)
    except subprocess.TimeoutExpired:
        if IS_WIN:
            proc.kill()
        else:
            _signal_group_or_proc(proc, signal.SIGKILL)
        try:
            proc.wait(5)
        except subprocess.TimeoutExpired:
            pass


def _signal_group_or_proc(proc, sig):
    """Kalau proc pemimpin grup sendiri (start_new_session) -> sinyal ke seluruh grup; kalau tidak -> ke proc saja."""
    try:
        if os.getpgid(proc.pid) == proc.pid:
            os.killpg(proc.pid, sig)
            return
    except (ProcessLookupError, PermissionError, OSError):
        pass
    try:
        proc.send_signal(sig)
    except (ProcessLookupError, OSError):
        pass


def die_with_parent():
    """Linux: minta kernel mengirim SIGTERM ke proses ini kalau induknya (launcher) mati mendadak.
    Padanan Job Object di Windows. Dipanggil di proses server (thread utama)."""
    if not IS_LINUX:
        return
    try:
        import ctypes
        libc = ctypes.CDLL(None, use_errno=True)
        libc.prctl(1, int(signal.SIGTERM), 0, 0, 0)          # PR_SET_PDEATHSIG
        if os.getppid() == 1:                                # induk sudah keburu mati
            os.kill(os.getpid(), signal.SIGTERM)
    except Exception as e:
        _log("PR_SET_PDEATHSIG gagal:", e)


# ------------------------------------------------------------------ lingkungan
def is_wsl():
    if not IS_LINUX:
        return False
    try:
        with open("/proc/version", "r", encoding="utf-8", errors="replace") as f:
            v = f.read().lower()
        return "microsoft" in v or "wsl" in v
    except OSError:
        return False


def has_display():
    return IS_WIN or bool(os.environ.get("DISPLAY") or os.environ.get("WAYLAND_DISPLAY"))


def _wslpath(flag, p):
    try:
        r = subprocess.run(["wslpath", flag, p], capture_output=True, text=True, timeout=10)
        return r.stdout.strip() if r.returncode == 0 else ""
    except (OSError, subprocess.TimeoutExpired):
        return ""


# ------------------------------------------------------------------ browser
_EDGE_WIN = [os.path.join(os.environ.get(v, ""), r"Microsoft\Edge\Application\msedge.exe")
             for v in ("ProgramFiles(x86)", "ProgramFiles", "LocalAppData")]
_LINUX_BROWSERS = [                                       # (nama, perintah) - semuanya berbasis Chromium: mendukung --app=
    ("edge", "microsoft-edge"), ("edge", "microsoft-edge-stable"),
    ("chrome", "google-chrome"), ("chrome", "google-chrome-stable"),
    ("chromium", "chromium"), ("chromium", "chromium-browser"),
    ("brave", "brave-browser"), ("brave", "brave"), ("vivaldi", "vivaldi"),
]


def find_app_browser():
    """Browser Chromium untuk mode aplikasi (--app=URL). Kembali (nama, path) atau (None, None)."""
    if IS_WIN:
        p = next((c for c in _EDGE_WIN if os.path.isfile(c)), None)
        return ("edge", p) if p else (None, None)
    if not has_display() or is_wsl():                        # WSL: mic/audio lebih andal lewat browser Windows (lihat open_default)
        return (None, None)
    for name, cmd in _LINUX_BROWSERS:
        p = shutil.which(cmd)
        if p:
            return (name, p)
    return (None, None)


def app_browser_args(kind, url, profile):
    """Argumen Chromium: mode aplikasi + profil sendiri + tanpa akses jaringan latar (klaim 'offline')."""
    feats = "Translate,OptimizationHints,MediaRouter"
    if kind == "edge":
        feats = "msEdgeShoppingUI,msEdgeRewards," + feats
    a = [f"--app={url}", f"--user-data-dir={profile}", "--no-first-run", "--no-default-browser-check",
         "--disable-component-update", "--disable-background-networking", "--disable-sync",
         "--disable-domain-reliability", "--disable-breakpad", "--disable-client-side-phishing-detection",
         "--disable-default-apps", "--metrics-recording-only", "--no-pings", f"--disable-features={feats}",
         "--disk-cache-size=33554432", "--media-cache-size=1"]
    return a


def open_default(url):
    """Buka URL di browser bawaan. WSL: pakai browser Windows (localhost diteruskan WSL2). True kalau ada yang dijalankan."""
    if is_wsl():
        for cmd in (["wslview", url], ["cmd.exe", "/c", "start", "", url], ["explorer.exe", url]):
            if shutil.which(cmd[0]):
                try:
                    subprocess.Popen(cmd, cwd="/mnt/c" if cmd[0] == "cmd.exe" and os.path.isdir("/mnt/c") else None,
                                     stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
                    return True
                except OSError:
                    continue
    try:
        import webbrowser
        return bool(webbrowser.open(url))
    except Exception:
        return False


# ------------------------------------------------------------------ buka folder / pilih folder
def open_folder(path):
    """Buka folder di file manager. True kalau perintahnya dijalankan."""
    try:
        if IS_WIN:
            os.startfile(path)                                # noqa: B606
            return True
        if is_wsl() and shutil.which("explorer.exe"):
            w = _wslpath("-w", path)
            if w:
                subprocess.Popen(["explorer.exe", w], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
                return True
        if has_display() and shutil.which("xdg-open"):
            subprocess.Popen(["xdg-open", path], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                             stderr=subprocess.DEVNULL, start_new_session=True)
            return True
    except OSError as e:
        _log("buka folder gagal:", e)
    return False


NODIALOG = "NODIALOG"        # pesan khusus: UI menanyakan jalur lewat kotak isian

_TK_CODE = (
    "import sys\n"
    "try:\n"
    "    import tkinter as tk; from tkinter import filedialog\n"
    "    r = tk.Tk(); r.withdraw(); r.attributes('-topmost', True)\n"
    "    d = filedialog.askdirectory(title=sys.argv[1], initialdir=sys.argv[2], mustexist=False)\n"
    "    sys.stdout.write(d or '')\n"
    "except Exception as e:\n"
    "    sys.stderr.write(str(e)); sys.exit(3)\n"
)

_PS_DIALOG = (
    "Add-Type -AssemblyName System.Windows.Forms\n"
    "$o = New-Object System.Windows.Forms.Form; $o.TopMost = $true; $o.Opacity = 0; $o.ShowInTaskbar = $false; "
    "$o.StartPosition = 'CenterScreen'; $o.Show()\n"
    "$d = New-Object System.Windows.Forms.FolderBrowserDialog\n"
    "$d.Description = $env:TALKCRAFT_TITLE; $d.ShowNewFolderButton = $true\n"
    "if ($env:TALKCRAFT_START -and (Test-Path -LiteralPath $env:TALKCRAFT_START)) { $d.SelectedPath = $env:TALKCRAFT_START }\n"
    "$r = $d.ShowDialog($o); $o.Close()\n"
    "if ($r -eq 'OK') { [Console]::OutputEncoding = [Text.Encoding]::UTF8; [Console]::Out.Write($d.SelectedPath) }\n"
)


def _run_dialog(cmd, env=None):
    """(ok, teks). ok=False -> dialog ini tidak bisa dipakai, coba yang lain. Teks kosong + ok=True -> dibatalkan."""
    try:
        r = subprocess.run(cmd, capture_output=True, timeout=600, env=env, **({"creationflags": NO_WINDOW} if IS_WIN else {}))
    except (OSError, subprocess.TimeoutExpired):
        return False, ""
    out = r.stdout.decode("utf-8", "replace").strip()
    if r.returncode == 0:
        return True, out
    if r.returncode == 1 and not r.stderr.strip():             # zenity/kdialog: 1 = dibatalkan
        return True, ""
    return False, ""


def pick_folder(title, initial=""):
    """Dialog pilih folder. Kembali "" kalau dibatalkan. Tidak ada dialog yang bisa dipakai -> ValueError(NODIALOG)."""
    if IS_WIN:
        import base64
        enc = base64.b64encode(_PS_DIALOG.encode("utf-16-le")).decode()
        env = dict(os.environ, TALKCRAFT_TITLE=title, TALKCRAFT_START=initial or "")
        ok, out = _run_dialog(["powershell", "-NoProfile", "-STA", "-ExecutionPolicy", "Bypass", "-EncodedCommand", enc], env)
        if not ok:
            raise ValueError("dialog folder gagal dibuka")
        return out
    start = initial if initial and os.path.isdir(initial) else os.path.expanduser("~")
    tries = []
    if has_display():
        if shutil.which("zenity"):
            tries.append(["zenity", "--file-selection", "--directory", "--title", title, "--filename", start.rstrip("/") + "/"])
        if shutil.which("kdialog"):
            tries.append(["kdialog", "--getexistingdirectory", start, "--title", title])
        tries.append([sys.executable, "-c", _TK_CODE, title, start])        # tkinter ikut Python standalone uv
    for cmd in tries:
        ok, out = _run_dialog(cmd)
        if ok:
            return out
    if is_wsl() and shutil.which("powershell.exe"):                         # dialog Windows lewat interop
        import base64
        enc = base64.b64encode(_PS_DIALOG.encode("utf-16-le")).decode()
        env = dict(os.environ, TALKCRAFT_TITLE=title, TALKCRAFT_START=_wslpath("-w", start),
                   WSLENV=(os.environ.get("WSLENV", "") + ":TALKCRAFT_TITLE:TALKCRAFT_START").lstrip(":"))
        ok, out = _run_dialog(["powershell.exe", "-NoProfile", "-STA", "-ExecutionPolicy", "Bypass", "-EncodedCommand", enc], env)
        if ok:
            return _wslpath("-u", out) if out else ""
    raise ValueError(NODIALOG)

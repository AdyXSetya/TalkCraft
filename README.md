<div align="center">

# TalkCraft

**A local, private voice assistant with a 3D avatar: talk to an LLM and hear it answer, in a voice you choose, through a character that moves and speaks.**

Microphone → LLM → text-to-speech → voice conversion (RVC) → avatar, all on your own computer or phone.

[![Version](https://img.shields.io/badge/version-2.0.0-7c6cf0)](CHANGELOG.md)
[![Windows](https://img.shields.io/badge/Windows-supported-0078d4)](#platform-support)
[![Linux](https://img.shields.io/badge/Linux-CPU%20%2B%20CUDA-e95420)](#platform-support)
[![Android](https://img.shields.io/badge/Android-arm64-3ddc84)](#android)
[![License](https://img.shields.io/badge/license-GPL--3.0--or--later-blue)](LICENSE)

**English** · [Bahasa Indonesia](README.id.md)

[Features](#highlights) · [Platforms](#platform-support) · [Quick start](#quick-start) · [Avatar](#avatar) · [Android](#android) · [Tech stack](#tech-stack)

<p>
<img src="https://img.shields.io/badge/Python-3776AB?logo=python&logoColor=white" alt="Python">
<img src="https://img.shields.io/badge/Kotlin-7F52FF?logo=kotlin&logoColor=white" alt="Kotlin">
<img src="https://img.shields.io/badge/JavaScript-F7DF1E?logo=javascript&logoColor=black" alt="JavaScript">
<img src="https://img.shields.io/badge/three.js-000000?logo=threedotjs&logoColor=white" alt="three.js">
<img src="https://img.shields.io/badge/ONNX%20Runtime-005CED?logo=onnx&logoColor=white" alt="ONNX Runtime">
<img src="https://img.shields.io/badge/llama.cpp-local%20LLM-444444" alt="llama.cpp">
<img src="https://img.shields.io/badge/Android-3DDC84?logo=android&logoColor=white" alt="Android">
</p>

<table align="center">
<tr>
<td align="center" valign="middle"><img src="docs/screenshot.png" alt="TalkCraft on desktop" width="640"><br><sub>Desktop (Windows / Linux)</sub></td>
<td align="center" valign="middle"><img src="docs/screenshot-mobile.png" alt="TalkCraft on Android" width="230"><br><sub>Android</sub></td>
</tr>
</table>

</div>

---

## What it does

TalkCraft is the *engine*, not a model. You bring a language model (any GGUF file that [llama.cpp](https://github.com/ggml-org/llama.cpp) can run) and, optionally, an RVC voice. TalkCraft wires everything together behind a clean web UI:

1. **Listen** – turn on the microphone (with adjustable voice threshold and silence delay) or just type.
2. **Think** – the LLM runs locally through `llama-server`. Audio and image input work when your model ships an `mmproj` file. Thinking can be switched on or off per message.
3. **Speak** – the reply is spoken by a [Piper](https://github.com/OHF-Voice/piper1-gpl) base voice (any language) and converted to your chosen RVC voice.
4. **Show** – an optional 3D avatar (VRM or PMX/MMD) moves its mouth to the speech, shows the emotion the AI picked and can dance to your animations.

### Highlights

- **Fully local.** After the one-time build, no internet connection is needed to run it.
- **Bring your own models.** LLMs, RVC voices and Piper voices are *data*: pick them from dropdowns or point TalkCraft at any folder on any drive. Nothing is bundled.
- **RVC without PyTorch at runtime.** Voice conversion runs through ONNX Runtime (ContentVec + Swift pitch + your voice), so the finished app stays small and portable.
- **Import voices from the UI.** Drop an RVC `.pth` (and `.index`) onto the voice card; it is converted to ONNX automatically (about 25–60 s per voice).
- **3D avatar.** Load your own VRM or PMX (MMD) models and `.vrma` / `.vmd` / `.bvmd` animations, with lip-sync, expressions, optional music per animation and hair/cloth physics. See [Avatar](#avatar).
- **Android app.** The same pipeline runs offline on an arm64 phone. See [Android](#android).
- **Text in sync with speech.** Optionally, each sentence appears exactly when its audio starts playing.
- **"Ready" means ready.** The status light turns green only after the LLM is loaded, the voices are warmed up and an automatic Piper → RVC self-test has passed.
- **Self-healing chat.** Stalled or looping generations are detected, cancelled and retried automatically.
- **Multilingual UI.** English and Indonesian included; add a language by copying one JSON file ([lang/README.md](lang/README.md)). Light and dark themes.
- **Portable.** A build is a single folder with its own Python and `llama-server`; no system Python required.

## Tech stack

| Layer | Desktop (Windows / Linux) | Android |
|---|---|---|
| **Language** | Python 3 (private standalone runtime, standard-library `http.server`), JavaScript | Kotlin 2.0 on JDK 17 |
| **Interface** | One HTML/CSS/JavaScript page, no framework, English and Indonesian i18n | The same page inside an Android `WebView` |
| **LLM** | [llama.cpp](https://github.com/ggml-org/llama.cpp) `llama-server` (CUDA, Vulkan or CPU), OpenAI-compatible API | llama.cpp for arm64, started as a native process |
| **Text-to-speech** | [Piper](https://github.com/OHF-Voice/piper1-gpl) (`piper-tts`) | [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx) running Piper voices |
| **Voice conversion** | RVC on [ONNX Runtime](https://onnxruntime.ai/) (DirectML on Windows): ContentVec + SWIFT pitch + your voice, with NumPy and soxr; no PyTorch at runtime | The same RVC chain ported to Kotlin on ONNX Runtime Android 1.22 (CPU, optional INT8) |
| **Avatar** | WebGL with [three.js](https://threejs.org/) 0.169 and [three-vrm](https://github.com/pixiv/three-vrm) 3.3; own PMX, VMD/BVMD and physics code | The same code in the WebView |
| **Local server** | `ThreadingHTTPServer` on `127.0.0.1` | Small Kotlin server on `ServerSocket` (same endpoints) |
| **Build** | PowerShell and Bash scripts, [uv](https://github.com/astral-sh/uv) | Gradle 8.9, Android Gradle Plugin 8.7, `compileSdk` 35, `minSdk` 28, `arm64-v8a` |

No Electron, no Flutter, no React Native: the desktop app is a Python process with a browser window, and the APK is a thin Kotlin shell around the same web UI, which keeps both small.

### How it fits together

```mermaid
flowchart LR
    IN["Microphone or text"] --> UI["Web UI"]
    UI --> SRV["Local server"]
    SRV --> LLM["LLM · llama.cpp"]
    LLM --> TTS["Piper TTS"]
    TTS --> RVC["RVC · ONNX Runtime"]
    RVC --> OUT["Voice"]
    RVC --> AV["3D avatar · three.js"]
    LLM -. emotion and pose tags .-> AV
```

## Platform support

| Platform | Status | Notes |
|---|---|---|
| **Windows 10/11 (x64)** | Released | GPU voice conversion through DirectML (any GPU vendor, falls back to CPU). The `llama-server` variant is chosen automatically: CUDA, Vulkan or CPU. |
| **Linux, CPU** | Tested on WSL2 (Ubuntu) | Build, run, voices, import tool and packaging verified. |
| **Linux, NVIDIA CUDA** | Tested on WSL2 (RTX 3050 Laptop, 4 GB) | The LLM runs on the GPU; voice conversion runs on the CPU. |
| **Android 9+ (arm64)** | New in 2.0 | Offline chat, microphone, Piper and CPU voice conversion on the phone. Tested on the author's phone only; see [Android](#android). |
| Linux, AMD (Vulkan / ROCm) | **Not tested** | The setup script can fetch these llama.cpp variants, but nobody has verified them yet. |
| Native Linux desktop, aarch64, GPU voice conversion (`--ort cuda`) | **Not tested** | Experimental or unverified. |

"Tested" means measured on the author's laptop (RTX 3050 Laptop, 4 GB). For example, about **60 tokens/s** generation with a 2.7 GB model on CUDA under WSL2, and voice conversion on the CPU at roughly **0.5× real time** after a one-time warm-up. Your numbers will differ.

## Quick start

TalkCraft downloads everything it needs the first time you build it (llama.cpp, Applio's RVC support files, a Piper voice and a private Python). Plan for **several GB of downloads and roughly 8 GB of free disk** during the first build; the finished `dist/TalkCraft` folder is around 3 GB.

### Windows

Double-click `setup.bat`, or run it from a terminal:

```bat
setup.bat                  :: prepare everything, then build
setup.bat -Llama cpu       :: CPU-only llama-server (PCs without a supported GPU)
setup.bat -Llama vulkan    :: AMD / Intel Arc
setup.bat -SetupOnly       :: download build material only
```

When it finishes, run `dist\TalkCraft\start.bat`. The build uses the PowerShell that ships with Windows; no Python install is needed. The app window opens in Microsoft Edge when it is available; otherwise TalkCraft prints the address to open in any browser.

### Linux / WSL2

```bash
sudo apt install curl ca-certificates tar libgomp1    # Ubuntu / Debian minimum
cd TalkCraft
./setup.sh                                            # auto-selects the llama.cpp variant
./setup.sh --llama cpu                                # force CPU
./setup.sh --llama cuda                               # NVIDIA (driver 570+ for CUDA 12.8)
./dist/TalkCraft/start.sh
```

Keep the project inside the Linux filesystem (for example `~/TalkCraft`), not under `/mnt/c`, or the build will be slow.

**WSL2 tips**

- Run `./dist/TalkCraft/start.sh --no-browser`, then open the printed `http://127.0.0.1:<port>` address in your Windows browser.
- To confirm the GPU is visible inside WSL2, run `nvidia-smi`. If it lists your card, `--llama cuda` can use it.
- The microphone is captured by your *Windows* browser, so a physical microphone that does not appear there will not work in TalkCraft either.

### First run

1. **Choose an LLM.** Click the folder button in the **AI model** card and pick a folder containing a `.gguf` file (or subfolders such as `<name>/model.gguf` plus an optional `mmproj.gguf`). The folder can be on any drive.
2. **Add a voice (optional).** Use **Add voice…** (or drag `.pth` and `.index` files onto the card). Without a voice you hear the plain Piper voice.
3. **Pick a Piper base voice.** Put `<name>.onnx` and `<name>.onnx.json` files from the [Piper voice list](https://huggingface.co/rhasspy/piper-voices) into `models/tts` and select one. The language of the spoken reply follows this voice.
4. Type a message or turn on the microphone. The first reply after start-up is slower while voices warm up (the status bar shows progress).

> Use a headset or earphones so the assistant's voice does not feed back into your microphone.

## Avatar

Open the **Chat** tab to see the avatar next to the conversation (drag the divider to resize, or hide it with the person button in the chat header). Everything is managed in **Settings → Avatar**; files you add are stored in `data/avatar/`.

| What | Formats | Notes |
|---|---|---|
| Models | `.vrm`, or a PMX model as a `.zip` | One small VRM is included. For PMX, zip the model folder (`.pmx` plus textures). A zip with several `.pmx` files uses the most complete one as the character; the others (umbrella, weapon, accessories) can be held in a hand or worn on the back. |
| Animations | `.vrma`, `.vmd`, `.bvmd` | MMD motions are retargeted to VRM models and play on PMX models with IK. Add a music file with the same name to play it in sync. |
| Backgrounds | image, GIF, video | Video is muted, looped and paused when hidden. |

- **Expressions from the AI.** The assistant can put `[[happy]]`-style emotion tags and `{{pose}}` tags in its reply; they are removed from the shown text and drive the face and pose. Mouth shapes follow the actual speech audio.
- **PMX physics.** Hair and clothing use the rigid bodies and joints stored in the model, so no per-model setup is needed. If a heavy model moves too much, lower **Swing** and raise **Damping** in Settings → Avatar (saved per model).
- **PMX contents.** Outfit morphs (for example taking off a raincoat), a glasses switch and a show/hide list for every material of the model.
- On **Android** the avatar is off by default; turn it on with the person button in the chat header.

Models and animations are not bundled and keep their own licenses. Check the creator's terms before you use or share them.

## Android

TalkCraft 2.0 ships an Android app (Kotlin + WebView) in [`android/`](android/README.md) that reuses the desktop UI and runs the pipeline on the phone with no internet: llama.cpp for the LLM, Piper through sherpa-onnx, and RVC through ONNX Runtime on the CPU.

1. Build the APK on a Windows PC with `android\setup.bat` and `android\run.bat` (details in [android/README.md](android/README.md)).
2. Open the app and import the LLM (and optionally an `mmproj` file for microphone and image input), Piper voices and RVC voices with the file picker. Nothing has to be copied by hand.
3. RVC voices are imported as ONNX (`.zip` with `voice.onnx` + `meta.json`); convert a `.pth` on the PC first. Without an RVC voice you hear the plain Piper voice.

Limits: arm64 only, voice conversion is CPU-only and can be slower than real time on mid-range phones (try the INT8 files), no `index.npy` retrieval, Piper voices limited to Indonesian and English phonemes, and no foreground service yet, so keep the app open while it is working.

## Configuration

Settings live in `config.json` next to `start.bat` / `start.sh`. Choices made in the UI (folders, language, theme) are saved in `data/settings.json` and win over `config.json`.

| Key | Meaning |
|---|---|
| `ui_port` | Preferred UI port (a free port is picked automatically if it is busy). |
| `llm.ctx` | Context size. |
| `llm.ngl_override` | Force the number of layers offloaded to the GPU (`0` = automatic). |
| `llm.cpu_only` | Run the LLM on the CPU only. |
| `llm.models_dir` | LLM folder (also changeable in the UI). |
| `llm.think_budget`, `llm.no_think` | Leave at `-1` / `false`: thinking is controlled from the UI per request. A server-level budget would override it. |
| `voice.enabled` | Turn spoken replies on or off. |
| `voice.provider` | ONNX Runtime provider: `auto`, `dml` (Windows), `cuda` (experimental), `cpu`. |
| `voice.warmup`, `voice.warmup_max_sec` | Pre-compile voices for inputs up to this length so the first reply is not slow. |
| `voice.index_rate`, `voice.protect`, `voice.pitch` | RVC retrieval strength, consonant protection and pitch shift (semitones). |

Logs are written to `data/logs/` (`start.log`, `server.log`, `llama.log`).

## Making a package to share

A *package* is the engine only: runtime, app, languages, the voice-conversion support files, Piper models and the voice-import tool. **No LLM and no voice models are included**, so nothing you are not allowed to redistribute ends up in it.

```bash
./build/pack.sh --tar             # Linux: dist/TalkCraft-paket + .tar.gz
./build/pack.sh --no-tools --tar  # smaller: without the voice-import tool
```

```powershell
powershell -ExecutionPolicy Bypass -File .\build\pack.ps1 -Zip      # Windows
```

The package matches the `llama-server` variant you built (CUDA, Vulkan or CPU), so build a separate package per variant. Packaging checks that no `.pth`, `.index` or `.gguf` slipped in and writes `SHA256SUMS.txt`.

## Project layout

```
setup.bat / setup.sh     one-step build (Windows / Linux)
start.bat / start.sh     run a finished build (from dist/TalkCraft)
config.json              default settings
app/                     launcher, server, LLM manager, ONNX RVC, web UI, avatar (app/web/vrm)
lang/                    UI languages (en, id)
build/                   build, setup, packaging and test scripts
android/                 Android app (Kotlin) and its helper scripts
docs/                    screenshot and release notes
```

The generated folders `deps/` (downloaded build material) and `dist/` (the build) are git-ignored.

## Troubleshooting

| Symptom | What to do |
|---|---|
| "No model" in the AI model card | Click **Choose model folder…** and select a folder with a `.gguf` file. |
| First reply is slow | Normal: voices warm up once per start (about 40 s on a CPU). Wait for the green status light. |
| `--llama cuda` but the LLM seems slow | Check that `nvidia-smi` shows `llama-server` using GPU memory. On WSL2 you need a recent Windows NVIDIA driver (570+ for CUDA 12.8). |
| Microphone meter stays flat on WSL2 | The Windows browser owns the microphone; check Windows input settings and the browser's permission. |
| A voice folder that is a symlink shows ".pth not converted" | Fixed in 1.0.0 (symlinks are followed); update and press refresh. |
| Hair or clothing of a PMX avatar shakes or flies around | Settings → Avatar: lower **Swing** (try 50–70%) and raise **Damping** (try 150–200%), or turn physics off. |
| `start.bat` complains about missing app files | Your `dist` is older than the source. Run `refresh-dist.bat`, or build again. |
| A build download failed | Run the same command again; completed downloads are reused. `--force` / `-Force` reinstalls the build material. |

## Use voices responsibly

Voice conversion can imitate real people. Only use RVC voices you created or have explicit permission to use, do not impersonate or mislead others, and tell people when speech is synthetic. If you use the official Applio code (as TalkCraft's build does), you are also bound by [Applio's Terms of Use](https://github.com/IAHispano/Applio/blob/main/TERMS_OF_USE.md). Voices and models you load keep their own licenses.

## Credits and third-party software

TalkCraft stands on the shoulders of [llama.cpp](https://github.com/ggml-org/llama.cpp), [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx) (Android), [three.js](https://threejs.org/) and [three-vrm](https://github.com/pixiv/three-vrm) (avatar), [Applio / RVC](https://github.com/IAHispano/Applio), [Piper](https://github.com/OHF-Voice/piper1-gpl), [ONNX Runtime](https://onnxruntime.ai/), [uv](https://github.com/astral-sh/uv) and [PyTorch](https://pytorch.org/) (build time only). The avatar libraries are included under `app/web/vendor` so the avatar works offline; the others are not stored in this repository and the setup script downloads them. See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) for licenses.

## License

Copyright © 2026 AdyXSetya. TalkCraft is free software under the **GNU General Public License v3.0 or later**; see [LICENSE](LICENSE).

The choice follows from a dependency: the Piper runtime (`piper-tts`) that TalkCraft installs and uses is GPL-3.0-or-later, and so is the espeak-ng phonemizer embedded in it. Models and voices you load are *not* covered by this license.

Changes are listed in [CHANGELOG.md](CHANGELOG.md).

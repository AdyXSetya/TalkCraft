# Changelog

All notable changes to TalkCraft are documented here.
The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the project uses [Semantic Versioning](https://semver.org/).

## [Unreleased]

### Changed
- Android: the RVC engine (ContentVec INT8 and SwiftF0) is now bundled in the APK and installed automatically on first launch. FP32 ContentVec can still be imported from the UI.

## [2.0.0] - 2026-12-13

TalkCraft gets a face and a pocket version: a 3D avatar that moves and speaks with the assistant, and an Android app that runs the same pipeline on the phone.

### Added

**Android**
- Android app (Kotlin + WebView, arm64, `minSdk 28`) that reuses the desktop web UI and runs the whole pipeline offline on the phone: microphone or typed input → LLM (`llama-server` built for arm64) → Piper → RVC. The local server, LLM manager and RVC engine are rewritten in Kotlin with the same endpoints as the desktop server.
- Piper text-to-speech through sherpa-onnx; Piper voices can be added from the phone (Indonesian and English phonemes are bundled).
- RVC on the phone with ONNX Runtime (CPU, no `index.npy`): import voices (`.zip` with `voice.onnx` + `meta.json`, or an `.onnx`/`.json` pair) from the UI. `.pth` files are converted on a PC first.
- Optional INT8 voice files (`build/quantize_contentvec.py`, `build/quantize_voice.py`) with a switch in the voice card to compare speed and sound.
- Everything is imported from the phone's UI with the system file picker (LLM, `mmproj`, voices, Piper); delete buttons for imported voices.
- Build helpers in `android/`: `setup.bat`, `run.bat`, `push_rvc.bat`, `logs.bat`. See [android/README.md](android/README.md).

**Avatar**
- 3D avatar panel next to the chat, with a draggable divider. It can be hidden (rendering stops while hidden) and the camera can switch between half and full body.
- Supports **VRM** models and **PMX** (MMD) models imported as a `.zip`. Nothing is bundled except one small VRM; you add your own models.
- Lip-sync from the actual speech audio, eye blinking, and facial expressions. The assistant can set an emotion or a pose with `[[emotion]]` and `{{pose}}` tags in its reply; the tags are removed from the displayed text.
- **Animations:** `.vrma`, `.vmd` and `.bvmd` files. MMD motions are retargeted to VRM bones, and play on PMX models with IK. An animation can have its own music (same file name) and stays in sync with it. A dance ends by easing back to the idle pose.
- Backgrounds: image, GIF or video (muted, looped, paused when not visible), plus three built-in backgrounds.
- PMX extras: hair and clothing physics read from the model's own rigid bodies and joints (no per-model setup), with **Swing** and **Damping** sliders saved per model; extra `.pmx` files in the zip (umbrella, weapon, accessories) placed on the hand or back; outfit morphs, a glasses switch and show/hide for every piece of the model.
- Settings → Avatar: add or remove models, animations, music and backgrounds from the UI (stored in `data/avatar`, max 500 MB per file). On Android the avatar is off by default; switch it on from the avatar button in the chat header.

**Chat**
- Context window setting (2048–131072 tokens) in the AI tab, applied by reloading the model.
- Automatic summary of old messages when the chat gets too long (kept for the current session only).
- "Remember media" setting: how many of the latest photo/voice messages the AI can still see.

### Fixed
- Windows: `start.bat` stopped with `. was unexpected at this time` because of an unescaped parenthesis, and a stale `dist` without `platform_util.py` gave a confusing import error. `start.bat` now checks the app files and says what is missing. New `refresh-dist.bat` copies the latest code into `dist` without a rebuild.
- The AI forgot a photo or voice message right after the next message, because all old media was dropped on every send.
- Long chats no longer fail when the context is full: the oldest messages are trimmed (or summarized) first.
- PMX avatars: blinking on top of another eye morph (smile, wink, relaxed, or morphs from a dance file) moved the eyelids twice, so the eye line broke up or vanished. Blink now only adds the closure that is still missing, computed per vertex from the model's own morph data.
- PMX avatars: cloth and hair of heavy models (hundreds of physics bones) shook violently when the swing limit was small. Corrections from collisions and swing limits no longer turn into extra velocity.

### Changed
- `docs/CHECKPOINT.md` and `android/planning.md` are developer notes and are no longer published in the repository.
- The "Model (VRM)" card in Settings now also covers PMX.

### Known limitations
- **Android:** tested on the author's phone only. RVC runs on the CPU and is slower than real time on many phones; there is no `index.npy` retrieval, no `.pth` import on the phone and no foreground service yet. Piper voices are limited to Indonesian and English phonemes. The microphone needs an LLM with audio input (`mmproj`).
- **Avatar:** PMX physics is an approximation built from the model's rigid bodies, not a full MMD physics engine, so very heavy models may need the Swing and Damping sliders. VRMA animations do not play on PMX models. Avatar is verified in Chromium and on the author's PC and phone; other browsers and GPUs are untested.
- All limitations of 1.0.0 that are not listed as fixed still apply.

## [1.0.0] - 2026-12-03

First public release. Windows is the primary platform; Linux (CPU and NVIDIA CUDA) is verified on WSL2.

### Added

**Voice assistant**
- Local pipeline: microphone or typed input → LLM (`llama-server` from llama.cpp) → Piper text-to-speech → RVC voice conversion.
- Microphone input with adjustable voice threshold and silence-before-sending delay, a mic on/off button, and "Send now".
- Audio and image input when the model comes with an `mmproj` file.
- Thinking on/off and thinking budget, set per request from the UI.
- "Show text in sync with voice": each sentence is revealed when its audio starts playing.
- Stall and loop detection for LLM replies, with automatic cancel and retry (up to twice), including an LLM health check and restart before retrying.
- Watchdog on speech playback so a slow or silent clip cannot block the conversation.
- Status light that means *ready*: LLM loaded, voices warmed up for all input shapes, and an automatic Piper → RVC self-test passed. Sending is blocked until then (typed text is kept).

**Voices**
- RVC inference through ONNX Runtime with no PyTorch at runtime (ContentVec embedder, Swift pitch, per-voice ONNX model), supporting RVC v2 models and an implementation for v1.
- Voice import from the UI: pick or drag `.pth` (+ `.index`) onto the voice card; it is converted to ONNX automatically, with progress and clear errors.
- Any Piper voice can be the base TTS, so the spoken language is not fixed.
- Voice warm-up on start-up and when switching voices.
- Windows: GPU voice conversion via DirectML (falls back to CPU automatically).

**Models and interface**
- Dropdown model pickers for the LLM, RVC voice and Piper base voice, each with refresh, open-folder and *choose folder* buttons. Folders can be on any drive and are remembered in `data/settings.json`.
- Clear "no model yet" screen explaining how to add one.
- Multilingual UI (English and Indonesian) with drop-in language files in `lang/`, plus light and dark themes. Choices are stored server-side so they survive port changes.
- Redesigned interface with responsive layout.

**Build and packaging**
- One-step, self-contained build: `setup.bat` (Windows) and `setup.sh` (Linux). It downloads uv, `llama-server`, Applio's RVC support files, a Piper voice and a standalone Python; no system Python is needed and the result runs offline.
- Automatic `llama-server` variant selection (CUDA, Vulkan, ROCm or CPU) with `-Llama` / `--llama` to override.
- Automatic RVC embedder export and an end-to-end voice self-test at the end of the build.
- `build/pack.ps1` (Windows) and `build/pack.sh` (Linux): create a clean, shareable engine-only package without LLM or voice models, with leak checks and `SHA256SUMS.txt`.
- `VERSION` file printed by `start.sh` at launch.

**Linux**
- Full Linux and WSL2 support (`setup.sh`, `build/build.sh`, `build/make_tools.sh`, `start.sh`, `app/platform_util.py`).
- Folder picker fallbacks (zenity, kdialog, tkinter).
- `start.sh --no-browser` for WSL2 and headless use.

### Fixed
- Voice folders reached through symlinks (for example from `/mnt/d`) were not detected.
- Reply truncation when thinking consumed the whole token budget.
- Noisy log entries when the browser aborts a request (Stop button).
- Several first-reply stalls caused by voices that were not warmed up yet.

### Known limitations
- **Linux:** AMD (Vulkan/ROCm) llama.cpp variants, native Linux desktops (app-window mode, zenity/kdialog dialogs), aarch64 and GPU voice conversion (`--ort cuda`, experimental) are untested.
- **WSL2:** a physical microphone only works if the Windows browser can see it.
- Importing RVC **v1** voices is implemented but has not been verified with a real v1 model.
- Piper multi-speaker voices always use speaker 0.
- The "Ready: <voice>" text under the pitch control does not update immediately after importing a voice (cosmetic).
- Dragging a `.gguf` file onto the window is not supported yet; use the folder button.
- The first reply after each start is slower while voices warm up (about 40 s on a CPU, much less with a GPU).

[Unreleased]: https://github.com/AdyXSetya/TalkCraft/compare/v2.0.0...HEAD
[2.0.0]: https://github.com/AdyXSetya/TalkCraft/compare/v1.0.0...v2.0.0
[1.0.0]: https://github.com/AdyXSetya/TalkCraft/releases/tag/v1.0.0

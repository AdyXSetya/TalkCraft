# Changelog

All notable changes to TalkCraft are documented here.
The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the project uses [Semantic Versioning](https://semver.org/).

## [Unreleased]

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

[Unreleased]: https://github.com/AdyXSetya/TalkCraft/compare/v1.0.0...HEAD
[1.0.0]: https://github.com/AdyXSetya/TalkCraft/releases/tag/v1.0.0

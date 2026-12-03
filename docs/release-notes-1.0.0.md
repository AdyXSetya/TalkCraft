## TalkCraft 1.0.0 — first public release

A local, private voice assistant: **microphone → LLM → Piper TTS → RVC voice conversion**, all on your own computer. You bring the models; TalkCraft is the engine.

### Highlights
- Fully local after a one-time build; no system Python needed.
- RVC voices through ONNX Runtime (no PyTorch at runtime). Import `.pth` + `.index` straight from the UI.
- Pick LLMs, voices and Piper base voices from any folder on any drive.
- "Ready" light only turns green after the LLM and voices are warmed up and a self-test passes.
- Auto-recovery from stalled or looping replies, text in sync with speech, English and Indonesian UI.

### Platforms
| Platform | Status |
|---|---|
| Windows 10/11 | Released (DirectML GPU voice conversion; llama.cpp CUDA / Vulkan / CPU) |
| Linux CPU | Tested on WSL2 |
| Linux NVIDIA CUDA | Tested on WSL2 (RTX 3050 Laptop 4 GB, ~60 tokens/s with a 2.7 GB model) |
| Linux AMD (Vulkan/ROCm), native desktop, aarch64 | Not tested |

### Get started
Source release: run `setup.bat` (Windows) or `./setup.sh` (Linux/WSL2); it downloads everything it needs. See the [README](https://github.com/AdyXSetya/TalkCraft#quick-start).

License: GPL-3.0-or-later. Full details in the [CHANGELOG](https://github.com/AdyXSetya/TalkCraft/blob/main/CHANGELOG.md).

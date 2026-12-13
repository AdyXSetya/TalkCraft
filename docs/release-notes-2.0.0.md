## TalkCraft 2.0.0: avatar and Android

TalkCraft keeps its local, private pipeline (**microphone → LLM → Piper TTS → RVC voice conversion**) and now adds a face and a pocket version.

### Highlights
- **Android app.** The same pipeline runs offline on an arm64 phone (llama.cpp, Piper through sherpa-onnx, RVC on ONNX Runtime). LLMs, `mmproj`, Piper voices and RVC voices are imported from the phone's UI.
- **3D avatar.** Load your own **VRM** or **PMX (MMD)** models and **VRMA / VMD / BVMD** animations. Lip-sync follows the real speech audio, the AI can pick emotions and poses, animations can have their own music, and PMX models get hair and clothing physics with Swing and Damping sliders.
- **Chat.** Context window setting, automatic summary of old messages, and a "remember media" setting so the AI keeps seeing recent photos and voice messages.
- **Fixes.** Windows `start.bat` errors, the AI forgetting photos right away, full-context failures, PMX blinking and shaking physics.

### Platforms
| Platform | Status |
|---|---|
| Windows 10/11 | Released (DirectML voice conversion; llama.cpp CUDA / Vulkan / CPU) |
| Android 9+ (arm64) | New; tested on the author's phone only |
| Linux CPU / NVIDIA CUDA | Tested on WSL2 |
| Linux AMD, native desktop, aarch64 | Not tested |

### Notes
- Avatar models and animations are not bundled; you add your own and they keep their own licenses.
- On Android the avatar is off by default, RVC runs on the CPU (no `index.npy`) and `.pth` voices must be converted on a PC first.

Upgrading from 1.0.0: run `refresh-dist.bat` (Windows) or build again. License: GPL-3.0-or-later. Full details in the [CHANGELOG](https://github.com/AdyXSetya/TalkCraft/blob/main/CHANGELOG.md).

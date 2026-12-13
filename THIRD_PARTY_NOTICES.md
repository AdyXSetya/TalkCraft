# Third-party software

TalkCraft's own code is licensed under the GPL-3.0-or-later (see [LICENSE](LICENSE)).

**This repository contains none of the software below.** The setup scripts (`setup.bat`, `setup.sh`) download it at build time from its official sources, so each component stays under its own license. Licenses can change between releases and TalkCraft fetches recent versions, so check the project pages for the exact terms of the version you build. This list is informational and is not legal advice.

| Component | Used for | License (as last checked) |
|---|---|---|
| [llama.cpp](https://github.com/ggml-org/llama.cpp) (`llama-server`) | Running the LLM | MIT |
| [Applio](https://github.com/IAHispano/Applio) | RVC support files and the voice-import/export code | MIT, plus Applio's [Terms of Use](https://github.com/IAHispano/Applio/blob/main/TERMS_OF_USE.md) for the official version. Some older forks use a non-commercial MIT variant, so verify the `LICENSE` of the revision you build (`--applio-ref` / `-ApplioRef` pins one). |
| [Piper](https://github.com/OHF-Voice/piper1-gpl) (`piper-tts`) | Base text-to-speech | **GPL-3.0-or-later**; the embedded espeak-ng phonemizer is GPL-3.0 as well |
| Piper voices ([rhasspy/piper-voices](https://huggingface.co/rhasspy/piper-voices)) | Base voices (default `id_ID-news_tts-medium`) | Each voice has its own license in its `MODEL_CARD`. Read it before you redistribute a voice. |
| [ONNX Runtime](https://onnxruntime.ai/) | Running the voice models (with DirectML on Windows) | MIT |
| [PyTorch](https://pytorch.org/) | Build time only: converting RVC voices to ONNX | BSD-3-Clause |
| [uv](https://github.com/astral-sh/uv) and [python-build-standalone](https://github.com/astral-sh/python-build-standalone) | Fetching the private Python runtime | uv: MIT or Apache-2.0; Python: PSF license |
| [three.js](https://threejs.org/) | 3D rendering for the avatar (copy in `app/web/vendor`) | MIT |
| [@pixiv/three-vrm](https://github.com/pixiv/three-vrm) and `three-vrm-animation` | Loading VRM models and VRMA animations (copy in `app/web/vendor`) | MIT |
| [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx) | Piper text-to-speech in the Android app | Apache-2.0 |
| Other Python packages (numpy, soxr, onnx, faiss, scikit-learn, …) | Voice pipeline and tools | Each under its own license; see the `*.dist-info` folders in `runtime/python` and `tools/python` of a build |

Model files you load yourself (LLM `.gguf` files, RVC `.pth` voices) and the RVC support models fetched by Applio (ContentVec, RMVPE and similar) are **not** covered by TalkCraft's license and keep the terms of their authors.

## If you distribute a built package

A package made with `pack.ps1` / `pack.sh` bundles the components above, including GPL-3.0 software (`piper-tts`, espeak-ng) and the Piper base voice. If you share one:

- keep `LICENSE` and this file in the package, and make the corresponding source available (this repository covers TalkCraft; the other projects publish their own);
- check the license of the Piper voice you include;
- do not add LLMs or RVC voices you are not allowed to redistribute (the packaging scripts leave them out by default).

The simplest way to avoid redistribution questions is to publish the source only and let users run the setup script themselves.

- @pixiv/three-vrm-animation 3.3.3 (MIT, pixiv Inc.) — app/web/vendor/three-vrm-animation.module.min.js

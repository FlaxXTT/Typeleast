# Third-party notices

TypeLeast uses or downloads the following work. Each keeps its own licence.

## Shipped inside the release packages

| Component | Where | Licence |
|---|---|---|
| [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx) (`sherpa-onnx-node` and its per-platform packages, including ONNX Runtime) | Windows: `service/node_modules/` | Apache-2.0 |
| [Node.js](https://nodejs.org) (official release binary, checked against nodejs.org's SHA-256 list) | macOS: `TypeLeast.app/Contents/Resources/node/`; Windows: `node\` | MIT (its `LICENSE` is shipped beside the binary) |
| [opencc-js](https://github.com/nk2028/opencc-js) with the [OpenCC](https://github.com/BYVoid/OpenCC) dictionaries (Simplified to Traditional Chinese, 语言变体) | `service/node_modules/opencc-js/`, inside both apps | MIT (opencc-js) and Apache-2.0 (OpenCC dictionaries); both licence files ship with the package |
| jsonc-parser, YAML and smol-toml (local AI Agent configuration parsing) | `service/node_modules/` | MIT, ISC and BSD-3-Clause respectively; each package includes its licence |
| [moss-transcribe.cpp](https://github.com/localai-org/moss-transcribe.cpp) with [ggml](https://github.com/ggml-org/ggml), built from a pinned commit | macOS: `TypeLeast.app/Contents/Resources/service/native/` | MIT (`moss-transcribe.LICENSE` ships beside it) |
| [mlx-audio-swift](https://github.com/Blaizzy/mlx-audio-swift) and [mlx-swift](https://github.com/ml-explore/mlx-swift), including their pinned Swift dependencies and MLX Metal shaders | macOS: `TypeLeast.app/Contents/Resources/service/native/` | MIT for both; their dependencies include Apache-2.0, MIT, and BSD licences. Source licence files ship in `native/mlx-licenses/`. |
| [Engine branding artwork](apps/macos/Resources/EngineLogos/SOURCES.md) | macOS: `TypeLeast.app/Contents/Resources/EngineLogos/` | Original marks from their owners and Lobe Icons (MIT). Source links and the Lobe Icons license ship with the artwork. |
| [NAudio](https://github.com/naudio/NAudio) (`NAudio.WinMM`, `NAudio.Wasapi`, `NAudio.Core`) | Windows app, microphone and system audio capture | MIT |
| [SkiaSharp](https://github.com/mono/SkiaSharp) and [Skia](https://skia.org/) | Windows UI and animations | MIT and BSD-3-Clause, respectively |
| [Microsoft.Data.Sqlite](https://github.com/dotnet/efcore) and [SQLite](https://sqlite.org/copyright.html) | Windows encrypted history database | MIT and public domain, respectively |
| [SenseVoice Small](https://github.com/FunAudioLLM/SenseVoice), [sherpa-onnx INT8 export](https://huggingface.co/csukuangfj/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17) and [Silero VAD](https://github.com/snakers4/silero-vad) | Windows `bundled-models\` | Publisher's model terms and MIT, respectively. Both license files ship in `bundled-models\`. |
| .NET runtime (self-contained Windows build) | Windows app | MIT |
| [Inter](https://github.com/rsms/inter) 4.1 (Regular, Medium, SemiBold, Bold) and Inter Display (Regular, SemiBold, Bold) | Windows app, interface font (embedded in `TypeLeast.exe`) | SIL Open Font License 1.1 (`licenses\Inter-OFL.txt`) |
| [Prompt](https://github.com/google/fonts/tree/main/ofl/prompt) (Regular, Medium, SemiBold, Bold) | macOS interface headings, in `Resources/Fonts/` | SIL Open Font License 1.1 (`Resources/Fonts/OFL.txt`) |
| [Goeist Serif](https://github.com/shadcn-labs/goeist-font/releases/tag/v0.1.0) (Regular) | Home Rhythm readout, in `Resources/Fonts/` | SIL Open Font License 1.1 (`Resources/Fonts/OFL-GoeistSerif.txt`) |
| [Noto Sans SC](https://github.com/notofonts/noto-cjk) (Regular, Medium, Bold), subset to GB2312 plus punctuation and the app's own text | Windows app, Chinese interface font (embedded in `TypeLeast.exe`); other characters use Microsoft YaHei UI. Both fonts are modified: wider character spacing (+0.03 em Inter, +0.01 em Inter Display, +0.06 em Noto Sans SC) and renamed "TypeLeast Inter", "TypeLeast Inter Display" and "TypeLeast Noto Sans SC" | SIL Open Font License 1.1 (`licenses\NotoSansSC-OFL.txt`) |
| [Libre Caslon Text](https://github.com/google/fonts/tree/main/ofl/librecaslontext) | Windows voice capsule captions | SIL Open Font License 1.1 (`licenses\LibreCaslonText-OFL.txt`) |
| Microsoft Visual C++ runtime (`vcruntime140.dll`, `vcruntime140_1.dll`, `msvcp140.dll`) | Windows: next to the sherpa-onnx DLLs | Microsoft Visual C++ Redistributable licence |

## Optional Windows acceleration packs

| Pack | Components |
|---|---|
| CUDA | [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx), [ONNX Runtime](https://github.com/microsoft/onnxruntime), and [NVIDIA CUDA 12](https://docs.nvidia.com/cuda/archive/12.9.1/pdf/EULA.pdf) and [cuDNN 9](https://docs.nvidia.com/cudnn/reference/eula/) redistributables |
| AMD DirectML | sherpa-onnx rebuilt against [ONNX Runtime](https://github.com/microsoft/onnxruntime) with [Microsoft DirectML](https://github.com/microsoft/DirectML) |
| Intel OpenVINO / DirectML | DirectML backend plus sherpa-onnx rebuilt for the [OpenVINO execution provider](https://onnxruntime.ai/docs/execution-providers/OpenVINO-ExecutionProvider.html), with the [Intel OpenVINO runtime](https://github.com/openvinotoolkit/openvino) |

Each component retains its own license. The versions, upstream package checksums, and source used for the Sherpa rebuild are in [package-asr-runtimes.ps1](apps/windows/package-asr-runtimes.ps1).

## Optional models downloaded by the app on request

| Model | Source | Notes |
|---|---|---|
| Fun-ASR-Nano MLX BF16 (macOS) | [mlx-community/Fun-ASR-Nano-2512](https://huggingface.co/mlx-community/Fun-ASR-Nano-2512) | Optional download; see the upstream model licence. |
| Qwen3-ASR 0.6B and 1.7B MLX BF16 (macOS) | [Qwen3-ASR](https://github.com/QwenLM/Qwen3-ASR), [0.6B MLX](https://huggingface.co/mlx-community/Qwen3-ASR-0.6B-bf16), [1.7B MLX](https://huggingface.co/mlx-community/Qwen3-ASR-1.7B-bf16) | Optional downloads; Apache-2.0 according to the upstream model cards. |
| FireRedASR2 CTC, int8 ONNX export | [FireRedTeam/FireRedASR2-AED](https://huggingface.co/FireRedTeam/FireRedASR2-AED), [sherpa-onnx export](https://huggingface.co/csukuangfj2/sherpa-onnx-fire-red-asr2-ctc-zh_en-int8-2026-02-25) | Optional; Apache-2.0 according to the upstream model card. Only the CTC branch is used. |
| MOSS-Transcribe-Diarize 0.9B, q5_0 GGUF export (optional download, macOS) | [OpenMOSS/MOSS-Transcribe-Diarize](https://github.com/OpenMOSS/MOSS-Transcribe-Diarize), [GGUF export](https://huggingface.co/mudler/moss-transcribe.cpp-gguf) | Apache-2.0 |
| Fun-ASR-Nano, int8 ONNX export | [FunAudioLLM/Fun-ASR-Nano-2512](https://huggingface.co/FunAudioLLM/Fun-ASR-Nano-2512), [sherpa-onnx export](https://huggingface.co/csukuangfj/sherpa-onnx-funasr-nano-int8-2025-12-30) | Optional; Apache-2.0 according to the upstream model card. |
| Qwen3-ASR-0.6B, int8 ONNX export | [Qwen/Qwen3-ASR-0.6B](https://huggingface.co/Qwen/Qwen3-ASR-0.6B), [sherpa-onnx export](https://huggingface.co/csukuangfj2/sherpa-onnx-qwen3-asr-0.6B-int8-2026-03-25) | Optional; Apache-2.0 according to the upstream model card. |

Downloads and model activation verify file sizes and SHA-256. Fixed revisions,
checksums, upstream licence links and export links are listed in
`service/lib/models.js` and `service/lib/asr-catalog.json`. The smoke test uses a
short public `test_wavs/1.wav` example from the pinned FireRed export; test audio
is downloaded only for validation and is not shipped in the apps.

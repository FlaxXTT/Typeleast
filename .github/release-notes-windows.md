# TypeLeast 2.1.68 for Windows 11 x64

<!-- typeleast-update:zh -->
- 录音与识别可靠性：单次录音上限升级为 30 分钟（`1800s`），新增连续 120 秒静音自动结束（跳过整理、不覆盖剪贴板、仅在历史保留原文）；豆包离线识别支持 150 秒自动分段与断网退避重连，按错误码明确提示并支持保留失败录音。
- 历史与整理体验：修复待整理（`PendingCleanup`）记录隐藏重试按钮的问题，支持纯原文重新整理与导出历史为 JSON；新增公式格式切换（默认 Unicode 数学符号，可选 LaTeX 源码）；支持主模型不可用或限流时自动切换其他已配置服务商。
- 功能对齐 macOS `v2.1.68`：「技能与 MCP」转盘支持分页（解除 16 条截断）、离开外圈解锁 MCP、破损引用「来源不可用」标记、胶囊错误提示与请求队列；`Prompts` 页升级为内置 `prompts.chat` MCP 浏览器；新增选区优化（有选区按听写键原地重构，含终端防护）；会议转写支持导出 Markdown 与 SRT。
- 隐私与界面：上下文读取增加可编辑控件角色与只读属性过滤；修复悬浮胶囊进度与重连文案不显示的问题；新增无敏感信息泄露的 `--agent-check` 命令行自检入口。
<!-- /typeleast-update -->

<!-- typeleast-update:en -->
- Recording & ASR reliability: Raised the single-recording cap to 30 minutes (`1800s`) and added 120s prolonged-silence auto-stop (skips LLM cleanup, preserves clipboard, stores raw text in History only). Added 150s Doubao offline segmentation, retry backoff with offline detection, structured error codes, and optional failed-audio retention.
- History & cleanup: Fixed hidden retry buttons on `PendingCleanup` entries, enabled raw-text re-polish and History JSON export, added `FormulaFormat` (`unicode` default / `latex`), and enabled automatic failover across other configured LLM providers.
- Parity with macOS `v2.1.68`: `Skills & MCP` wheel pagination (no 16-item cap), outer-ring MCP unlock, `Source unavailable` badges, capsule invoke errors, and request queueing; full built-in `prompts.chat` MCP browser; in-place selection refinement (`task: "refine"`) with terminal safety; Markdown and SRT meeting export.
- Privacy & diagnostics: Added editable control-type and read-only filtering to field context reads; fixed `RecordingBar` discarding live progress/retry captions; added secret-free `--agent-check` CLI diagnostics.
<!-- /typeleast-update -->

需要 Windows 11 x64（内部版本 22000 或更高）。运行 Setup 进行当前用户安装，或解压 Portable 后打开 `TypeLeast.exe`。NVIDIA、AMD 和 Intel 加速包可在应用的模型设置中按需下载。`SHA256SUMS.txt` 提供五个下载包的校验值。

Windows 11 x64 build 22000 or later is required. Use Setup for a per-user install, or extract Portable and open `TypeLeast.exe`. Download the optional NVIDIA, AMD, or Intel runtime from model settings. `SHA256SUMS.txt` contains checksums for the five packages.

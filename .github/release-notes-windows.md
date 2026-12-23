# TypeLeast 2.1.69 for Windows 11 x64

<!-- typeleast-update:zh -->
- 录音与识别可靠性：单次录音上限升级为 30 分钟（`1800s`），新增连续 120 秒静音自动结束（跳过整理、不覆盖剪贴板、仅在历史保留原文）；豆包离线识别支持 150 秒自动分段与断网退避重连，按错误码明确提示并支持保留失败录音。
- 动效与界面重构：录音悬浮条（`RecordingBar`）与休息语音条（`IdleBar`）改用固定透明画布避免逐帧 `MoveWindow` 与 GPU FBO 重建，静态结果态自动停止渲染循环、拓宽胶囊标签裁切宽度；撤销提示条（`LearnedToast`）改为跟随鼠标所在屏幕并按物理像素定位；首页启动遮罩适配深色模式并修复快速切主题时的残影叠加；精简设置页与提示词页冗余文案。
- 历史、整理与功能对齐：修复待整理记录隐藏重试按钮的问题，支持纯原文重新整理、导出历史为 JSON、公式格式切换（Unicode / LaTeX）与备用整理模型自动切换；「技能与 MCP」转盘支持分页、离开外圈解锁 MCP、破损引用标记、胶囊错误提示与请求队列；内置 `prompts.chat` MCP 浏览器、选区原地精修与会议 Markdown/SRT 导出。
- 隐私与诊断：上下文读取增加可编辑控件与只读属性过滤；并发槽位等待改用事件唤醒（零轮询）；新增零密钥泄露的 `--agent-check` 命令行自检入口。
<!-- /typeleast-update -->

<!-- typeleast-update:en -->
- Recording & ASR reliability: Raised the single-recording cap to 30 minutes (`1800s`) and added 120s prolonged-silence auto-stop (skips LLM cleanup, preserves clipboard, stores raw text in History only). Added 150s Doubao offline segmentation, retry backoff with offline detection, structured error codes, and optional failed-audio retention.
- Motion & UI upgrades: Fixed-canvas rendering for `RecordingBar` and `IdleBar` (eliminating per-frame `MoveWindow` and GPU FBO rebuilds), automatic render-loop stop on settled static results, wider capsule badge clipping, active-monitor DPI positioning for `LearnedToast`, Dark Mode adaptive startup reveal without rapid-theme-switch ghosting, and cleaner Settings/Prompts copy.
- History, cleanup & parity: Fixed hidden retry buttons on `PendingCleanup` entries, enabled raw-text re-polish, History JSON export, `FormulaFormat` (`unicode` / `latex`), and automatic LLM provider failover; `Skills & MCP` wheel pagination, outer-ring unlock, `Source unavailable` badges, capsule errors, and queueing; built-in `prompts.chat` MCP browser, in-place selection refinement, and Markdown/SRT meeting export.
- Privacy & diagnostics: Added editable control-type and read-only filtering to field context reads, replaced 50ms slot polling with event wakeup, and added secret-free `--agent-check` CLI diagnostics.
<!-- /typeleast-update -->

需要 Windows 11 x64（内部版本 22000 或更高）。运行 Setup 进行当前用户安装，或解压 Portable 后打开 `TypeLeast.exe`。NVIDIA、AMD 和 Intel 加速包可在应用的模型设置中按需下载。`SHA256SUMS.txt` 提供五个下载包的校验值。

Windows 11 x64 build 22000 or later is required. Use Setup for a per-user install, or extract Portable and open `TypeLeast.exe`. Download the optional NVIDIA, AMD, or Intel runtime from model settings. `SHA256SUMS.txt` contains checksums for the five packages.

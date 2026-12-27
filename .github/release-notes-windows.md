# TypeLeast 2.1.70 for Windows 11 x64

<!-- typeleast-update:zh -->
- 修复断网录音、恢复网络后可能插入 effort_basis 等内部字段的问题。
- 主模型连接失败时先重连一次，再切换到备用模型；模型只返回内部内容时不再插入，原话保留在历史记录。
<!-- /typeleast-update -->

<!-- typeleast-update:en -->
- Fixed internal fields such as effort_basis being inserted when the network returned after an offline recording.
- Retries the main model once before using a backup. Unusable model replies are never inserted; your words stay in History.
<!-- /typeleast-update -->

需要 Windows 11 x64（内部版本 22000 或更高）。运行 Setup 进行当前用户安装，或解压 Portable 后打开 `TypeLeast.exe`。NVIDIA、AMD 和 Intel 加速包可在应用的模型设置中按需下载。`SHA256SUMS.txt` 提供五个下载包的校验值。

Windows 11 x64 build 22000 or later is required. Use Setup for a per-user install, or extract Portable and open `TypeLeast.exe`. Download the optional NVIDIA, AMD, or Intel runtime from model settings. `SHA256SUMS.txt` contains checksums for the five packages.

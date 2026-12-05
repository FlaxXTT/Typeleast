# TypeLeast 2.1.51 for Windows 11 x64

<!-- typeleast-update:zh -->
- 修复听写临时粘贴会残留到 Windows 剪贴板历史（`Win + V`）与云剪贴板的问题：写入与恢复临时剪贴板时附加 `ExcludeClipboardContentFromMonitorProcessing`、`CanIncludeInClipboardHistory` 与 `CanUploadToCloudClipboard` 排除标记。
- 清理已废弃的隐藏用户画像（`/profile`）及无引用死代码。
<!-- /typeleast-update -->

<!-- typeleast-update:en -->
- Fixed temporary dictation pastes appearing in Windows Clipboard History (`Win + V`) and Cloud Clipboard by stamping `ExcludeClipboardContentFromMonitorProcessing`, `CanIncludeInClipboardHistory`, and `CanUploadToCloudClipboard` exclusion formats.
- Removed unused hidden work-profile (`/profile`) and dead code.
<!-- /typeleast-update -->

需要 Windows 11 x64（内部版本 22000 或更高）。运行 Setup 进行当前用户安装，或解压 Portable 后打开 `TypeLeast.exe`。NVIDIA、AMD 和 Intel 加速包可在应用的模型设置中按需下载。`SHA256SUMS.txt` 提供五个下载包的校验值。

Windows 11 x64 build 22000 or later is required. Use Setup for a per-user install, or extract Portable and open `TypeLeast.exe`. Download the optional NVIDIA, AMD, or Intel runtime from model settings. `SHA256SUMS.txt` contains checksums for the five packages.

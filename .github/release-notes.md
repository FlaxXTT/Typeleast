TypeLeast：按一下，说话。再按一下，文字写到光标处。

## 本次更新 / What is new

<!-- typeleast-update:zh -->
- 录音按下即唤起：修复 `AppleFnUsageType` 读取 `com.apple.HIToolbox` 偏好域的问题（省去 250 ms 无效等待），并在按下 `Fn` 时立即唤起胶囊与音频采集；若继续按下 `Fn + Space`、`Fn + Left Shift` 或其他 `Fn` 组合键，将自动静默取消并无缝切回组合键。
- 录音胶囊全流程丝滑动画：升级为 120 Hz ProMotion VSync 同步（`CADisplayLink`）与固定 `RGBA8Uint` 渲染画布，消除缩放重分配、离屏图层和无效阴影重算；将 `AVAudioEngine` 停止、蓝牙静音恢复与录音加密写盘全部移出主线程。
- 新增专有名词官方英文标注与公式智能渲染：中文口述提及外文专有名词（如品牌、模型、机构、定理等）时在首次出现处括号标注官方英文名；口述数学、物理、化学、统计及复杂度公式时按当前对话框自动输出标准 LaTeX（`$...$` / `$$...$$`）或纯文本 Unicode 数学符号，全链路保护不被后处理和审校破坏。
<!-- /typeleast-update -->

<!-- typeleast-update:en -->
- Instant Fn press-to-record wake-up: fixed `AppleFnUsageType` lookup against `com.apple.HIToolbox` (eliminating the 250 ms wait) and started capsule presentation and microphone open immediately on `Fn` key-down, while silently cancelling when an `Fn` chord (`Fn + Space`, `Fn + Left Shift`, etc.) is completed.
- Smooth full-lifecycle capsule motion: switched to VSync-aligned 120 Hz `CADisplayLink`, a fixed `RGBA8Uint` drawing canvas, direct alpha handoff, and off-main-thread `AVAudioEngine` teardown, output muting, and encrypted WAV persistence.
- Smart proper-noun & formula notation: appends official English names in parentheses on first mention of localized proper nouns, and renders spoken math, physics, chemistry, statistics, and complexity formulas as standard LaTeX (`$...$` / `$$...$$`) or clean Unicode math matched to the active app, preserved through post-processing and review.
<!-- /typeleast-update -->

## 安装 / Installation

仅支持 macOS 14 及以上的 Apple 芯片 Mac。语音模型单独下载。Windows 11 x64 通过独立的 Windows 发布页更新。

本版继续使用固定自签发布证书，尚无 Apple 公证。若仍在使用 2.1.6 或更早的签名身份，请直接下载安装，建立固定发布签名基线。

Requires macOS 14 or later on Apple silicon. Speech models are downloaded separately. Windows 11 x64 updates are available through the separate Windows release.

This release retains the persistent self-signed publisher certificate and is not notarized by Apple. If you still use the signing identity from 2.1.6 or earlier, install directly to establish the publisher-signed baseline.

## Touch ID 迁移 / Touch ID migration

如需迁移旧钥匙串凭据，先退出 TypeLeast，再在终端运行下方命令（默认安装路径）。如果 macOS 要求旧授权，请在系统窗口逐项确认，最后用 Touch ID 验证新钥匙串。成功后重新打开应用，按指纹解锁即可读取原有加密历史和 API Key。

To migrate existing credentials, quit TypeLeast and run this command from Terminal (for the default install path). Approve any legacy requests in the macOS dialogs, then use Touch ID to verify the new Keychain. Reopen the app and use Touch ID to unlock your encrypted history and saved API keys.

```sh
/Applications/TypeLeast.app/Contents/MacOS/TypeLeast --migrate-keychain-to-touch-id --allow-each-legacy-authorization
```

[完整记录](https://github.com/FlaxXTT/Typeleast/blob/main/CHANGELOG.md) · [代码签名政策](https://github.com/FlaxXTT/Typeleast/blob/main/docs/CODE_SIGNING_POLICY.md)

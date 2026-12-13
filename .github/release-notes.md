TypeLeast：按一下，说话。再按一下，文字写到光标处。

## 本次更新 / What is new

<!-- typeleast-update:zh -->
- 紧急修复 2.1.54 中 `Recorder.finishDetached()` 提前清空 PCM 缓冲区，导致豆包实时流式识别（Doubao Live ASR）收尾一直等待直至 60 秒超时卡死的问题。
- 优化中文数字规范：口述的数值、数量、序号与列举编号优先统一输出阿拉伯数字（`1、2、3` / `1. 2. 3.`），不再输出中文“一、二、三”（仅成语与惯用词保留汉字），并同步放行 DeepSeek 二次审校。
- 包含 2.1.54 全部优化：Fn 按下即唤起录音、120 Hz 丝滑胶囊全流程动画、专有名词官方英文标注与目标对话框自适应 LaTeX/Unicode 公式渲染。
<!-- /typeleast-update -->

<!-- typeleast-update:en -->
- Hotfix for 2.1.54 where `Recorder.finishDetached()` cleared the PCM buffer before `DoubaoLiveAudio` drained the final packet, causing live streaming ASR to stall until its 60-second timeout.
- Normalized Chinese spoken numbers, quantities, and enumerations to Arabic numerals (`1, 2, 3` / `1. 2. 3.`) while keeping Chinese characters only in fixed idioms and set phrases.
- Includes all 2.1.54 improvements: instant Fn press-to-record wake-up, 120 Hz smooth capsule motion, and smart proper-noun & formula notation.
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

TypeLeast：按一下，说话。再按一下，文字写到光标处。

## 本次更新 / What is new

<!-- typeleast-update:zh -->
- 新增「公式格式」设置项（位于「设置 › 听写 › 整理选项」）：默认选中 **Unicode 符号**（直接输出 `Δt`、`E = mc²`、`x₁² + x₂²`、`α ≤ β`、`∂f/∂t`、`CO₂` 等所见即所得特殊字符，并内置确定性兜底转换），也可一键切换为 **LaTeX 源码**（统一输出 `$...$` / `$$...$$`）。修改即时生效，选定哪个格式就严格只用那个格式，不做自动猜测切换。
- 保留 2.1.55 全部修复与优化：Fn 按下即唤起录音、120 Hz 丝滑胶囊动画、豆包实时流式识别稳定秒出字、专有名词官方英文标注与阿拉伯数字规范。
<!-- /typeleast-update -->

<!-- typeleast-update:en -->
- Added a **Formula format** setting under Settings › Dictation › Cleanup options: defaults to **Unicode** (paste-ready `Δt`, `E = mc²`, `x₁² + x₂²`, `α ≤ β`, `∂f/∂t`, `CO₂` with deterministic safety-net conversion) and can be switched anytime to **LaTeX** (`$...$` / `$$...$$`). Takes effect immediately and strictly follows the selected format without heuristic switching.
- Includes all 2.1.55 improvements: instant Fn wake-up, 120 Hz smooth capsule animation, live streaming ASR stability, proper-noun English annotations, and Arabic numeral normalization.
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

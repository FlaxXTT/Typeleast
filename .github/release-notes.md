TypeLeast：按一下，说话。再按一下，文字写到光标处。

## 本次更新 / What is new

<!-- typeleast-update:zh -->
- 单次录音上限升级为 30 分钟（1800 秒），并新增旧版 `600s` 自动迁移；客户端 WAV / 拼写回查上限与服务端 `secureHandler` 加密信封上限同步放开，修复 16 分钟以上（含 30 分钟）本地 ASR 返回 HTTP `403` 的问题。
- 新增长时间静音自动结束（连续 2 分钟无有效语音，抗瞬时杂音误触）：自动结束时跳过整理、不粘贴、不覆盖剪贴板，仅在历史保留原文并支持后续一键「重新整理」。
- 优化悬浮胶囊与断网交互：警告/断网/静音结束提示按文案动态扩宽（最高 `340px`）、停留 `3.2s` 并显示真实原因；统一断网耗尽后的 `offline` 判定与整理失败中文提示，修复断网重整覆盖历史原文、30 分钟上限中英混杂及零字节静音提示问题。
<!-- /typeleast-update -->

<!-- typeleast-update:en -->
- Upgraded single-recording limit to 30 minutes (1800 s) with automatic migration from legacy `600s`; aligned client WAV/spelling limits and the local service `secureHandler` envelope ceiling to fix HTTP `403` failures on 16+ minute (including 30-minute) local ASR recordings.
- Added prolonged-silence auto-stop (2 minutes of continuous silence with transient-click filtering): skips LLM cleanup, does not paste or touch the clipboard, saves raw transcript only in History (with one-click re-polish), and omits blank rows when nothing was spoken.
- Improved capsule & offline UX: warning/offline/silence-stop pills expand up to `340px`, stay visible for `3.2s`, and display actual reasons instead of a generic `"Error"`; keeps `"offline"` classification consistent after retries, humanizes cleanup errors, preserves existing raw History text on failed offline re-polish, and fixes the 30-minute cap and zero-byte silence notices.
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

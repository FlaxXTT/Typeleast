TypeLeast：按一下，说话。再按一下，文字写到光标处。

## 本次更新 / What is new

<!-- typeleast-update:zh -->
- 整理完的文字立即插入，不再先等约 0.6 秒的收尾动画。
- 录音中途切换或断开麦克风时，自动接上可用的麦克风，已录内容不再丢失。
- 在 Chrome、Edge、Firefox 等浏览器中，按下 Fn 就开始录音。
- 修复结束录音时胶囊卡顿；按 Esc 取消时胶囊立刻停住并快速消失。
<!-- /typeleast-update -->

<!-- typeleast-update:en -->
- Finished text is inserted at once instead of waiting about 0.6 seconds for the closing animation.
- Switching or unplugging the microphone while recording moves to one that works and keeps what you already said.
- In Chrome, Edge, Firefox and similar browsers, recording starts as soon as Fn is pressed.
- Fixed the capsule stuttering when a recording ends. Pressing Esc now stops and clears it at once.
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

TypeLeast：按一下，说话。再按一下，文字写到光标处。

## 本次更新 / What is new

<!-- typeleast-update:zh -->
- 修复断网录音、恢复网络后可能插入 effort_basis 等内部字段的问题。
- 主模型连接失败时先重连一次，再切换到备用模型；模型只返回内部内容时不再插入，原话保留在历史记录。
- 中文界面的导航、按钮和设置项改用简短英文，说明和报错仍为中文。
- 设置、提示词和历史页对齐与显示优化；会议页直接给出下一步；历史中标出由备用模型整理的记录。
<!-- /typeleast-update -->

<!-- typeleast-update:en -->
- Fixed internal fields such as effort_basis being inserted when the network returned after an offline recording.
- Retries the main model once before using a backup. Unusable model replies are never inserted; your words stay in History.
- The Chinese interface now uses short English labels for navigation, buttons and settings. Help and errors stay in Chinese.
- Cleaner alignment in Settings, Prompts and History, a direct setup step for meetings, and a badge for backup-model results.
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

TypeLeast：按一下，说话。再按一下，文字写到光标处。

## 本次更新 / What is new

<!-- typeleast-update:zh -->
- 普通听写和历史重整统一使用你选定的主模型。一句话也会先判断你想表达什么，再按原话里的细节成稿；分段和列项取决于内容。
- 定稿前从读者角度核对请求、疑问、改口和条件归属，保留明确要求照录的重复。macOS 设置中的「听写整理提示词」适用于所有长度。
- 修复临时粘贴与复制选区相遇时的剪贴板恢复问题，保留你在粘贴期间新复制的内容。
<!-- /typeleast-update -->

<!-- typeleast-update:en -->
- New dictations and history retries use your selected cleanup model at every length. The editor works from your intended message and its supporting details, using paragraphs or lists when the content calls for them.
- Before delivery, the editor checks who is being asked to act, which conditions apply, and which questions are still open. It preserves intentional repetition. One dictation prompt in macOS Settings now applies to all lengths.
- Fixed clipboard restoration when temporary paste overlaps with copying a selection. Content you copy during a paste is preserved.
<!-- /typeleast-update -->

## 安装 / Installation

仅支持 macOS 14 及以上的 Apple 芯片 Mac。语音模型单独下载，Windows 与 Intel 版不再更新。

本版继续使用固定自签发布证书，尚无 Apple 公证。若仍在使用 2.1.6 或更早的签名身份，请直接下载安装，建立固定发布签名基线。

Requires macOS 14 or later on Apple silicon. Speech models are downloaded separately. Windows and Intel releases remain at their previous versions.

This release retains the persistent self-signed publisher certificate and is not notarized by Apple. If you still use the signing identity from 2.1.6 or earlier, install directly to establish the publisher-signed baseline.

## Touch ID 迁移 / Touch ID migration

如需迁移旧钥匙串凭据，先退出 TypeLeast，再在终端运行下方命令（默认安装路径）。如果 macOS 要求旧授权，请在系统窗口逐项确认，最后用 Touch ID 验证新钥匙串。成功后重新打开应用，按指纹解锁即可读取原有加密历史和 API Key。

To migrate existing credentials, quit TypeLeast and run this command from Terminal (for the default install path). Approve any legacy requests in the macOS dialogs, then use Touch ID to verify the new Keychain. Reopen the app and use Touch ID to unlock your encrypted history and saved API keys.

```sh
/Applications/TypeLeast.app/Contents/MacOS/TypeLeast --migrate-keychain-to-touch-id --allow-each-legacy-authorization
```

[完整记录](https://github.com/FlaxXTT/Typeleast/blob/main/CHANGELOG.md) · [代码签名政策](https://github.com/FlaxXTT/Typeleast/blob/main/docs/CODE_SIGNING_POLICY.md)

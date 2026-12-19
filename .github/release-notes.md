TypeLeast：按一下，说话。再按一下，文字写到光标处。

## 本次更新 / What is new

<!-- typeleast-update:zh -->
- 内置原版 `reframe` Skill：开箱即用，在 Skill 列表与快捷轮盘中选取即可直接粘贴到当前输入框，无需额外下载或配置。
- 全应用选中文本原地精修：选中任意一段话后直接按一次 `Fn`（不说话），开启思考模式对用词与表述做高忠实度精修并原地替换选区，无弹窗卡片；未选中文本时保持正常口述。
- 细节修复：区分口述改口与「把 A 换成 B」替换请求，不再误删被替换词；恢复翻译模式与提示词模式的原生波浪思考胶囊。
<!-- /typeleast-update -->

<!-- typeleast-update:en -->
- Built-in `reframe` Skill: ships ready to use in the Skill Library and radial wheel, pasting the original `reframe` prompt straight into the active input box with zero setup.
- In-place selection refinement across all apps: select any passage and tap `Fn` (no speaking) to sharpen wording and clarity with thinking mode enabled and replace the selection directly in place; without a selection, `Fn` behaves as normal dictation.
- Fixes: distinguishes spoken self-correction from content replacement requests ("replace A with B") so the replaced word is preserved; restores the native wave thinking capsule for Translation and Prompt modes.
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

TypeLeast：按一下，说话。再按一下，文字写到光标处。

## 本次更新 / What is new

<!-- typeleast-update:zh -->
- Skill 选取多色区分：快捷轮盘的内环分类、外环相邻 Skill 以及 Skill 列表页勾选均按分类与槽位自适应配色，展开外环时内环父分组同步保留浅色高亮，告别清一色蓝色。
- 浏览器选区精修修复：Chrome / Edge / Arc / Firefox 等浏览器在 🌐 设为「无操作」时选中文本按 `Fn` 稳定触发原地精修，不再抢先开麦。
- 第三方模型兼容性增强：选区精修遇到不支持思考参数的第三方/非推理模型时自动降级重试，减少误失败。
<!-- /typeleast-update -->

<!-- typeleast-update:en -->
- Distinct Skill selection colors: the radial wheel's inner categories, outer Skill slots, and Skill Library rows now use an adaptive multi-color palette with parent-folder highlight preservation instead of uniform blue.
- Browser selection refine fix: pressing `Fn` with selected text in Chrome, Edge, Arc, or Firefox (with macOS Globe key set to Do Nothing) now reliably triggers in-place refinement without prematurely opening the microphone.
- Third-party model resilience: selection refinement gracefully retries without the thinking parameter if a non-DeepSeek provider rejects it with HTTP 400.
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

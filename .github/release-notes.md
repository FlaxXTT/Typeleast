TypeLeast：按一下，说话。再按一下，文字写到光标处。

## 本次更新 / What is new

<!-- typeleast-update:zh -->
- 听写上下文架构优化：光标上下文与应用标识移入用户消息 JSON（`editor_context`），与系统指令隔离；macOS 仅从真实文本输入控件采集光标上下文；移除硬规则闸门并将公式/专名/数字提示词统一改为正向表述。
- 修复 DeepSeek 思考能力缓存过期后默认漏发 `thinking: { type: "disabled" }` 导致暗中开启思考、短句延迟异常升高的 Bug。
- macOS 历史页新增 **「导出 JSON」** 按钮，可一键将已解锁的历史记录导出为格式化 JSON 文件。
<!-- /typeleast-update -->

<!-- typeleast-update:en -->
- Cleaner dictation context separation: cursor context and application metadata now travel in the user message JSON (`editor_context`) instead of the system prompt; macOS restricts cursor-context capture to real text input controls; notation prompts are now phrased positively without rigid fidelity-gate fallbacks.
- Fixed a bug where an expired DeepSeek thinking-capability cache sent `thinkingMode: "default"` and dropped `thinking: { type: "disabled" }`, unintentionally enabling thinking on short dictations.
- Added an **Export JSON** button to the macOS History toolbar for exporting unlocked dictation history as formatted JSON.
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

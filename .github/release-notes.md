TypeLeast：按一下，说话。再按一下，文字写到光标处。

## 本次更新 / What is new

<!-- typeleast-update:zh -->
- 升级 Harness EQ 嗅探与原地更新：再次扫描可自动发现已被用户修改的既有 Skill 与 MCP（列表标记「可更新」），确认后原地更新内容与配置、不产生重复条目，并保留原有分类与命名。
- 扩展跨 Agent 嗅探范围：新增自动发现 **Antigravity**、**Cursor**、**Windsurf**、**Gemini CLI**、**Zed** 与 **DeepSeek Harness** 中的新 Skill 与 MCP 配置并一键纳入 Harness EQ。
<!-- /typeleast-update -->

<!-- typeleast-update:en -->
- Upgraded Harness EQ discovery & in-place updates: re-scanning now detects modified Skills and MCPs at existing paths (badged as updatable) and refreshes them in-place without duplicates while preserving categories and names.
- Expanded cross-agent discovery to automatically detect new Skills and MCPs from Antigravity, Cursor, Windsurf, Gemini CLI, Zed, and DeepSeek Harness.
<!-- /typeleast-update -->

## 安装 / Installation

此版本支持 macOS 14 及以上的 Apple 芯片 Mac，语音模型单独下载。Windows 11 x64 独立发布。[Windows 下载](https://github.com/FlaxXTT/Typeleast/releases/tag/windows-v2.1.31)

本版继续使用固定自签发布证书，尚无 Apple 公证。若仍在使用 2.1.6 或更早的签名身份，请直接下载安装，建立固定发布签名基线。

This release requires macOS 14 or later on Apple silicon. Speech models are downloaded separately. Windows 11 x64 has its own release. [Windows download](https://github.com/FlaxXTT/Typeleast/releases/tag/windows-v2.1.31)

This release retains the persistent self-signed publisher certificate and is not notarized by Apple. If you still use the signing identity from 2.1.6 or earlier, install directly to establish the publisher-signed baseline.

## Touch ID 迁移 / Touch ID migration

如需迁移旧钥匙串凭据，先退出 TypeLeast，再在终端运行下方命令（默认安装路径）。如果 macOS 要求旧授权，请在系统窗口逐项确认，最后用 Touch ID 验证新钥匙串。成功后重新打开应用，按指纹解锁即可读取原有加密历史和 API Key。

To migrate existing credentials, quit TypeLeast and run this command from Terminal (for the default install path). Approve any legacy requests in the macOS dialogs, then use Touch ID to verify the new Keychain. Reopen the app and use Touch ID to unlock your encrypted history and saved API keys.

```sh
/Applications/TypeLeast.app/Contents/MacOS/TypeLeast --migrate-keychain-to-touch-id --allow-each-legacy-authorization
```

[完整记录](https://github.com/FlaxXTT/Typeleast/blob/main/CHANGELOG.md) · [代码签名政策](https://github.com/FlaxXTT/Typeleast/blob/main/docs/CODE_SIGNING_POLICY.md)

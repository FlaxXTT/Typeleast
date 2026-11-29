TypeLeast：按一下，说话。再按一下，文字写到光标处。

## 本次更新 / What is new

<!-- typeleast-update:zh -->
- 升级 0ms 确定性路由：补齐口语隐式自纠识别，消除「就算了吧」「第一次…最后结果」「方案不对」等关键词假阳性，并自动升档紧凑多点列举短句。
- 新增 5 维清洁度「极简短句 0 元本地直出」（支持 15–25 字干净单句免调云端 0ms 输出），云端主模型未配置小模型时合并 `brief` 至统一自适应精排。
- 新增 Agent 工具 Effort 轻提示：在 Antigravity、OpenCode、Claude Code、ChatGPT、Codex、Cursor 等 AI 工具中听写结束时，在语音胶囊末尾以简短英文提示推荐强度（如 `Effort · High`、`Effort · Ultra Fast`）。
<!-- /typeleast-update -->

<!-- typeleast-update:en -->
- Upgraded 0ms deterministic routing: added spoken implicit self-correction detection, eliminated idiomatic/evaluative false positives, and escalated compact multi-item list utterances.
- Added 5-signal cleanliness gating for zero-cost local direct output on clean short sentences (up to 25 units) and unified cloud primary `brief` traffic into adaptive full cleanup when no small model is configured.
- Added concise English Effort hints (`Effort · Ultra Fast` through `Effort · Ultra`) at the end of the voice capsule when dictating into AI agent tools such as Antigravity, OpenCode, Claude Code, ChatGPT, Codex, and Cursor.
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

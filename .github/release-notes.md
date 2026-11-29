TypeLeast：按一下，说话。再按一下，文字写到光标处。

## 本次更新 / What is new

<!-- typeleast-update:zh -->
- 升级 Agent 工具 Effort 推荐为「主模型语义 + 启发式兜底」混合模式：`full` 档在 Agent 窗口内由主整理模型在同一次 JSON 中直接评估任务难度与紧迫性，短句与本地直出仍走 0ms 启发式。
- 调整语音胶囊末尾 Effort 轻提示样式：采用有衬线字体（`BigCaslon-Medium`），去掉中间点符号，展示为 `Effort Low` / `Effort High` / `Effort Ultra Fast` 等纯英文短标签。
<!-- /typeleast-update -->

<!-- typeleast-update:en -->
- Upgraded Agent Effort recommendations to a hybrid mode: full-tier dictations in AI agent apps now obtain semantic effort ratings directly inside the same cleanup JSON call, while short/local-direct utterances keep 0ms heuristics.
- Refined the ending voice capsule Effort badge typography to serif (`BigCaslon-Medium`) without middle dots (e.g. `Effort Low`, `Effort High`, `Effort Ultra Fast`).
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

TypeLeast：按一下，说话。再按一下，文字写到光标处。

## 本次更新 / What is new

<!-- typeleast-update:zh -->
- 超长口述支持 30~60 分钟录音与秒级整理：单次听写上限默认放宽至 30 分钟（最高 60 分钟）；超过 1,500 字的长稿自动按句边界分块、4 路并发整理，并附带前块末尾 120 字衔接上下文，既不撞单次 token 上限，也能在 10 秒级完成 30 分钟长稿整理。
- 听写架构与忠实性全面优化：光标上下文与应用标识移入用户消息 JSON（`editor_context`）并收紧长度上限（200/200/80/80）；公式渲染规则按需注入；修复 DeepSeek 思考能力缓存过期后暗中开启思考导致短句慢与偶发代答的 Bug。
- macOS 历史页新增 **「导出 JSON」** 按钮，可一键导出已解锁的历史记录。
<!-- /typeleast-update -->

<!-- typeleast-update:en -->
- Long-form dictation (30–60 min) with fast parallel cleanup: raised the macOS dictation recording cap to 30 min by default (up to 60 min), and added sentence-aware 4-way parallel chunked cleanup for transcripts over 1,500 chars with 120-char read-only continuity context.
- Cleaner, faster dictation pipeline: cursor context now travels in `editor_context` inside user JSON with tighter bounds (200/200/80/80), formula rules inject on demand, and fixed the expired DeepSeek thinking-cache bug that silently enabled thinking on short dictations.
- Added an **Export JSON** button to the macOS History toolbar for exporting unlocked dictation history.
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

TypeLeast：按一下，说话。再按一下，文字写到光标处。

## 本次更新 / What is new

<!-- typeleast-update:zh -->
- 思考强度推荐词表对齐：Antigravity / Codex 统一输出 `Low / Medium / High / Extra High`，Claude Code / OpenCode 输出 `Low / Medium / High / Max`，与各 Agent 实际档位完全对应。
- 听写纠错细节优化：自动去除口吃停顿导致的单字/短词无意重复（保留正常叠词），并支持英文词后紧跟逐字母拼写（含逗号/顿号分隔）直接输出正确英文单词。
- macOS 体验修复：最小化、隐藏或关闭窗口后重新打开均稳定回到首页并播放遮罩入场动画；历史页任意带原话的听写记录随时可点「重新整理」，不再受 5 分钟录音过期限制。
<!-- /typeleast-update -->

<!-- typeleast-update:en -->
- Aligned agent effort labels: Antigravity and Codex now map strictly to `Low / Medium / High / Extra High`, and Claude Code / OpenCode to `Low / Medium / High / Max`, removing mismatched vendor labels.
- Sharper dictation cleanup: strips unintended single-word stutters (preserving normal reduplications) and replaces misheard English words followed by letter-by-letter spelling (including comma-separated letters) with the intended word.
- macOS polish: reopening from minimized, hidden, or closed states reliably returns to Home with the entry reveal animation; any dictation history entry with saved raw text can now be re-polished at any time beyond the 5-minute audio window.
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

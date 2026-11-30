TypeLeast：按一下，说话。再按一下，文字写到光标处。

## 本次更新 / What is new

<!-- typeleast-update:zh -->
- 升级 Agent Effort 推荐智能度（用户零新增复杂度）：引入隐式「先判因、再定档」微推理与 4 维正交标尺，并注入目标 Agent 角色上下文，准确识别「短而极难」「长而机械」「催急高风险」等反直觉场景。
- 修复光标旁 Effort 微浮标因 `NSTextField` 内边距导致的英文截断省略号问题，所有档位标签完整展示。
<!-- /typeleast-update -->

<!-- typeleast-update:en -->
- Upgraded Agent Effort recommendation intelligence with zero added user complexity: added implicit reason-before-rating micro-reasoning, a 4-dimension orthogonal rubric, target agent role context, and matching heuristic calibration.
- Fixed text truncation/ellipsis in the Caret Micro-Tag by sizing from `NSTextField.fittingSize` with horizontal padding margin.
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

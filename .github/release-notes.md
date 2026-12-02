TypeLeast：按一下，说话。再按一下，文字写到光标处。

## 本次更新 / What is new

<!-- typeleast-update:zh -->
- 短句里的并列要求也能逐项分行。一个主题下用圆点，不同任务分组编号，后来补充的条件归回对应事项。内置整理提示词更短。
- 中文侧栏和页面标题使用中文，语音模型下载选项默认折叠，点击即可展开。
- Effort 提示按目标应用识别，微信群名或 Slack 窗口标题里提到 Agent 时也不会误触发。切换应用时收起浮标。
- 在「设置 → 模型 → 整理模型」可开启 DeepSeek 独立复审。默认关闭，修改后重启生效；使用官方 DeepSeek 和内置提示词时，会额外调用模型核对原意。
<!-- /typeleast-update -->

<!-- typeleast-update:en -->
- Dictation can turn several requirements in a short phrase into a bulleted list. Separate tasks get numbered groups, and later conditions stay with the task they qualify. The built-in cleanup prompts are shorter.
- The Chinese interface now has localized sidebar and page titles and a collapsible list of speech model downloads.
- Effort hints use the destination app to recognize agents. Mentioning an agent in a WeChat or Slack window title no longer triggers a hint, and switching apps dismisses it.
- Enable optional DeepSeek independent review in Settings → Model → Cleanup model. Restart TypeLeast after changing it. With official DeepSeek and the built-in cleanup prompt, it makes an extra model call to check the draft against the dictation.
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

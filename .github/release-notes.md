TypeLeast：按一下，说话。再按一下，文字写到光标处。

## 本次更新 / What is new

<!-- typeleast-update:zh -->
- 全面完善英语母语者适配：补全 Prompts 页、Harness EQ 更新角标与 Apple Intelligence 等全部 22 条英文漏译，全应用英文覆盖率达 100%。
- 优化英文模式下的新手引导演示（语音翻译与划词翻译采用英语母语自然示例）与模型预设排序（优先推荐 OpenAI / OpenRouter / Apple Intelligence）。
- 升级 Quick Translate：英文模式下默认独立将任意外语译为 English，新增「原文已是目标语言时」策略（默认隐藏按钮避免划选英文打扰，或可指定第二语言双向互译）。
<!-- /typeleast-update -->

<!-- typeleast-update:en -->
- Full native-English polish across the entire app: completed all 22 missing English strings (Prompts library, Harness EQ "Update Available" badge, and Apple Intelligence messages) for 100% English coverage and set `CFBundleDevelopmentRegion` to `en`.
- Tailored Onboarding demos for English speakers (English → Spanish voice translation and French → English selection translation) and prioritized OpenAI, OpenRouter, Apple Intelligence, and DeepSeek in the English provider picker.
- Upgraded Quick Translate for native English speakers: defaults independently to English for any foreign language, and adds a "When text is already in target language" setting (defaults to hiding the floating button on English text so everyday copy-paste stays distraction-free, or pick a second language for two-way translation).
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

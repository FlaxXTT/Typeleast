TypeLeast：按一下，说话。再按一下，文字写到光标处。

## 本次更新 / What is new

<!-- typeleast-update:zh -->
- 将「Harness eq / Harness EQ」统一重命名为更直观的 **「技能与 MCP」**（英文 **Skills & MCP**），并更换设置侧栏图标。
- 快捷转盘体验修复：新增 `‹ 1 / 2 ›` 翻页指示器与独立的「整理未分类 Skill」按钮（不再占用内环扇区名额）；移出转盘后自动解锁收起 MCP 外环；滚轮上下改为逐项切换、左右/Shift 翻页。
- 稳定性与错误反馈修复：自动隐藏源文件缺失的引用型 Skill 并在管理页标记「来源不可用」；调用失败即使主窗口关闭也弹出胶囊提示；支持多选 `invoke` 顺序拼接；`agent-library.json` 损坏时自动备份恢复；整理失败明确区分断网/鉴权/限流/超时，并从本地配置回填缺失的 MCP 描述（不外传命令与 URL）；`busy` 时排队处理点击不再静默丢弃。
<!-- /typeleast-update -->

<!-- typeleast-update:en -->
- Renamed "Harness eq / Harness EQ" to **"Skills & MCP"** across macOS and Windows with a clearer extension icon in Settings.
- Wheel UX fixes: added a `‹ 1 / 2 ›` page indicator and moved "Organize Skills" into a compact footer button so all 6 inner slots stay available; moving off the wheel now unlocks and collapses the MCP ring; vertical scrolling steps items while horizontal/Shift scrolling flips pages.
- Reliability & feedback fixes: hides broken referenced Skills from the wheel and flags them in Settings; surfaces invoke failures on the floating capsule even when the main window is closed; supports ordered multi-item `invoke` with `omitted`; backs up and recovers corrupted `agent-library.json`; reports specific offline/auth/rate-limit/timeout errors during organization; backfills missing MCP descriptions locally without leaking commands or URLs; queues mutations while `busy` so clicks are never silently dropped.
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

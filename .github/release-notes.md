TypeLeast：按一下，说话。再按一下，文字写到光标处。

## 本次更新 / What is new

<!-- typeleast-update:zh -->
- 豆包长录音稳定性与重试全面升级：支持 2.5~3 分钟静音点自动分段续连，彻底避免 30~60 分钟长录音单条 WebSocket 断流；失败重传升级为 3 路并发 + 20 倍速发送。
- 网络检测与多轮自动重试：新增系统离线检测（`NWPathMonitor`），网络波动或服务端临时异常自动退避重试（ASR 最多 5 次、LLM 最多 4 次尝试），彻底失败时立即退出并清晰报出错误码。
- 胶囊动效与词库焕新：重试态升级为纯白极简「断桥火花跃迁 → 连上瞬间磁吸合拢 + 涟漪 → 无缝汇入双螺旋」120Hz 动效；识别态主词库从 5 词扩充至 24 词洗牌无重复队列，告别高频重复。
<!-- /typeleast-update -->

<!-- typeleast-update:en -->
- Rock-solid long-form Doubao ASR: live streaming now rolls cleanly across fresh WebSockets at quiet pauses every 2.5–3 minutes (eliminating single-stream timeouts on 30–60 min takes), and offline replay runs 3-way parallel at 20x real-time.
- Network reachability & resilient retries: added live OS offline detection (`NWPathMonitor`), multi-attempt exponential backoff (up to 5 ASR retries, 4 LLM transport attempts), and clear exit notices with exact error codes when persistent failures occur.
- Sculpted monochrome capsule & expanded vocabulary: retrying now plays a 120Hz pure-white broken-bridge leap with magnetic spring-snap reconnect into the cleanup helix, and the dictation title list expanded from 5 to 24 shuffle-bag words.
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

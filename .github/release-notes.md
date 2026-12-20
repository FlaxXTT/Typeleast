TypeLeast：按一下，说话。再按一下，文字写到光标处。

## 本次更新 / What is new

<!-- typeleast-update:zh -->
- 彻底修复 3~5 分钟及以上长录音闪退与断流：修复豆包分段重传 `Data.subdata` 切片越界闪退（`SIGTRAP`）、多段续连 `AsyncStream` 单消费者 30 秒超时、跨段复用请求 ID 及 `url-1000` 未重试问题，稳定支持长达 30~60 分钟连续口述。
- 本地 ASR 长录音全面支持 60 分钟：将服务端音频上限提升至 60 分钟 / 128 MB，并对 >10 分钟录音自动按静音边界分块识别与拼接，MLX 与本地 ONNX 模型均不再受 24 MB 上限拦截。
- Touch ID 录音前硬闸门：消除长录音闪退导致的意外重启重新锁定；同时在开麦前增加底层硬拦截，锁态下绝不先录音后报错，立即提示并唤起 Touch ID 解锁。
- 零泄露 Agent 自检通道：新增 `TypeLeast --agent-check` 白名单诊断探针（含 `test-asr-live` 真实跨段直播续连与 `test-e2e-voice` 人声端到端闭环），不泄露任何 API Key 与历史内容即可代替用户完成全链路实地检测。
<!-- /typeleast-update -->

<!-- typeleast-update:en -->
- Fixed 3–5+ min long-recording crash and timeout: resolved the `Data.subdata` slice out-of-bounds `SIGTRAP` crash in `OnlineASR.splitDoubaoPCM`, replaced single-consumer `AsyncStream` with a multi-segment barrier so rolled segments never prematurely time out, assigned fresh `X-Api-Request-Id` per segment, and made transient `URLError(-1000)` retryable.
- 60-minute Local ASR support: raised service audio limits to 60 min / 128 MB and added automatic quiet-boundary ≤10-min WAV chunking for both MLX and local ONNX recognizers.
- Touch ID pre-record gate: prevents opening the microphone or showing recording animations while credentials are locked, immediately warning and triggering Touch ID instead.
- Zero-key-leak Agent Diagnostics: added allowlisted `TypeLeast --agent-check` probes so external agents can verify live ASR, polish, refine, and skills end-to-end without ever accessing API keys or user history.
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

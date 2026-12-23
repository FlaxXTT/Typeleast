TypeLeast：按一下，说话。再按一下，文字写到光标处。

## 本次更新 / What is new

<!-- typeleast-update:zh -->
- 录音胶囊与动效升级：断桥重连磁吸合拢与 20 点整理波浪顺序衔接不再硬切；`Thinking` / `Retrying` 阶段保留左侧可点击 `×` 取消按钮；静态结果与思考强度提示停留期间自动停止 120Hz 刷新降低功耗。
- 深色模式与窗口体验修复：首页重入遮罩适配深色模式并消除首帧空白，补齐 `Cmd+H` 隐藏后重新打开时的首页遮罩播放；侧栏切换支持方向感平滑过渡；休息语音条改为固定透明画布内部形变并跟随鼠标屏幕。
- 底层稳定性修复：修复 MLX 本地识别器取消后误留 `error` 态、清理 `retryState` 残留、补齐辅助功能类型守卫、主题切换遮罩 0.25s 兜底防卡死、子进程输出管道并发读取防死锁，并将服务并发等待改为事件唤醒（零轮询）。
<!-- /typeleast-update -->

<!-- typeleast-update:en -->
- Capsule & motion upgrades: sequential handoff from the retry-reconnect bridge snap into the 20-dot cleanup wave; clickable `×` cancel button during `Thinking` and `Retrying`; stops the 120Hz `CADisplayLink` while displaying static result or effort hints.
- Dark Mode & window polish: adaptive Dark Mode Home entry mask without a blank first frame, restored Home reveal after `Cmd+H` hide, directional sidebar page transitions, and a fixed-canvas `IdleBar` that morphs internally and follows the active mouse display.
- Reliability fixes: prevents user cancellation from leaving MLX in a permanent `error` state, clears stale `retryState` on hide/effort hints, guards `AXUIElement` type checks, adds a 0.25s theme-overlay failsafe, drains subprocess stdout concurrently, and replaces 50ms slot polling with event wakeup.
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

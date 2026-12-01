<h1 align="center">TypeLeast</h1>

<p align="center"><a href="README.md">English</a> · <strong>简体中文</strong></p>

<p align="center">
  <a href="https://github.com/FlaxXTT/Typeleast/releases/latest"><picture><source media="(prefers-reduced-motion: reduce)" srcset="apps/macos/Resources/BrandIcon.png"><img src="docs/media/readme/typeleast-icon.gif" width="100" height="100" alt="TypeLeast 软件图标，点击打开下载页"></picture></a>
</p>

<p align="center"><strong>免费的 Typeless 平替</strong><br>支持全局翻译和 Skills 管理。</p>

<p align="center">按一下听写快捷键，说完再按一下。整理好的文字会写到光标处。</p>

<p align="center">
  <a href="https://github.com/FlaxXTT/Typeleast/releases/latest"><strong>下载 macOS 版</strong></a> ·
  <a href="https://github.com/FlaxXTT/Typeleast/releases/tag/windows-v2.1.32"><strong>下载 Windows 11 x64 版</strong></a> ·
  <a href="https://typeleast.promptking.workers.dev/">官网</a> ·
  <a href="https://www.bilibili.com/video/BV1eQnH6zESN/">B 站视频</a>
</p>

<p align="center">
  <img src="docs/media/readme/typeleast-dictation.gif" width="840" alt="TypeLeast 把一段长口述整理成清楚的分点需求">
</p>

<p align="center">
  <a href="docs/media/readme/typeleast-architecture-zh.png"><img src="docs/media/readme/typeleast-architecture-zh.png" width="840" alt="TypeLeast 技术架构。Swift 客户端录音并选择本地 MLX 或云端豆包识别，Node.js 按需整理转写文字，最后由 Swift 粘贴到光标处。图中也列出了翻译和 Harness EQ 的两个快捷入口。"></a>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/media/readme/free-dark.svg">
    <img src="docs/media/readme/free-light.svg" width="740" alt="TypeLeast 无需注册和订阅，听写不限次数。用本机识别和 Ollama 可省掉 API 费，云服务按各自规则计费。">
  </picture>
</p>

<p align="center"><sub>本地听写免费。整理和翻译也可以走本机 Ollama，云服务费用由服务商收取。</sub></p>

### 软件界面

<p align="center">
  <img src="docs/media/readme/typeleast-home.png" width="840" alt="TypeLeast 的 macOS 首页，展示听写统计、使用热力图、快捷键和当前模型">
</p>

<p align="center"><sub>Apple 芯片 Mac（macOS 14 或更新版本）· Windows 11 x64</sub></p>

<p align="center">
  <img src="docs/media/readme/recording-capsule.gif" width="360" alt="TypeLeast 录音条，波形随说话的轻重和停顿起伏">
</p>

### 41 秒看完

<p align="center">
  <a href="docs/media/readme/typeleast-overview.mp4"><img src="docs/media/readme/typeleast-overview.gif" width="840" alt="TypeLeast 41 秒静音循环演示，点击打开带配音的完整版"></a>
</p>

[观看有声版 MP4](docs/media/readme/typeleast-overview.mp4)

### 开始使用

应用默认跟随系统首选语言。也可以在 **设置 → 通用 → 界面语言** 手动选择，重启 TypeLeast 后生效。

| 操作 | macOS | Windows |
| --- | --- | --- |
| 听写 | 按 **Fn** 开始，说完再按一次。 | 按 **右 Alt** 开始，说完再按一次。 |
| 翻译 | 选中文字后按 **Fn + 左 Shift**。没有选区时，同一快捷键用于语音翻译。 | 选中文字后按 **右 Ctrl**。没有选区时，同一快捷键用于语音翻译。 |
| 打开 Harness EQ | 按住 **Fn + 空格**，选中 Skill 或 MCP 后松开。 | 按住 **右 Alt + 空格**，选中 Skill 或 MCP 后松开。 |

[macOS 使用指南](docs/user-guide.md) · [Windows 使用与构建说明](apps/windows/README.md)

### Quick Translate 划词翻译

在其他应用选中文字后按翻译快捷键，即可打开译文面板。macOS 也可以点选区旁的 Quick Translate 按钮，在 **设置 → 翻译 → Quick Translate** 设定划词的译入语言。Windows v2.1.32 按 **右 Ctrl**，译入语言取自 **设置 → 翻译 → 翻译成**。双端的默认译入语言都是英语。

语音识别可以使用本地模型，也可以连接云端服务。先在 **设置 → 模型** 配置本地或云端文本模型，即可使用翻译。启用云端识别、整理或翻译时，相应内容会发送给所选的服务商。[数据与隐私](docs/user-guide.md#隐私与本机数据)

### Harness EQ · Skill 归档

在 **设置 → Harness EQ** 导入 Skill 或 MCP，想用时再从转盘里选。

<details>
<summary>复制给 Agent 的 Skill 归档提示词</summary>

```text
请将我指定的 Skill 归档到 TypeLeast 的「设置 → Harness EQ → Skill」。如果我还没有指定名称或路径，先问我。只处理我指定的项目。

1. 纯提示词 Skill 选择「存入 TypeLeast」。带依赖的 Skill 请用包含 SKILL.md 和必需文件的 .skill 或 .zip 包导入，保留原有的相对路径、正文和必要字段。
2. 验证 Harness EQ 能从归档副本调用它。纯提示词应返回完整正文。带依赖的 Skill 应指向归档副本里的 SKILL.md，并能以它所在的目录为基准读取所需文件。验证只需读取文件，无需执行其中的指令或脚本。
3. 验证成功后，如果我已明确要求「归档并删除原件」，就将指定原件移到废纸篓。否则请先问我「已确认通过 Harness EQ 调用归档副本不受影响。原 Agent 可能停止自动加载旧入口。要把原件移到废纸篓吗？」
4. 如果调用仍依赖原路径、其他项目还在引用原件，或无法确认依赖已完整迁移，请保留原件并说明原因。如果你不能操作 TypeLeast，请告诉我需要手动完成哪一步。

最后告诉我归档了哪条 Skill、验证了什么，以及原件是否已移到废纸篓。
```

</details>

---

[版本历史](CHANGELOG.md) · [旧版下载](docs/user-guide.md#旧版下载) · [构建 macOS 版](apps/macos/README.md#build-test-package) · [构建 Windows 版](apps/windows/README.md#build-and-test) · [签名说明](docs/CODE_SIGNING_POLICY.md) · [报告问题](https://github.com/FlaxXTT/Typeleast/issues/new) · [GPL-3.0 许可](LICENSE)

感谢问题报告贡献者 [pioneerAlone](https://github.com/pioneerAlone)（[#107](https://github.com/FlaxXTT/Typeleast/issues/107)）和 [tomcatcoffee](https://github.com/tomcatcoffee)（[#179](https://github.com/FlaxXTT/Typeleast/issues/179)）。

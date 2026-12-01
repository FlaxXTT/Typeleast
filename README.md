<h1 align="center">TypeLeast</h1>

<p align="center"><strong>English</strong> · <a href="README.zh-CN.md">简体中文</a></p>

<p align="center">
  <a href="https://github.com/FlaxXTT/Typeleast/releases/latest"><picture><source media="(prefers-reduced-motion: reduce)" srcset="apps/macos/Resources/BrandIcon.png"><img src="docs/media/readme/typeleast-icon.gif" width="100" height="100" alt="TypeLeast app icon, linking to the download page"></picture></a>
</p>

<p align="center"><strong>A free, open-source alternative to Typeless, with system-wide translation and Skill management.</strong></p>

<p align="center">Press your dictation shortcut, speak, then press again. A clean draft appears at the cursor.</p>

<p align="center">
  <a href="https://github.com/FlaxXTT/Typeleast/releases/latest"><strong>Download for macOS</strong></a> ·
  <a href="https://github.com/FlaxXTT/Typeleast/releases/tag/windows-v2.1.32"><strong>Download for Windows 11 x64</strong></a> ·
  <a href="https://typeleast.promptking.workers.dev/">Website</a>
</p>

<p align="center">
  <a href="docs/media/readme/typeleast-architecture-en.png"><img src="docs/media/readme/typeleast-architecture-en.png" width="840" alt="TypeLeast architecture. Swift records audio and routes it to local MLX or cloud Doubao recognition. Node.js can clean up the transcript, and Swift pastes the result at the cursor. Separate shortcuts open translation and Harness EQ."></a>
</p>

**Free to use.** TypeLeast requires no account or subscription and sets no dictation quota. Use on-device speech recognition and local Ollama to avoid per-use API charges. Cloud providers may bill separately.

### A look at the app

<p align="center">
  <img src="docs/media/readme/typeleast-quick-translate-en.png" width="840" alt="TypeLeast translation settings in English, showing the shortcut and Quick Translate output language">
</p>

<p align="center"><sub>Apple silicon with macOS 14 or later · Windows 11 x64</sub></p>

<p align="center">
  <img src="docs/media/readme/recording-capsule.gif" width="360" alt="The TypeLeast recording capsule responds to speech and pauses">
</p>

### Get started

TypeLeast opens in English when English is your system display language. To choose another interface language, open **Settings → General → Interface language** and restart TypeLeast.

| Action | macOS | Windows |
| --- | --- | --- |
| Dictate | Press **Fn** to start, then press it again to insert your text. | Press **Right Alt** to start, then press it again to insert your text. |
| Translate | Select text and press **Fn + Left Shift**. With no selection, the shortcut starts voice translation. | Select text and press **Right Ctrl**. With no selection, the shortcut starts voice translation. |
| Open Harness EQ | Hold **Fn + Space** and release over a Skill or MCP entry. | Hold **Right Alt + Space** and release over a Skill or MCP entry. |

[macOS setup guide](docs/user-guide.en.md) · [Windows guide](apps/windows/README.md) · [24-second English demo](docs/media/promo-en.mp4)

### Quick Translate

Select text in another app and press your translation shortcut to open the result in a panel. On macOS, you can also click the Quick Translate button beside the selection. Choose the selection output under **Settings → Translation → Quick Translate**. On Windows v2.1.32, **Right Ctrl** uses **Settings → Translation → Translate to**. The default output language is English on both platforms.

Choose a local or cloud text model in **Settings → Model** for translation. If you use a cloud provider for speech recognition, cleanup, or translation, the relevant content goes to that provider. [Data and privacy](docs/user-guide.en.md#privacy-and-local-data)

### Harness EQ · Archive a Skill

Import Skills and MCP entries under **Settings → Harness EQ**. Pick one from the wheel when you need it.

<details>
<summary>Copy the Skill archival prompt for your agent</summary>

```text
Archive the Skill I specify in TypeLeast → Settings → Harness EQ → Skill. If I haven’t provided a name or path, ask me for it. Work only on the item I specify.

1. Choose Save in TypeLeast for a standalone Skill. For a Skill with dependencies, import a .skill or .zip package with SKILL.md and the required files. Preserve their relative paths, the Skill body, and required fields.
2. Verify that Harness EQ can invoke the archived copy. A standalone Skill should return the full text. A Skill with dependencies should point to the archived SKILL.md and allow its supporting files to be read relative to that file. Read the files for verification without running their scripts or instructions.
3. After verifying, move the specified original to Trash if I explicitly asked you to archive and remove it. Otherwise, ask me: “I verified that the archived copy works through Harness EQ. The original agent may stop auto-loading the old entry. Should I move the original to Trash?”
4. Keep the original and explain why if invocation still depends on the original path, another project references it, or you can’t verify the required files. If you can’t operate TypeLeast, tell me which step to do myself.

Report which Skill you archived, what you verified, and whether you moved the original to Trash.
```

</details>

---

[Changelog](CHANGELOG.md) · [Legacy downloads](docs/user-guide.en.md#legacy-downloads) · [Build for Mac](apps/macos/README.md#build-test-package) · [Build for Windows](apps/windows/README.md#build-and-test) · [Code signing](docs/CODE_SIGNING_POLICY.md) · [Report an issue](https://github.com/FlaxXTT/Typeleast/issues/new) · [GPL-3.0 license](LICENSE)

Thanks to [pioneerAlone](https://github.com/pioneerAlone) ([#107](https://github.com/FlaxXTT/Typeleast/issues/107)) and [tomcatcoffee](https://github.com/tomcatcoffee) ([#179](https://github.com/FlaxXTT/Typeleast/issues/179)) for their issue reports.

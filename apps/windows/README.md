# TypeLeast for Windows 11 x64

TypeLeast is a .NET 8 WPF tray app with SkiaSharp overlays. Tap Right Alt to start dictation and tap it again to stop. The app runs the shared Node service for recognition and cleanup, then delivers the result to the original editor when it can verify the target. Skills & MCP defaults to Right Alt + Space.

## Build and test

Building requires the .NET 8 SDK and Node.js 22 or later. Packaging also requires Inno Setup 6. Build GPU packs on Windows x64 with CMake and Visual Studio C++ build tools.

```powershell
npm ci --prefix ../../service
npm test --prefix ../../service
dotnet run --project TypeLeast.Core.Tests -c Release
dotnet build TypeLeast/TypeLeast.csproj -c Release -r win-x64
$env:TYPELEAST_SERVICE_DIR = (Resolve-Path ../../service).Path
dotnet run --project TypeLeast
.\package.ps1
.\package-asr-runtimes.ps1
```

`package.ps1` builds Setup and Portable packages with a self-contained app, verified Node.js, the shared service, and the CPU INT8 SenseVoice model with Silero VAD. The three GPU packs are separate assets. Choose a pack under Settings → Models → Hardware acceleration. TypeLeast recommends a pack from DXGI adapter data and falls back to CPU after a GPU failure. NVIDIA needs a compatible installed display driver. Windows manages the drivers needed by DirectML and OpenVINO.

The [Windows workflow](../../.github/workflows/release-windows.yml) runs native tests, packages the app, exercises the installer, and renders the UI at three output scales. Its release artifact contains the two client packages, three GPU packs, and a SHA-256 inventory. For a synchronized release, match the Windows version in `Directory.Build.props` and `TypeLeast/app.manifest` to the macOS release. Dispatch **Release Windows x64** on the same release commit on main with **publish** enabled. After all Windows checks pass, the workflow publishes `windows-v<version>` and preserves the macOS latest-release feed. Update both Windows website download links after the assets are public.

## Local state

| Path | Contents |
|---|---|
| `%APPDATA%\TypeLeast\app-settings.json` | App settings |
| `%APPDATA%\TypeLeast\app-history.sqlite` | Per-entry DPAPI-encrypted history, migrated from the legacy app-history.json |
| `%APPDATA%\TypeLeast\credentials\` | Per-user DPAPI data, migrated from Windows Credential Manager |
| `%APPDATA%\TypeLeast\recordings\` | Opt-in encrypted retry recordings with a 24-hour lifetime |
| `%APPDATA%\TypeLeast\typeleast-app.log` | Event codes and timings |
| `%LOCALAPPDATA%\TypeLeast\models\` | Local speech models |
| `%LOCALAPPDATA%\TypeLeast\runtimes\` | Verified acceleration packs |

Windows Hello can gate app access to encrypted history and credentials. The Windows profile holds the underlying DPAPI keys. With no enrolled Windows Hello method, TypeLeast offers recovery through the signed-in Windows account and DPAPI.

Conference supports WASAPI microphone and system-loopback tracks. It can run locally or use Doubao File ASR 2.0 with a private TOS bucket that you configure. See the [Windows validation record](../../docs/windows-parity.md) for the interactive checks.

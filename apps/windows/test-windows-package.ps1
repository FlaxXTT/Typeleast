param([Parameter(Mandatory)][string]$Artifacts, [switch]$Upgrade, [string]$DirectMlRuntime)
$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"
Set-StrictMode -Version Latest

if ($Upgrade -and $DirectMlRuntime) { throw "Test DirectML with a fresh installation." }

function Wait-AppRuntime($Process, [string]$Path) {
    for ($i = 0; $i -lt 60 -and -not (Test-Path $Path); $i++) {
        if ($Process.HasExited) { throw "TypeLeast exited during startup." }
        Start-Sleep -Seconds 1
    }
    if (-not (Test-Path $Path)) { throw "TypeLeast did not start the bundled service." }
    Get-Content -Raw $Path | ConvertFrom-Json
}

$work = Join-Path ([System.IO.Path]::GetTempPath()) ("typeleast-windows-smoke-" + [Guid]::NewGuid().ToString("N"))
$install = Join-Path $work "program"
$state = Join-Path $work "state"
New-Item -ItemType Directory $work, $state | Out-Null
$setup = @(Get-ChildItem $Artifacts -File -Filter "*-Windows-x64-Setup.exe")
$portable = @(Get-ChildItem $Artifacts -File -Filter "*-Windows-x64-Portable.zip")
if ($setup.Count -ne 1 -or $portable.Count -ne 1) { throw "Expected one installer and one portable zip." }
$oldHome = $env:TYPELEAST_HOME
$env:TYPELEAST_HOME = $state
$app = Join-Path $install "TypeLeast.exe"
$node = Join-Path $install "node\node.exe"
$settingsPath = Join-Path $state "app-settings.json"
$runtimePath = Join-Path $state "runtime.json"
$process = $null
try {
    $silent = @("/VERYSILENT", "/SUPPRESSMSGBOXES", "/NORESTART")
    $initialSetup = $setup[0].FullName
    if ($Upgrade) {
        $initialSetup = Join-Path $work "TypeLeast-1.24.17-Windows-x64-Setup.exe"
        Invoke-WebRequest "https://github.com/FlaxXTT/Typeleast/releases/download/v1.24.17/TypeLeast-1.24.17-Windows-x64-Setup.exe" -OutFile $initialSetup
        if ((Get-FileHash $initialSetup -Algorithm SHA256).Hash -ine "6318b85feaf27c174cfe3558430485afa213e05d9fec414ffd4a85dd9e17eec6") {
            throw "The published 1.24.17 Windows installer checksum did not match."
        }
    }
    $installer = Start-Process $initialSetup -ArgumentList ($silent + "/DIR=`"$install`"") -PassThru -Wait
    if ($installer.ExitCode -ne 0) { throw "The Windows installer exited with code $($installer.ExitCode)." }
    Set-Content $settingsPath '{"OnboardingDone":true,"PracticeGateRequired":false,"AutoUpdate":false,"InterfaceLanguage":"en"}'

    if ($Upgrade) {
        $oldAppHash = (Get-FileHash $app -Algorithm SHA256).Hash
        $historyPath = Join-Path $state "app-history.json"
        Set-Content $historyPath '[{"Id":"ci-upgrade-history","Text":"History recorded before upgrade."}]' -NoNewline
        $process = Start-Process $app -ArgumentList "--autostart" -PassThru
        $oldRuntime = Wait-AppRuntime $process $runtimePath
        $legacyHistory = [System.IO.File]::ReadAllBytes($historyPath)
        if ([System.Text.Encoding]::ASCII.GetString($legacyHistory, 0, 5) -cne "TLH1`n") {
            throw "The legacy app did not seal the history fixture with DPAPI."
        }
        Stop-Process $process -Force
        if (-not $process.WaitForExit(15000)) { throw "The old TypeLeast process did not exit." }
        $process = $null
        Wait-Process -Id $oldRuntime.pid -Timeout 15 -ErrorAction SilentlyContinue
        if (Get-Process -Id $oldRuntime.pid -ErrorAction SilentlyContinue) { throw "The old bundled service did not exit." }
        Remove-Item $runtimePath -ErrorAction SilentlyContinue

        # Match Updater.RunInstaller and let Setup find the existing installation directory.
        # Start-Process -Wait also waits for the relaunched app, which is expected to stay open.
        $installer = Start-Process $setup[0].FullName -ArgumentList ($silent + @("/CLOSEAPPLICATIONS", "/RELAUNCH=1")) -PassThru
        if (-not $installer.WaitForExit(240000)) { throw "The silent upgrade timed out." }
        if ($installer.ExitCode -ne 0) { throw "The silent upgrade exited with code $($installer.ExitCode)." }
        $zip = [System.IO.Compression.ZipFile]::OpenRead($portable[0].FullName)
        try {
            $exe = $zip.GetEntry("TypeLeast.exe").Open()
            try { $expectedHash = (Get-FileHash -InputStream $exe -Algorithm SHA256).Hash }
            finally { $exe.Dispose() }
        } finally { $zip.Dispose() }
        $appHash = (Get-FileHash $app -Algorithm SHA256).Hash
        if ($appHash -eq $oldAppHash -or $appHash -ne $expectedHash) {
            throw "The silent upgrade did not replace the installed app with the new build."
        }
        for ($i = 0; $i -lt 60 -and -not $process; $i++) {
            $process = Get-Process -Name TypeLeast -ErrorAction SilentlyContinue | Where-Object Path -EQ $app | Select-Object -First 1
            if (-not $process) { Start-Sleep -Seconds 1 }
        }
        if (-not $process) { throw "The installer did not relaunch TypeLeast after upgrading." }
    } else {
        if ($DirectMlRuntime) {
            $archive = Get-Item -LiteralPath $DirectMlRuntime
            $digest = (Get-FileHash -LiteralPath $archive.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
            # Provide same-run artifact bytes to the bundled download and verification code.
            $installRuntime = @'
import assert from 'node:assert/strict';
import { createReadStream } from 'node:fs';
import { createRequire } from 'node:module';
import { delimiter, join } from 'node:path';
import { Readable } from 'node:stream';
import { pathToFileURL } from 'node:url';

const [install, state, archive, digest] = process.argv.slice(1);
const { WindowsAsrRuntimes } = await import(pathToFileURL(join(install, 'service', 'lib', 'windows-asr-runtimes.js')));
const provider = 'amd-directml';
const name = `TypeLeast-ASR-Runtime-win-x64-${provider}.zip`;
const origin = 'https://github.com/FlaxXTT/Typeleast/releases/download/windows-smoke-fixture/';
const asset = file => ({ name: file, browser_download_url: origin + file });
const runtimes = new WindowsAsrRuntimes({ dir: join(state, 'runtimes'), fetchImpl: async url => {
  switch (url) {
    case 'https://api.github.com/repos/FlaxXTT/Typeleast/releases?per_page=30':
      return Response.json([{ assets: [asset(name), asset('SHA256SUMS.txt')] }]);
    case origin + 'SHA256SUMS.txt': return new Response(`${digest}  ${name}\n`);
    case origin + name: return new Response(Readable.toWeb(createReadStream(archive)));
    default: throw new Error(`Unexpected runtime fetch: ${url}`);
  }
} });
runtimes.download(provider, 'github');
await runtimes.job;
const catalog = await runtimes.catalog();
assert.equal(catalog.operation.phase, 'installed', JSON.stringify(catalog.operation));
assert.equal(catalog.selected, 'cpu');
const backend = join(state, 'runtimes', provider, digest, 'directml');
process.env.PATH = backend + delimiter + process.env.PATH;
createRequire(pathToFileURL(archive))(join(backend, 'sherpa-onnx.node'));
'@
            & $node --input-type=module -e $installRuntime -- $install $state $archive.FullName $digest
            if ($LASTEXITCODE -ne 0) { throw "The installed Node could not verify, unpack and load the DirectML runtime." }
            Write-Host "Installed and loaded the same-run AMD DirectML pack with bundled Node."
        }
        $process = Start-Process $app -ArgumentList "--autostart" -PassThru
    }
    $runtime = Wait-AppRuntime $process $runtimePath
    if ($Upgrade) {
        $settings = Get-Content -Raw $settingsPath | ConvertFrom-Json
        if (-not $settings.OnboardingDone -or $settings.AutoUpdate -or $settings.InterfaceLanguage -cne "en") {
            throw "The app did not preserve the previous release's settings."
        }
        $database = Join-Path $state "app-history.sqlite"
        if (-not (Test-Path $database -PathType Leaf) -or (Test-Path $historyPath)) {
            throw "The relaunched app did not migrate the legacy history file to SQLite."
        }
        $readHistory = @'
const { DatabaseSync } = require('node:sqlite');
const db = new DatabaseSync(process.argv[1], { readOnly: true });
const row = db.prepare('SELECT sealed FROM history WHERE id = ?').get('ci-upgrade-history');
if (!row) process.exit(1);
process.stdout.write(Buffer.from(row.sealed).toString('base64'));
'@
        $ciphertext = & $node --no-warnings -e $readHistory $database
        if ($LASTEXITCODE -ne 0) { throw "The migrated history row is missing." }
        $plaintext = [System.Security.Cryptography.ProtectedData]::Unprotect(
            [Convert]::FromBase64String($ciphertext), $null, [System.Security.Cryptography.DataProtectionScope]::CurrentUser)
        $entry = [System.Text.Encoding]::UTF8.GetString($plaintext) | ConvertFrom-Json
        if ($entry.Text -cne "History recorded before upgrade.") { throw "The migrated history text changed." }
        Write-Host "Silent upgrade from 1.24.17, app relaunch, settings and encrypted history migration passed."
    }
    $token = (Get-Content (Join-Path $state "api-token")).Trim()
    $ready = $false
    for ($i = 0; $i -lt 45; $i++) {
        $health = Invoke-RestMethod "http://127.0.0.1:$($runtime.port)/api/voice-polish/health" -Headers @{ Authorization = "Bearer $token" }
        if ($health.speech.ready) { $ready = $true; break }
        Start-Sleep -Seconds 1
    }
    if (-not $ready) { throw "The installed app's CPU speech runtime is not ready." }
    $base = "http://127.0.0.1:$($runtime.port)/api/voice-polish"
    $headers = @{ Authorization = "Bearer $token" }
    $catalog = Invoke-RestMethod "$base/models/runtimes" -Headers $headers
    if ($catalog.selected -ne "cpu" -or $catalog.available.Count -ne 4) { throw "Unexpected runtime catalog." }
    $wav = Join-Path $work "sample.wav"
    Invoke-WebRequest "https://huggingface.co/csukuangfj/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17/resolve/2365baeacb507f821a0c8120fcee3d484dba7a07/test_wavs/en.wav" -OutFile $wav
    if ((Get-FileHash $wav -Algorithm SHA256).Hash -ine "eb1eb008904465b74c304aad8342e8c7d3c6e61ffe9f66adcaca9cf0f76a93f4") { throw "Speech fixture checksum mismatch." }
    $dictationHeaders = $headers + @{
        "x-voice-language" = "en"; "x-voice-task" = "dictation"
    }
    $dictation = Invoke-RestMethod "$base/dictate" -Method Post -InFile $wav -ContentType "audio/wav" -Headers $dictationHeaders -TimeoutSec 60
    if ([string]::IsNullOrWhiteSpace($dictation.text)) { throw "Bundled CPU dictation returned no text." }

    if ($DirectMlRuntime) {
        if (-not ($catalog.available | Where-Object { $_.id -eq "amd-directml" -and $_.installed })) {
            throw "The app did not find the installed DirectML pack."
        }
        # A valid request index with no corresponding adapter on the hosted runner.
        $fallback = Invoke-RestMethod "$base/models/runtimes/active" -Method Put -ContentType "application/json" -Headers $headers `
            -Body '{"provider":"amd-directml","adapterIndex":63}' -TimeoutSec 120
        if ($fallback.current.selected -ne "amd-directml" -or $fallback.current.active -ne "cpu" -or
            $fallback.current.backend -ne "cpu" -or $fallback.current.diagnostic -ne "asr-provider-init-failed") {
            throw "Expected DirectML initialization failure followed by CPU fallback. Observed: $($fallback.current | ConvertTo-Json -Compress)"
        }
        $afterFallback = Invoke-RestMethod "$base/dictate" -Method Post -InFile $wav -ContentType "audio/wav" -Headers $dictationHeaders -TimeoutSec 60
        if ($afterFallback.text -cne $dictation.text) { throw "Dictation changed after falling back to CPU." }
    }

    $audio = [System.IO.File]::ReadAllBytes($wav)
    $tracks = Join-Path $work "meeting.wav"
    [System.IO.File]::WriteAllBytes($tracks, [byte[]]($audio + $audio))
    $meeting = Invoke-RestMethod "$base/meetings" -Method Post -InFile $tracks -ContentType "audio/wav" -Headers ($headers + @{
        "x-voice-language" = "en"; "x-meeting-track-bytes" = [string]$audio.Length
    }) -TimeoutSec 30
    for ($i = 0; $i -lt 60; $i++) {
        $meetingResult = Invoke-RestMethod "$base/meetings/status?id=$($meeting.id)" -Headers $headers
        if ($meetingResult.phase -in @("done", "failed", "cancelled")) { break }
        Start-Sleep -Seconds 1
    }
    if ($meetingResult.phase -ne "done" -or @($meetingResult.result.speakers).Count -ne 2) {
        throw "Bundled CPU Conference did not transcribe both tracks."
    }
    if ($DirectMlRuntime) {
        $reset = Invoke-RestMethod "$base/models/runtimes/active" -Method Put -ContentType "application/json" -Headers $headers `
            -Body '{"provider":"cpu"}' -TimeoutSec 60
        if ($reset.current.selected -ne "cpu" -or $reset.current.active -ne "cpu" -or
            $reset.current.backend -ne "cpu" -or $null -ne $reset.current.diagnostic) {
            throw "Explicitly selecting CPU did not clear the DirectML diagnostic."
        }
        Write-Host "DirectML initialization failure, CPU dictation and two-track Conference fallback, and explicit CPU reset passed."
    }
    Stop-Process $process -Force -ErrorAction SilentlyContinue
    $process = $null
    $uninstall = Get-ChildItem $install -File -Filter "unins*.exe" | Select-Object -First 1
    if (-not $uninstall) { throw "The Windows uninstaller is missing." }
    $exit = Start-Process $uninstall.FullName -ArgumentList $silent -PassThru -Wait
    if ($exit.ExitCode -ne 0 -or (Test-Path $app)) { throw "Windows uninstallation failed." }
    Write-Host "Windows installer, CPU dictation, two-track Conference, provider catalog and uninstall passed."
} finally {
    if ($process) { Stop-Process $process -Force -ErrorAction SilentlyContinue }
    $env:TYPELEAST_HOME = $oldHome
    Remove-Item -Recurse -Force $work -ErrorAction SilentlyContinue
}

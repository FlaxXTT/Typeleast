param([Parameter(Mandatory)][string]$Artifacts)
$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"
Set-StrictMode -Version Latest
$work = Join-Path ([System.IO.Path]::GetTempPath()) ("typeleast-windows-smoke-" + [Guid]::NewGuid().ToString("N"))
$install = Join-Path $work "program"
$state = Join-Path $work "state"
New-Item -ItemType Directory $work, $state | Out-Null
$setup = @(Get-ChildItem $Artifacts -File -Filter "*-Windows-x64-Setup.exe")
$portable = @(Get-ChildItem $Artifacts -File -Filter "*-Windows-x64-Portable.zip")
if ($setup.Count -ne 1 -or $portable.Count -ne 1) { throw "Expected one installer and one portable zip." }
$oldHome = $env:TYPELEAST_HOME
$env:TYPELEAST_HOME = $state
$process = $null
try {
    $arguments = @("/VERYSILENT", "/SUPPRESSMSGBOXES", "/NORESTART", "/DIR=`"$install`"")
    $installer = Start-Process $setup[0].FullName -ArgumentList $arguments -PassThru -Wait
    if ($installer.ExitCode -ne 0) { throw "The Windows installer failed." }
    $app = Join-Path $install "TypeLeast.exe"
    if (-not (Test-Path $app -PathType Leaf)) { throw "The installer did not place TypeLeast.exe." }
    Set-Content (Join-Path $state "app-settings.json") '{"OnboardingDone":true,"PracticeGateRequired":false,"AutoUpdate":false}'
    $process = Start-Process $app -ArgumentList "--autostart" -PassThru
    $runtimePath = Join-Path $state "runtime.json"
    for ($i = 0; $i -lt 60 -and -not (Test-Path $runtimePath); $i++) {
        if ($process.HasExited) { throw "The installed Windows app exited during startup." }
        Start-Sleep -Seconds 1
    }
    if (-not (Test-Path $runtimePath)) { throw "The installed app did not start the bundled service." }
    $runtime = Get-Content -Raw $runtimePath | ConvertFrom-Json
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
    $dictation = Invoke-RestMethod "$base/dictate" -Method Post -InFile $wav -ContentType "audio/wav" -Headers ($headers + @{
        "x-voice-language" = "en"; "x-voice-task" = "dictation"
    }) -TimeoutSec 60
    if ([string]::IsNullOrWhiteSpace($dictation.text)) { throw "Bundled CPU dictation returned no text." }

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
    Stop-Process $process -Force -ErrorAction SilentlyContinue
    $process = $null
    $uninstall = Get-ChildItem $install -File -Filter "unins*.exe" | Select-Object -First 1
    if (-not $uninstall) { throw "The Windows uninstaller is missing." }
    $exit = Start-Process $uninstall.FullName -ArgumentList @("/VERYSILENT", "/SUPPRESSMSGBOXES", "/NORESTART") -PassThru -Wait
    if ($exit.ExitCode -ne 0 -or (Test-Path $app)) { throw "Windows uninstallation failed." }
    Write-Host "Windows installer, CPU dictation, two-track Conference, provider catalog and uninstall passed."
} finally {
    if ($process) { Stop-Process $process -Force -ErrorAction SilentlyContinue }
    $env:TYPELEAST_HOME = $oldHome
    Remove-Item -Recurse -Force $work -ErrorAction SilentlyContinue
}

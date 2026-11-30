param([Parameter(Mandatory)][string]$Artifacts)
$ErrorActionPreference = "Stop"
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
    $catalog = Invoke-RestMethod "http://127.0.0.1:$($runtime.port)/api/voice-polish/models/runtimes" -Headers @{ Authorization = "Bearer $token" }
    if ($catalog.selected -ne "cpu" -or $catalog.available.Count -ne 4) { throw "Unexpected runtime catalog." }
    Stop-Process $process -Force -ErrorAction SilentlyContinue
    $process = $null
    $uninstall = Get-ChildItem $install -File -Filter "unins*.exe" | Select-Object -First 1
    if (-not $uninstall) { throw "The Windows uninstaller is missing." }
    $exit = Start-Process $uninstall.FullName -ArgumentList @("/VERYSILENT", "/SUPPRESSMSGBOXES", "/NORESTART") -PassThru -Wait
    if ($exit.ExitCode -ne 0 -or (Test-Path $app)) { throw "Windows uninstallation failed." }
    Write-Host "Windows installer, bundled CPU recognition startup, provider catalog and uninstall passed."
} finally {
    if ($process) { Stop-Process $process -Force -ErrorAction SilentlyContinue }
    $env:TYPELEAST_HOME = $oldHome
    Remove-Item -Recurse -Force $work -ErrorAction SilentlyContinue
}

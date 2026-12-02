# Each asset contains the pinned Sherpa Node addon and its own x64 execution libraries.
param(
    [string]$OutDir = "$PSScriptRoot\dist",
    [ValidateSet("all", "cuda", "amd-directml", "intel-openvino")]
    [string]$Provider = "all"
)
$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"
Set-StrictMode -Version Latest

if ([System.Runtime.InteropServices.RuntimeInformation]::OSArchitecture -ne [System.Runtime.InteropServices.Architecture]::X64) {
    throw "Build on Windows x64."
}

$root = (Resolve-Path "$PSScriptRoot\..\..").Path
$nodeAddon = Join-Path $root "service\node_modules\sherpa-onnx-win-x64\sherpa-onnx.node"
if (-not (Test-Path $nodeAddon -PathType Leaf)) { throw "Run npm ci in service first." }
$version = "1.13.8"
$sourceCommit = "11afbd009a7f8c08f4bcf2fc1b265d0df4670fbf"
$work = Join-Path ([System.IO.Path]::GetTempPath()) ("typeleast-asr-" + [Guid]::NewGuid().ToString("N"))
New-Item -ItemType Directory -Force $OutDir, $work | Out-Null
$OutDir = (Resolve-Path $OutDir).Path

function Invoke-Checked([string]$Tool, [string[]]$Options) {
    & $Tool @Options
    if ($LASTEXITCODE -ne 0) { throw "$Tool failed with exit code $LASTEXITCODE." }
}

function Get-Pinned([string]$Url, [string]$Sha, [string]$File) {
    Invoke-WebRequest -Uri $Url -OutFile $File
    if ((Get-FileHash $File -Algorithm SHA256).Hash -ine $Sha) { throw "Upstream checksum mismatch for $Url." }
}

function Expand-Pinned([string]$Url, [string]$Sha, [string]$Name) {
    $archive = Join-Path $work "$Name.zip"
    $folder = Join-Path $work $Name
    Get-Pinned $Url $Sha $archive
    Expand-Archive -LiteralPath $archive -DestinationPath $folder
    return $folder
}

function Copy-Notices([string]$From, [string]$To, [string]$Prefix) {
    $notices = Get-ChildItem -Path $From -File | Where-Object { $_.Name -match '^(LICEN[CS]E|NOTICE|THIRDPARTY)' }
    foreach ($notice in $notices) {
        $name = $notice.Name -replace '[^a-zA-Z0-9_.-]', '-'
        if (-not $name.EndsWith(".txt", [StringComparison]::OrdinalIgnoreCase)) { $name += ".txt" }
        Copy-Item $notice.FullName (Join-Path $To "$Prefix-$name")
    }
}

function Add-VisualCRuntime([string]$Folder) {
    foreach ($dll in "vcruntime140.dll", "vcruntime140_1.dll", "msvcp140.dll") {
        $path = Join-Path $env:WINDIR "System32\$dll"
        if (Test-Path $path -PathType Leaf) { Copy-Item $path $Folder -Force }
    }
}

function Add-NvidiaRuntime([string]$Folder) {
    $cudaSource = "https://developer.download.nvidia.com/compute/cuda/redist"
    $cudnnSource = "https://developer.download.nvidia.com/compute/cudnn/redist"
    $components = @(
        @{ Name = "cuda_cudart"; Version = "12.9.79"; Base = $cudaSource; Sha = "179e9c43b0735ffe67207b3da556eb5a0c50f3047961882b7657d3b822d34ef8" },
        @{ Name = "libcublas"; Version = "12.9.1.4"; Base = $cudaSource; Sha = "d534d98b0b453a98914dbf3adf47d7e84b55037abf02f87466439e1dcef581ed" },
        @{ Name = "libcufft"; Version = "11.4.1.4"; Base = $cudaSource; Sha = "f26f80bb9abff3269c548e1559e8c2b4ba58ccb8acc6095bbc6404fc962d4b80" },
        @{ Name = "cuda_nvrtc"; Version = "12.9.86"; Base = $cudaSource; Sha = "1aa0644fa53c8ca34cdc73db17bcc73530557bdd3f582c7bfdbd7916c8b48f65" },
        @{ Name = "libnvjitlink"; Version = "12.9.86"; Base = $cudaSource; Sha = "ee7175da9628d47ccc92dce6d28d57ca77633e79079a2aee90e2a645edcd1384" },
        @{ Name = "cudnn"; Version = "9.14.0.64_cuda12"; Base = $cudnnSource; Sha = "27db1cf50f830a1335de991cf1edde43afb4fc65c365dbf013245f1364ec2b12" }
    )
    foreach ($component in $components) {
        $name = $component.Name
        $stem = "$name-windows-x86_64-$($component.Version)-archive"
        $unpacked = Expand-Pinned "$($component.Base)/$name/windows-x86_64/$stem.zip" $component.Sha $name
        $library = Join-Path $unpacked $stem
        $dlls = @(Get-ChildItem (Join-Path $library "bin") -File -Filter "*.dll")
        if ($dlls.Count -eq 0) { throw "No NVIDIA runtime DLLs in $stem." }
        $dlls | Copy-Item -Destination $Folder
        Copy-Notices $library $Folder "NVIDIA-$name"
        Remove-Item -Recurse -Force $unpacked, (Join-Path $work "$name.zip")
    }
    foreach ($name in "cudart64_12.dll", "cublas64_12.dll", "cublasLt64_12.dll", "cufft64_11.dll", "nvrtc64_120_0.dll", "cudnn64_9.dll") {
        if (-not (Test-Path (Join-Path $Folder $name) -PathType Leaf)) { throw "The CUDA pack is missing $name." }
    }
}

function Initialize-Source {
    $archive = Join-Path $work "sherpa-source.tar.gz"
    Get-Pinned "https://codeload.github.com/k2-fsa/sherpa-onnx/tar.gz/$sourceCommit" `
        "0a8db6c55dd318f4a688faba85f7760b99a6c92e8ef8864479d418531bee1ac2" $archive
    Invoke-Checked "tar.exe" @("-xzf", $archive, "-C", $work)
    $script:source = Join-Path $work "sherpa-onnx-$sourceCommit"

    # Replace the upstream library discovery with release-pinned import libraries.
    # Device selection remains in Sherpa's own session options.
    $cmakeFile = Join-Path $script:source "cmake\onnxruntime.cmake"
    $cmake = @'
if(DEFINED ENV{TYPELEAST_ORT_NATIVE})
  add_library(onnxruntime SHARED IMPORTED)
  set_target_properties(onnxruntime PROPERTIES
    IMPORTED_LOCATION "$ENV{TYPELEAST_ORT_NATIVE}/onnxruntime.dll"
    IMPORTED_IMPLIB "$ENV{TYPELEAST_ORT_NATIVE}/onnxruntime.lib"
    INTERFACE_INCLUDE_DIRECTORIES "$ENV{TYPELEAST_ORT_HEADER}")
  set(onnxruntime_SOURCE_DIR "$ENV{TYPELEAST_ORT_NATIVE}")
  if(SHERPA_ONNX_ENABLE_DIRECTML)
    add_library(directml SHARED IMPORTED)
    set_target_properties(directml PROPERTIES
      IMPORTED_LOCATION "$ENV{TYPELEAST_DML}/DirectML.dll"
      IMPORTED_IMPLIB "$ENV{TYPELEAST_DML}/DirectML.lib")
  endif()
  return()
endif()

'@
    $original = Get-Content $cmakeFile -Raw
    [System.IO.File]::WriteAllText($cmakeFile, $cmake + "`n" + $original)
    $sessions = Join-Path $script:source "sherpa-onnx\csrc\session.cc"
    $original = Get-Content $sessions -Raw
    $needle = 'int32_t device_id = 0;' + "`n      OrtStatus *status =`n          OrtSessionOptionsAppendExecutionProvider_DML"
    $line = 'int32_t device_id = config.count("device_id") ? ToIntOrDefault(config.at("device_id"), 0) : 0;'
    $sourceText = $original.Replace("`r`n", "`n")
    if (-not $sourceText.Contains($needle)) { throw "Sherpa DirectML adapter contract changed." }
    [System.IO.File]::WriteAllText($sessions, $sourceText.Replace($needle, $line + "`n      OrtStatus *status =`n          OrtSessionOptionsAppendExecutionProvider_DML"))
}

function Build-Sherpa([string]$Backend, [string]$OrtPackage, [string]$Output, [string]$DmlFolder = "") {
    $env:TYPELEAST_ORT_NATIVE = (Join-Path $OrtPackage "runtimes\win-x64\native").Replace("\", "/")
    $env:TYPELEAST_ORT_HEADER = (Join-Path $OrtPackage "build\native\include").Replace("\", "/")
    $env:TYPELEAST_DML = $DmlFolder.Replace("\", "/")
    try {
        $build = Join-Path $work "build-$Backend"
        $directml = if ($Backend -eq "directml") { "ON" } else { "OFF" }
        Invoke-Checked "cmake" @("-S", $script:source, "-B", $build, "-A", "x64",
            "-DBUILD_SHARED_LIBS=ON", "-DSHERPA_ONNX_ENABLE_DIRECTML=$directml",
            "-DSHERPA_ONNX_ENABLE_C_API=ON", "-DSHERPA_ONNX_ENABLE_BINARY=OFF",
            "-DSHERPA_ONNX_ENABLE_WEBSOCKET=OFF", "-DSHERPA_ONNX_ENABLE_TTS=ON",
            "-DSHERPA_ONNX_ENABLE_PYTHON=OFF", "-DSHERPA_ONNX_ENABLE_TESTS=OFF",
            "-DSHERPA_ONNX_USE_STATIC_CRT=ON")
        # Sherpa's Node addon imports the complete C API, including TTS. MSVC
        # uses espeak-ng's compatibility headers and has no __has_include_next.
        $compat = Join-Path $build "_deps\espeak_ng-src\src\include\compat"
        foreach ($name in "endian.h", "unistd.h") {
            $header = Join-Path $compat $name
            $original = Get-Content $header -Raw
            if (-not $original.Contains("#if __has_include_next(")) {
                throw "The espeak-ng compatibility header changed: $name."
            }
            $prefix = "#if defined(_MSC_VER) && !defined(__has_include_next)`n#define __has_include_next(x) 0`n#endif`n"
            [System.IO.File]::WriteAllText($header, $prefix + $original)
        }
        Invoke-Checked "cmake" @("--build", $build, "--config", "Release", "--parallel", "4", "--target", "sherpa-onnx-c-api")
        $dll = Get-ChildItem $build -Recurse -File -Filter "sherpa-onnx-c-api.dll" | Select-Object -First 1
        if (-not $dll) { throw "Sherpa C API build did not produce its x64 DLL." }
        Copy-Item $dll.FullName $Output
    } finally {
        Remove-Item Env:TYPELEAST_ORT_NATIVE, Env:TYPELEAST_ORT_HEADER, Env:TYPELEAST_DML -ErrorAction SilentlyContinue
    }
}

function New-Backend([string]$Folder) {
    New-Item -ItemType Directory -Force $Folder | Out-Null
    Copy-Item $nodeAddon $Folder
    Add-VisualCRuntime $Folder
}

function Package-Provider([string]$Id, [string]$Stage, [string]$License) {
    Copy-Item $License (Join-Path $Stage "LICENSE.txt")
    foreach ($backend in (Get-ChildItem -Path $Stage -Directory)) {
        $oldPath = $env:PATH
        try {
            $env:PATH = $backend.FullName + ";" + $oldPath
            $addon = Join-Path $backend.FullName "sherpa-onnx.node"
            Invoke-Checked "node" @("-e", 'require(process.argv[1]);', "--", $addon)
        } finally { $env:PATH = $oldPath }
    }
    $manifest = @{ provider = $Id; abi = 1; sherpa = $version } | ConvertTo-Json -Compress
    Set-Content -Path (Join-Path $Stage "runtime.json") -Value $manifest -Encoding utf8NoBOM
    $output = Join-Path $OutDir "TypeLeast-ASR-Runtime-win-x64-$Id.zip"
    if (Test-Path $output) { throw "Refusing to replace $output." }
    $compression = if ($Id -eq "cuda") { "Optimal" } else { "Fastest" }
    Compress-Archive -Path "$Stage\*" -DestinationPath $output -CompressionLevel $compression
    if ((Get-Item $output).Length -gt [int]::MaxValue) {
        Remove-Item $output -Force
        throw "The $Id archive exceeds the release asset and app download size limit."
    }
}

try {
    if ($Provider -in @("all", "amd-directml", "intel-openvino")) {
        Initialize-Source
        $directml = Join-Path $work "directml-ready"
        New-Backend $directml
        $dml = Expand-Pinned "https://api.nuget.org/v3-flatcontainer/microsoft.ai.directml/1.15.4/microsoft.ai.directml.1.15.4.nupkg" `
            "4e7cb7ddce8cf837a7a75dc029209b520ca0101470fcdf275c1f49736a3615b9" "dml"
        $ortDml = Expand-Pinned "https://api.nuget.org/v3-flatcontainer/microsoft.ml.onnxruntime.directml/1.24.4/microsoft.ml.onnxruntime.directml.1.24.4.nupkg" `
            "57e9f11b73437bef7a309496135d4c1f96b1a8e9ddba60013fa27bfc1d788681" "ort-directml"
        Build-Sherpa "directml" $ortDml $directml (Join-Path $dml "bin\x64-win")
        Copy-Item "$ortDml\runtimes\win-x64\native\*.dll", "$dml\bin\x64-win\DirectML.dll" $directml
        Copy-Notices $dml $directml "Microsoft-DirectML"
        Copy-Notices $ortDml $directml "ONNX-Runtime"
        $license = Join-Path $script:source "LICENSE"
        if ($Provider -in @("all", "amd-directml")) {
            $stage = Join-Path $work "amd-pack"
            New-Item -ItemType Directory $stage | Out-Null
            Copy-Item $directml (Join-Path $stage "directml") -Recurse
            Package-Provider "amd-directml" $stage $license
        }
        if ($Provider -in @("all", "intel-openvino")) {
            $stage = Join-Path $work "intel-pack"
            $openvino = Join-Path $stage "openvino"
            New-Backend $openvino
            Copy-Item $directml (Join-Path $stage "directml") -Recurse
            $ortSdk = Expand-Pinned "https://api.nuget.org/v3-flatcontainer/microsoft.ml.onnxruntime/1.24.1/microsoft.ml.onnxruntime.1.24.1.nupkg" `
                "5fca4421974b450711520f17a27e527fec60a78c2b6f9db3b05c159d9b5a346d" "ort-sdk"
            $ortOpenVino = Expand-Pinned "https://files.pythonhosted.org/packages/aa/73/619bb416bbfc40aebdd493fd6800d2637359294fe683d8a6bae3ff8d869a/onnxruntime_openvino-1.24.1-cp311-cp311-win_amd64.whl" `
                "8042698232bf67f1f6b219c2b07728d7ae7ddff17d8524588de3675480609aef" "ort-openvino"
            $openVinoSdk = Expand-Pinned "https://files.pythonhosted.org/packages/37/a5/4fcef1515b893b503f4ac54d7b17668fde9cdbed1c06cd8b2f798833cab4/openvino-2025.4.1-20426-cp311-cp311-win_amd64.whl" `
                "695f9b5cdb1bc6315383548517e9836b7580220b711ca9417a034ce55028bf85" "openvino-sdk"
            Build-Sherpa "openvino" $ortSdk $openvino
            Copy-Item "$ortOpenVino\onnxruntime\capi\*.dll", "$openVinoSdk\openvino\libs\*.dll", "$openVinoSdk\openvino\libs\cache.json" $openvino
            Copy-Notices "$ortOpenVino\onnxruntime" $openvino "ONNX-Runtime-OpenVINO"
            Copy-Notices "$openVinoSdk\openvino-2025.4.1.dist-info\licenses" $openvino "Intel-OpenVINO"
            Get-ChildItem "$openVinoSdk\openvino-2025.4.1.dist-info\licenses\licensing" -File -Filter "*.txt" | Copy-Item -Destination $openvino
            Set-Content (Join-Path $openvino "provider.txt") "device_type=AUTO:NPU,GPU" -Encoding ascii
            Package-Provider "intel-openvino" $stage $license
        }
    }

    if ($Provider -in @("all", "cuda")) {
        $stage = Join-Path $work "nvidia-pack"
        $cuda = Join-Path $stage "cuda"
        New-Backend $cuda
        $name = "sherpa-onnx-v$version-cuda-12.x-cudnn-9.x-onnxruntime1.28.2-win-x64-cuda.tar.bz2"
        $archive = Join-Path $work $name
        $official = Join-Path $work "cuda-upstream"
        New-Item -ItemType Directory $official | Out-Null
        Get-Pinned "https://github.com/k2-fsa/sherpa-onnx/releases/download/v$version/$name" `
            "066c5b54dbafaa1388001a9c9837ac1374dbba6d6678f193ca06aa0d8e94d8c3" $archive
        Invoke-Checked "tar.exe" @("-xf", $archive, "-C", $official)
        $sherpa = Get-ChildItem $official -File -Recurse -Filter "sherpa-onnx-c-api.dll" | Select-Object -First 1
        if (-not $sherpa) { throw "Upstream CUDA runtime is incomplete." }
        foreach ($file in "sherpa-onnx-c-api.dll", "onnxruntime.dll", "onnxruntime_providers_shared.dll", "onnxruntime_providers_cuda.dll") {
            Copy-Item (Join-Path $sherpa.DirectoryName $file) $cuda
        }
        Get-ChildItem $official -File -Recurse | Where-Object { $_.Name -match '^(LICEN[CS]E|NOTICE|THIRDPARTY)' } | ForEach-Object {
            $file = if ($_.Name -match '\.txt$') { $_.Name } else { $_.Name + ".txt" }
            Copy-Item $_.FullName (Join-Path $cuda $file) -Force
        }
        $license = Join-Path $work "sherpa-license.txt"
        Invoke-WebRequest "https://raw.githubusercontent.com/k2-fsa/sherpa-onnx/$sourceCommit/LICENSE" -OutFile $license
        Remove-Item -Recurse -Force $official, $archive
        Add-NvidiaRuntime $cuda
        Package-Provider "cuda" $stage $license
    }
    Get-ChildItem $OutDir -File -Filter "TypeLeast-ASR-Runtime-win-x64-*.zip" | Sort-Object Name | ForEach-Object {
        "{0}  {1}" -f (Get-FileHash $_.FullName -Algorithm SHA256).Hash.ToLowerInvariant(), $_.Name
    } | Set-Content (Join-Path $OutDir "SHA256SUMS.txt") -Encoding ascii
} finally { Remove-Item -Recurse -Force $work -ErrorAction SilentlyContinue }

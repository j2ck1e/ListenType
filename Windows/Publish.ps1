param(
    [switch]$CpuOnly,
    [string]$MingwBin,
    [string]$Version = '0.5.1',
    [switch]$Zip
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$build = (New-Item -ItemType Directory -Force -Path (Join-Path $root 'build')).FullName
$work = (New-Item -ItemType Directory -Force -Path (Join-Path $root '.build/windows')).FullName
$destination = Join-Path $build 'ListenType'
$launcher = Join-Path $destination 'ListenType.exe'
if (!$Zip -and (Get-Process -Name ListenType -ErrorAction SilentlyContinue | Where-Object Path -eq $launcher)) {
    throw "Close ListenType before updating $destination"
}
$cache = Join-Path $work 'whisper-downloads'
$temp = Join-Path $work ("publish-" + [guid]::NewGuid())
$previous = Join-Path $temp 'previous'
$installed = $false
$source = Join-Path $PSScriptRoot 'Whisper'
$tinyasrSourceDir = Join-Path $PSScriptRoot 'TinyASR'
$vendor = Join-Path $root 'Vendor/whisper.cpp'
$tinyasrVendor = Join-Path $root 'Vendor/tinyasr'
$upstream = 'https://github.com/ggml-org/whisper.cpp/releases/download/b4938'
$nvidia = 'https://developer.download.nvidia.com/compute/cuda/redist'
New-Item -ItemType Directory -Force -Path $temp, $cache | Out-Null

function Get-VerifiedArchive($Uri, $Hash) {
    $target = Join-Path $cache ($Uri -split '/')[-1]
    if (!(Test-Path $target) -or (Get-FileHash $target).Hash -ne $Hash) {
        $download = Join-Path $temp (Split-Path -Leaf $target)
        Write-Host "Downloading $(Split-Path -Leaf $target)"
        Invoke-WebRequest -UseBasicParsing -Uri $Uri -OutFile $download
        if ((Get-FileHash $download).Hash -ne $Hash) {
            throw "Checksum mismatch for $Uri"
        }
        Move-Item -Force $download -Destination $target
    }
    return $target
}

function Expand-ArchiveFiles($Archive, $Entries) {
    $reader = [System.IO.Compression.ZipFile]::OpenRead($Archive)
    try {
        foreach ($entry in $reader.Entries) {
            foreach ($pattern in $Entries.Keys) {
                if ($entry.FullName -like $pattern) {
                    $name = if ($Entries[$pattern]) { $Entries[$pattern] } else { $entry.Name }
                    $output = Join-Path $engine $name
                    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $output) | Out-Null
                    [System.IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $output, $true)
                    break
                }
            }
        }
    }
    finally { $reader.Dispose() }
}

try {
    $publish = Join-Path $temp 'ListenType'
    $engine = Join-Path $publish 'whisper'
    New-Item -ItemType Directory -Path $engine | Out-Null
    dotnet publish (Join-Path $PSScriptRoot 'ListenType.csproj') -c Release -r win-x64 --self-contained -o $publish
    if ($LASTEXITCODE -ne 0) { throw "dotnet publish failed ($LASTEXITCODE)" }

    $ggmlHeader = Join-Path $vendor 'ggml/include'
    $whisperHeader = Join-Path $vendor 'include'
    $tinyasrHeader = Join-Path $tinyasrVendor 'include'
    $nativeApp = Join-Path $engine 'listentype-whisper.exe'
    $nativeSource = Join-Path $source 'worker.cpp'
    $tinyasrApp = Join-Path $engine 'listentype-tinyasr.exe'
    $tinyasrSource = Join-Path $tinyasrSourceDir 'worker.cpp'

    if ($MingwBin) {
        cargo build --manifest-path (Join-Path $tinyasrVendor 'Cargo.toml') --release --features c-api --target x86_64-pc-windows-gnu
        if ($LASTEXITCODE -ne 0) { throw "cargo build tinyasr failed ($LASTEXITCODE)" }
        $tinyasrLib = Join-Path $tinyasrVendor 'target/x86_64-pc-windows-gnu/release/libtinyasr.a'

        $dlltool = Join-Path $MingwBin 'x86_64-w64-mingw32-dlltool'
        $compiler = Join-Path $MingwBin 'x86_64-w64-mingw32-clang++'
        foreach ($library in 'ggml', 'ggml-base', 'whisper') {
            & $dlltool -d (Join-Path $source "$library.def") -l (Join-Path $temp "$library.lib")
            if ($LASTEXITCODE -ne 0) { throw "dlltool failed ($LASTEXITCODE)" }
        }
        & $compiler -O2 -std=c++17 -static -municode "-I$whisperHeader" "-I$ggmlHeader" $nativeSource (Join-Path $temp 'ggml.lib') (Join-Path $temp 'ggml-base.lib') (Join-Path $temp 'whisper.lib') -o $nativeApp
        if ($LASTEXITCODE -ne 0) { throw "clang++ whisper worker failed ($LASTEXITCODE)" }

        & $compiler -O2 -std=c++17 -static -municode "-I$tinyasrHeader" $tinyasrSource $tinyasrLib -lws2_32 -luserenv -lbcrypt -lntdll -ladvapi32 -lsynchronization -o $tinyasrApp
        if ($LASTEXITCODE -ne 0) { throw "clang++ tinyasr worker failed ($LASTEXITCODE)" }
    }
    else {
        $prevRustFlags = $env:RUSTFLAGS
        $env:RUSTFLAGS = '-C target-feature=+crt-static'
        try {
            cargo build --manifest-path (Join-Path $tinyasrVendor 'Cargo.toml') --release --features c-api --target x86_64-pc-windows-msvc
            if ($LASTEXITCODE -ne 0) { throw "cargo build tinyasr failed ($LASTEXITCODE)" }
        }
        finally {
            $env:RUSTFLAGS = $prevRustFlags
        }
        $tinyasrLib = Join-Path $tinyasrVendor 'target/x86_64-pc-windows-msvc/release/tinyasr.lib'

        foreach ($library in 'ggml', 'ggml-base', 'whisper') {
            lib.exe /nologo /machine:x64 "/def:$(Join-Path $source "$library.def")" "/out:$(Join-Path $temp "$library.lib")"
            if ($LASTEXITCODE -ne 0) { throw "lib.exe failed ($LASTEXITCODE)" }
        }
        cl.exe /nologo /O2 /EHsc /MT /std:c++17 "/I$whisperHeader" "/I$ggmlHeader" "/Fo:$(Join-Path $temp 'worker.obj')" "/Fe:$nativeApp" $nativeSource (Join-Path $temp 'ggml.lib') (Join-Path $temp 'ggml-base.lib') (Join-Path $temp 'whisper.lib')
        if ($LASTEXITCODE -ne 0) { throw "cl.exe whisper worker failed ($LASTEXITCODE)" }

        cl.exe /nologo /O2 /EHsc /MT /std:c++17 "/I$tinyasrHeader" "/Fo:$(Join-Path $temp 'tinyasr_worker.obj')" "/Fe:$tinyasrApp" $tinyasrSource $tinyasrLib ws2_32.lib userenv.lib bcrypt.lib ntdll.lib advapi32.lib synchronization.lib
        if ($LASTEXITCODE -ne 0) { throw "cl.exe tinyasr worker failed ($LASTEXITCODE)" }
    }

    $cpu = Get-VerifiedArchive "$upstream/whisper-bin-x64.zip" 'c2a4b60edb11f7e11a9191ffb50929535527d4d91c9903dbe3e554583bbbc63d'
    Expand-ArchiveFiles $cpu @{ 'Release/whisper.dll' = ''; 'Release/ggml*.dll' = '' }

    if (!$CpuOnly) {
        $cuda = Get-VerifiedArchive "$upstream/whisper-cublas-12.4.0-bin-x64.zip" 'c1b17166e1e31a91cc8e9c1f910d3785e3ce757bb2958bf9dce13fdb4880005f'
        Expand-ArchiveFiles $cuda @{ 'Release/ggml-cuda.dll' = 'cuda/ggml-cuda.dll' }

        # Use Blackwell-aware runtime libraries with the upstream backend's forward-compatible PTX.
        $cublas = Get-VerifiedArchive "$nvidia/libcublas/windows-x86_64/libcublas-windows-x86_64-12.8.4.1-archive.zip" '57a470112cec7e112c95253dde8b3c7184d795dbd92b0bde77a4cb7f8c94c8aa'
        Expand-ArchiveFiles $cublas @{ '*/bin/cublas*64_12.dll' = ''; '*/LICENSE' = 'NVIDIA-cuBLAS-LICENSE.txt' }
        $runtime = Get-VerifiedArchive "$nvidia/cuda_cudart/windows-x86_64/cuda_cudart-windows-x86_64-12.8.90-archive.zip" '4a39058fd8519444a81cfc7ae055d136f48d1a31ffa41ae255b35b2edd61e13b'
        Expand-ArchiveFiles $runtime @{ '*/bin/cudart64_12.dll' = ''; '*/LICENSE' = 'NVIDIA-CUDA-LICENSE.txt' }
        foreach ($file in 'cuda/ggml-cuda.dll', 'cublas64_12.dll', 'cublasLt64_12.dll', 'cudart64_12.dll') {
            if (!(Test-Path (Join-Path $engine $file))) { throw "Missing CUDA module $file" }
        }
    }

    Copy-Item (Join-Path $vendor 'LICENSE') -Destination (Join-Path $engine 'LICENSE')
    Copy-Item (Join-Path $tinyasrVendor 'LICENSE') -Destination (Join-Path $engine 'TinyASR-LICENSE.txt')
    Copy-Item (Join-Path $root 'LICENSE') -Destination $publish
    Copy-Item (Join-Path $PSScriptRoot 'README.md'), (Join-Path $PSScriptRoot 'NAudio-LICENSE.txt') -Destination $publish

    if ($Zip) {
        $prefix = if ($Version) { "ListenType-$Version" } else { 'ListenType' }
        $zipName = if ($CpuOnly) { "$prefix-windows-x64.zip" } else { "$prefix-windows-x64-cuda.zip" }
        $zipPath = Join-Path $build $zipName
        $stagedZip = Join-Path $temp $zipName
        Write-Host "Creating $zipName"
        [System.IO.Compression.ZipFile]::CreateFromDirectory($publish, $stagedZip, [System.IO.Compression.CompressionLevel]::Fastest, $true)
        Move-Item -Force $stagedZip -Destination $zipPath
        $installed = $true
        Write-Output $zipPath
    }
    else {
        $staged = (Resolve-Path -LiteralPath $publish).Path
        if ($staged -ne $publish -or (Split-Path -Parent $staged) -ne $temp) {
            throw "Unexpected publish directory: $staged"
        }
        if (Test-Path -LiteralPath $destination) {
            $current = Get-Item -LiteralPath $destination
            if ($current.FullName -ne $destination -or !$current.PSIsContainer -or
                ($current.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) {
                throw "Unexpected build directory: $destination"
            }
            [System.IO.Directory]::Move($current.FullName, $previous)
        }
        try {
            [System.IO.Directory]::Move($staged, $destination)
            $installed = $true
        }
        catch {
            if (Test-Path -LiteralPath $previous) {
                [System.IO.Directory]::Move($previous, $destination)
            }
            throw
        }
        Write-Output $launcher
    }
}
finally {
    if ($installed -or !(Test-Path -LiteralPath $previous)) {
        $resolved = (Resolve-Path -LiteralPath $temp).Path
        if ($resolved -ne $temp -or (Split-Path -Parent $resolved) -ne $work) {
            throw "Unexpected temporary directory: $resolved"
        }
        Remove-Item -LiteralPath $resolved -Recurse -Force
    }
}

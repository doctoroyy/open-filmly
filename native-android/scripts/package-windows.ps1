param(
    [string]$VlcVersion = "3.0.21",
    [string]$VlcDir = "",
    [switch]$BuildMsix,
    [string]$OutputDir = "build\windows-dist"
)

$ErrorActionPreference = "Stop"

# 定位仓库与 native-android 根目录路径
$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$nativeAndroidDir = Resolve-Path (Join-Path $scriptDir "..")
$packagingDir = Join-Path $nativeAndroidDir "desktop\packaging"
$msixManifestSrc = Join-Path $packagingDir "msix\AppxManifest.xml"
$thirdPartyLicensesSrc = Join-Path $packagingDir "THIRD-PARTY-LICENSES.txt"
$resolvedOutputDir = if ([System.IO.Path]::IsPathRooted($OutputDir)) { $OutputDir } else { Join-Path $nativeAndroidDir $OutputDir }

New-Item -ItemType Directory -Force -Path $resolvedOutputDir | Out-Null

Push-Location $nativeAndroidDir
try {
    # 1. 运行核心模块与桌面端单元测试，并生成 Compose Desktop 分发镜像
    Write-Host "Running Gradle tests and createDistributable..."
    & .\gradlew.bat :core:test :desktop:test :desktop:createDistributable --no-daemon
    if ($LASTEXITCODE -ne 0) {
        throw "Gradle createDistributable failed with exit code $LASTEXITCODE"
    }

    # 定位 Compose Multiplatform 生成的应用目录（main/app/Open Filmly）
    $preferredAppRoot = Join-Path $nativeAndroidDir "desktop\build\compose\binaries\main\app\Open Filmly"
    $legacyAppRoot = Join-Path $nativeAndroidDir "desktop\build\compose\binaries\main\app"
    $distRoot = if (Test-Path (Join-Path $preferredAppRoot "Open Filmly.exe")) {
        $preferredAppRoot
    } elseif (Test-Path (Join-Path $legacyAppRoot "Open Filmly.exe")) {
        $legacyAppRoot
    } else {
        $exe = Get-ChildItem -Path (Join-Path $nativeAndroidDir "desktop\build\compose\binaries") -Filter "Open Filmly.exe" -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($exe) { $exe.Directory.FullName } else { $null }
    }
    if (-not $distRoot -or -not (Test-Path $distRoot)) {
        throw "Could not locate distributable output directory containing Open Filmly.exe under desktop/build."
    }

    $appSubDir = Join-Path $distRoot "app"
    $libVlcSubDir = Join-Path $distRoot "libvlc"
    New-Item -ItemType Directory -Force -Path $appSubDir | Out-Null
    New-Item -ItemType Directory -Force -Path $libVlcSubDir | Out-Null

    # 2. 获取官方 Windows x64 LGPL LibVLC 运行库与 plugins/
    $vlcSourceRoot = ""
    if (-not [string]::IsNullOrWhiteSpace($VlcDir)) {
        if (-not (Test-Path $VlcDir)) {
            throw "Specified -VlcDir does not exist: $VlcDir"
        }
        $vlcSourceRoot = (Resolve-Path $VlcDir).Path
    }
    else {
        $vlcArchiveName = "vlc-$VlcVersion-win64.7z"
        $candidateUrls = @(
            "https://download.videolan.org/pub/videolan/vlc/$VlcVersion/win64/$vlcArchiveName",
            "https://get.videolan.org/vlc/$VlcVersion/win64/$vlcArchiveName"
        )
        $tempWorkDir = Join-Path ([System.IO.Path]::GetTempPath()) ("openfilmly-vlc-" + [System.Guid]::NewGuid().ToString("N"))
        $archivePath = Join-Path $tempWorkDir $vlcArchiveName
        $extractDir = Join-Path $tempWorkDir "extracted"
        New-Item -ItemType Directory -Force -Path $tempWorkDir, $extractDir | Out-Null

        $downloadedOk = $false
        foreach ($vlcDownloadUrl in $candidateUrls) {
            for ($attempt = 1; $attempt -le 2; $attempt++) {
                Write-Host "Downloading official LGPL LibVLC from $vlcDownloadUrl (attempt $attempt) ..."
                try {
                    if (Test-Path $archivePath) { Remove-Item -Path $archivePath -Force }
                    Invoke-WebRequest -Uri $vlcDownloadUrl -OutFile $archivePath -MaximumRedirection 10 -UseBasicParsing
                    $fileInfo = Get-Item $archivePath
                    $header = [System.IO.File]::ReadAllBytes($archivePath) | Select-Object -First 6
                    $is7zMagic = ($header.Count -eq 6 -and $header[0] -eq 0x37 -and $header[1] -eq 0x7A -and $header[2] -eq 0xBC -and $header[3] -eq 0xAF -and $header[4] -eq 0x27 -and $header[5] -eq 0x1C)
                    if ($fileInfo.Length -gt 10MB -and $is7zMagic) {
                        # Pin the official VideoLAN checksum for the default bundled version.
                        if ($VlcVersion -eq "3.0.21") {
                            $expectedSha256 = "9d2b24d6bc4196b3da8d181a3878678ba272e2a7690321f8826da76a69b2fb9c"
                            $actualSha256 = (Get-FileHash -LiteralPath $archivePath -Algorithm SHA256).Hash
                            if ($actualSha256 -ne $expectedSha256) {
                                throw "LibVLC SHA-256 mismatch: expected $expectedSha256, got $actualSha256"
                            }
                            Write-Host "LibVLC SHA-256 verified: $actualSha256"
                        }
                        Write-Host "Downloaded LibVLC: $($fileInfo.Length) bytes"
                        $downloadedOk = $true
                        break
                    }
                    Write-Warning "Downloaded payload from $vlcDownloadUrl is not a valid 7z archive (size=$($fileInfo.Length))."
                } catch {
                    Write-Warning "Failed downloading from $vlcDownloadUrl : $_"
                }
                Start-Sleep -Seconds 2
            }
            if ($downloadedOk) { break }
        }
        if (-not $downloadedOk) {
            throw "Failed to download a valid $vlcArchiveName archive from VideoLAN."
        }

        $sevenZip = Get-Command 7z -ErrorAction SilentlyContinue
        if (-not $sevenZip) {
            $default7z = "C:\Program Files\7-Zip\7z.exe"
            if (Test-Path $default7z) {
                $sevenZipPath = $default7z
            }
            else {
                throw "7z is required to extract $vlcArchiveName but was not found."
            }
        }
        else {
            $sevenZipPath = $sevenZip.Source
        }

        Write-Host "Extracting LibVLC runtime files..."
        & $sevenZipPath x $archivePath "-o$extractDir" -y | Out-Null
        if ($LASTEXITCODE -ne 0) {
            throw "Failed to extract $vlcArchiveName with 7z (exit code $LASTEXITCODE)."
        }

        $nestedVlcDir = Get-ChildItem -Path $extractDir -Directory | Select-Object -First 1
        $vlcSourceRoot = if ($nestedVlcDir) { $nestedVlcDir.FullName } else { $extractDir }
    }

    foreach ($dllName in @("libvlc.dll", "libvlccore.dll")) {
        $dllPath = Join-Path $vlcSourceRoot $dllName
        if (-not (Test-Path $dllPath)) {
            throw "Required LibVLC DLL not found: $dllPath"
        }
        Copy-Item -Path $dllPath -Destination (Join-Path $appSubDir $dllName) -Force
        Copy-Item -Path $dllPath -Destination (Join-Path $libVlcSubDir $dllName) -Force
    }

    $pluginsSrc = Join-Path $vlcSourceRoot "plugins"
    if (-not (Test-Path $pluginsSrc)) {
        throw "Required LibVLC plugins directory not found: $pluginsSrc"
    }
    Copy-Item -Path $pluginsSrc -Destination (Join-Path $appSubDir "plugins") -Recurse -Force
    Copy-Item -Path $pluginsSrc -Destination (Join-Path $libVlcSubDir "plugins") -Recurse -Force

    if (Test-Path $thirdPartyLicensesSrc) {
        Copy-Item -Path $thirdPartyLicensesSrc -Destination (Join-Path $distRoot "THIRD-PARTY-LICENSES.txt") -Force
        Copy-Item -Path $thirdPartyLicensesSrc -Destination (Join-Path $appSubDir "THIRD-PARTY-LICENSES.txt") -Force
        Copy-Item -Path $thirdPartyLicensesSrc -Destination (Join-Path $resolvedOutputDir "THIRD-PARTY-LICENSES.txt") -Force
    }

    # 3. 打包便携版 ZIP（包含完整 LibVLC 运行库）与 MSI 安装包
    $portableZipPath = Join-Path $resolvedOutputDir "OpenFilmly-Windows-x64-portable.zip"
    if (Test-Path $portableZipPath) {
        Remove-Item -Path $portableZipPath -Force
    }
    Compress-Archive -Path (Join-Path $distRoot "*") -DestinationPath $portableZipPath -Force

    Write-Host "Running Gradle packageMsi..."
    & .\gradlew.bat :desktop:packageMsi --no-daemon
    if ($LASTEXITCODE -ne 0) {
        Get-ChildItem -Path (Join-Path $nativeAndroidDir "desktop\build\compose\logs\packageMsi") -Filter "*.txt" -ErrorAction SilentlyContinue | ForEach-Object {
            Write-Host "=== $($_.Name) ==="
            Get-Content $_.FullName | Select-Object -Last 80 | ForEach-Object { Write-Host $_ }
        }
        throw "Gradle packageMsi failed with exit code $LASTEXITCODE"
    }

    $msiFile = Get-ChildItem -Path (Join-Path $nativeAndroidDir "desktop\build") -Filter "*.msi" -Recurse -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTime -Descending |
        Select-Object -First 1
    if ($msiFile) {
        Copy-Item -Path $msiFile.FullName -Destination (Join-Path $resolvedOutputDir $msiFile.Name) -Force
    }

    # 4. 可选生成 MSIX 包
    if ($BuildMsix) {
        $makeAppx = Get-Command makeappx.exe -ErrorAction SilentlyContinue
        $makeAppxPath = if ($makeAppx) { $makeAppx.Source } else { $null }
        if (-not $makeAppxPath) {
            $sdkBinRoots = Get-ChildItem -Path "C:\Program Files (x86)\Windows Kits\10\bin" -Directory -ErrorAction SilentlyContinue |
                Sort-Object Name -Descending
            foreach ($verDir in $sdkBinRoots) {
                $candidate = Join-Path $verDir.FullName "x64\makeappx.exe"
                if (Test-Path $candidate) {
                    $makeAppxPath = $candidate
                    break
                }
            }
        }

        if ($makeAppxPath -and (Test-Path $msixManifestSrc)) {
            $msixStageDir = Join-Path $nativeAndroidDir "desktop\build\msix-stage"
            if (Test-Path $msixStageDir) {
                Remove-Item -Path $msixStageDir -Recurse -Force
            }
            New-Item -ItemType Directory -Force -Path $msixStageDir | Out-Null
            Copy-Item -Path (Join-Path $distRoot "*") -Destination $msixStageDir -Recurse -Force
            Copy-Item -Path $msixManifestSrc -Destination (Join-Path $msixStageDir "AppxManifest.xml") -Force
            $msixAssetsSrc = Join-Path $packagingDir "msix\Assets"
            if (Test-Path $msixAssetsSrc) {
                Copy-Item -Path $msixAssetsSrc -Destination (Join-Path $msixStageDir "Assets") -Recurse -Force
            }

            $msixOutPath = Join-Path $resolvedOutputDir "OpenFilmly-Windows-x64.msix"
            if (Test-Path $msixOutPath) {
                Remove-Item -Path $msixOutPath -Force
            }
            Write-Host "Building MSIX package with makeappx.exe..."
            & $makeAppxPath pack /d $msixStageDir /p $msixOutPath /o
            if ($LASTEXITCODE -ne 0) {
                throw "makeappx.exe failed with exit code $LASTEXITCODE"
            }
        }
        else {
            Write-Warning "Skipping MSIX build: makeappx.exe or AppxManifest.xml not found."
        }
    }

    Write-Host "Windows artifacts generated in: $resolvedOutputDir"
    Get-ChildItem -Path $resolvedOutputDir | Format-Table Name, Length
}
finally {
    Pop-Location
}

param([string]$PackageConfigPath = (Join-Path $PSScriptRoot '../.dart_tool/package_config.json'))
$ErrorActionPreference = 'Stop'
$root = [IO.Path]::GetFullPath((Join-Path ([IO.Path]::GetTempPath()) ('windows-plugins-test-' + [Guid]::NewGuid().ToString('N'))))
$configPath = [IO.Path]::GetFullPath($PackageConfigPath)
$config = Get-Content -LiteralPath $configPath -Raw | ConvertFrom-Json
$script = Join-Path $PSScriptRoot 'prepare_windows_plugins.ps1'
$generatedPath = Join-Path $root 'generated_plugins.cmake'
$settingsPath = Join-Path $root 'package_config.json'
$build = Join-Path $root 'build'
$utf8 = [Text.UTF8Encoding]::new($false)
function Assert-Fails([scriptblock]$Action, [string]$Message) {
    $failed = $false
    try { & $Action } catch { $failed = $_.Exception.Message.Contains($Message) }
    if (-not $failed) { throw "Expected failure containing: $Message" }
}
function Prepare-Plugins {
    & $script -PackageConfigPath $settingsPath -GeneratedPluginsPath $generatedPath -BuildDirectory $build
}
try {
    New-Item -ItemType Directory -Path $root -Force | Out-Null
    $packages = @()
    foreach ($name in @('media_kit_libs_windows_video', 'smtc_windows')) {
        $package = @($config.packages | Where-Object { $_.name -eq $name })
        if ($package.Count -ne 1) { throw "Run flutter pub get first: missing $name" }
        $source = [Uri]::new([Uri]::new($configPath), [string]$package[0].rootUri).LocalPath
        $fixture = Join-Path $root "sources/$name"
        New-Item -ItemType Directory -Path $fixture -Force | Out-Null
        Get-ChildItem -LiteralPath $source -Force | Copy-Item -Destination $fixture -Recurse -Force
        $packages += @{ name = $name; rootUri = [Uri]::new($fixture + '/').AbsoluteUri }
    }
    @{ packages = $packages } | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $settingsPath
    # Use Flutter's actual generated routing format, then simulate regeneration.
    $generated = [IO.File]::ReadAllText((Join-Path $PSScriptRoot '../windows/flutter/generated_plugins.cmake'))
    [IO.File]::WriteAllText($generatedPath, $generated, $utf8)
    $sourceHashes = @(Get-ChildItem -LiteralPath (Join-Path $root 'sources') -File -Recurse | Get-FileHash -Algorithm SHA256 | ForEach-Object { $_.Hash })
    Prepare-Plugins
    $staging = Join-Path $build 'fqapp_plugins'
    $copies = @{}
    foreach ($package in @('media_kit_libs_windows_video-1.0.11', 'smtc_windows-1.1.0')) {
        $copy = @(Get-ChildItem -LiteralPath $staging -Directory -Filter "$package-*")
        if ($copy.Count -ne 1) { throw "Expected one fresh copy of $package" }
        $copies[$package] = $copy[0].FullName
        if (-not (Test-Path -LiteralPath (Join-Path $copy[0].FullName 'LICENSE'))) { throw "Missing copied $package license" }
    }
    $mediaCmake = Join-Path $copies['media_kit_libs_windows_video-1.0.11'] 'windows/CMakeLists.txt'
    $beforeTime = (Get-Item -LiteralPath $mediaCmake).LastWriteTimeUtc
    [IO.File]::WriteAllText($generatedPath, $generated + "`n# regenerated fixture`n", $utf8)
    Prepare-Plugins
    if ((Get-Item -LiteralPath $mediaCmake).LastWriteTimeUtc -ne $beforeTime) { throw 'Repeated preparation rewrote an unchanged patched listfile' }
    $routed = [IO.File]::ReadAllText((Join-Path $staging 'generated_plugins.cmake'))
    if (-not $routed.Contains('# regenerated fixture') -or
        -not $routed.Contains('FQAPP_PATCHED_${plugin}_ROOT') -or
        -not $routed.Contains('FQAPP_PATCHED_${ffi_plugin}_ROOT')) { throw 'Regenerated Flutter routing was not patched' }
    $afterHashes = @(Get-ChildItem -LiteralPath (Join-Path $root 'sources') -File -Recurse | Get-FileHash -Algorithm SHA256 | ForEach-Object { $_.Hash })
    if (Compare-Object $sourceHashes $afterHashes) { throw 'Package sources were modified' }

    $resolver = Join-Path $copies['smtc_windows-1.1.0'] 'cargokit/cmake/resolve_symlinks.ps1'
    $hidden = Join-Path $root 'AppData [fixture]'
    New-Item -ItemType Directory -Path $hidden -Force | Out-Null
    (Get-Item -LiteralPath $hidden).Attributes = [IO.FileAttributes]::Directory -bor [IO.FileAttributes]::Hidden
    $resolved = & powershell -NoProfile -ExecutionPolicy Bypass -File $resolver $hidden.Replace('\', '/')
    if ($LASTEXITCODE -ne 0 -or $resolved -ne $hidden.Replace('\', '/')) { throw 'Hidden directory resolution failed' }
    $missing = & powershell -NoProfile -ExecutionPolicy Bypass -File $resolver ($hidden + '/missing') 2>&1
    if ($LASTEXITCODE -eq 0) { throw 'Missing path was accepted' }

    # Exercise the real patched CMake execute_process and FATAL_ERROR path.
    $resolverText = [IO.File]::ReadAllText($resolver).Replace('$args[0]', "'" + $hidden.Replace('\', '/') + "/missing'")
    [IO.File]::WriteAllText($resolver, $resolverText, $utf8)
    $probe = Join-Path $root 'resolver_failure.cmake'
    [IO.File]::WriteAllText($probe, 'set(WIN32 TRUE)' + "`n" + 'include("' + (Join-Path $copies['smtc_windows-1.1.0'] 'cargokit/cmake/cargokit.cmake').Replace('\', '/') + '")', $utf8)
    $failure = & cmake -P $probe 2>&1 | Out-String
    if ($LASTEXITCODE -eq 0 -or -not $failure.Contains('cargokit path resolution failed')) { throw 'CMake continued after failed path resolution' }

    $removedSource = Join-Path $root 'sources/media_kit_libs_windows_video/removed-source.txt'
    [IO.File]::WriteAllText($removedSource, 'removed from the next source inventory', $utf8)
    Prepare-Plugins
    if ((Get-ChildItem -LiteralPath $staging -Directory -Filter 'media_kit_libs_windows_video-1.0.11-*').Count -ne 2) { throw 'Changed source inventory reused the old copy' }
    Remove-Item -LiteralPath $removedSource -Force
    Prepare-Plugins
    $routed = [IO.File]::ReadAllText((Join-Path $staging 'generated_plugins.cmake'))
    if (-not $routed.Contains($copies['media_kit_libs_windows_video-1.0.11'].Replace('\', '/')) -or
        (Test-Path -LiteralPath (Join-Path $copies['media_kit_libs_windows_video-1.0.11'] 'removed-source.txt'))) { throw 'Removed source survived in the selected copy' }

    $sourceCmake = Join-Path $root 'sources/media_kit_libs_windows_video/windows/CMakeLists.txt'
    [IO.File]::AppendAllText($sourceCmake, "`n# unreviewed change`n", $utf8)
    Assert-Fails { Prepare-Plugins } 'refusing to patch an unreviewed dependency'
    # Reset fixture source first so the version rejection is reached.
    [IO.File]::WriteAllText($sourceCmake, [IO.File]::ReadAllText($mediaCmake).Replace(' POST_BUILD', ''), $utf8)
    $unexpectedVersion = Join-Path $root 'sources/media_kit_libs_windows_video/pubspec.yaml'
    $manifest = [IO.File]::ReadAllText($unexpectedVersion)
    [IO.File]::WriteAllText($unexpectedVersion, $manifest.Replace('version: 1.0.11', 'version: 9.9.9'), $utf8)
    Assert-Fails { Prepare-Plugins } 'Unsupported media_kit_libs_windows_video version'
    [IO.File]::WriteAllText($unexpectedVersion, $manifest, $utf8)
    [IO.File]::WriteAllText($generatedPath, $generated.Replace('add_subdirectory(flutter/ephemeral/.plugin_symlinks/${ffi_plugin}/windows plugins/${ffi_plugin})', '# changed Flutter routing'), $utf8)
    Assert-Fails { Prepare-Plugins } 'Expected exactly one patch location'
    Write-Host 'PASS: isolated copies, licenses, regeneration, repeat preparation, source immutability, hidden paths, fail-closed resolution, and dependency pin rejection.'
} finally {
    # This test owns exactly this absolute temporary directory.
    $tempPrefix = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd([char[]]@('\', '/')) + [IO.Path]::DirectorySeparatorChar
    if (-not $root.StartsWith($tempPrefix + 'windows-plugins-test-', [StringComparison]::OrdinalIgnoreCase)) { throw 'Unsafe test cleanup path' }
    if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
}
# Expected native failures above must not leak into the GitHub Actions pwsh wrapper.
# This is reached only after all assertions and cleanup have succeeded.
$global:LASTEXITCODE = 0

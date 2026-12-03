<#
Runs the real Dart -> FRB -> core checks against the checked-in release.
Requests and persistence remain local to the test's temporary runtime.
Node resolves the checked-in host library from the App version.
#>
[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
if ($args.Count -ne 0) { throw 'Usage: run_rust_host_tests.ps1 (no arguments)' }
$AppDir = Split-Path -Parent $PSScriptRoot
$Library = & node (Join-Path $PSScriptRoot 'prepare_core.cjs') --host-library
if ($LASTEXITCODE -ne 0) { throw 'Precompiled core path resolution failed' }
$env:FQAPP_RUST_HOST_LIB = $Library
Write-Host "==> checked-in precompiled host core: $Library"
Push-Location -LiteralPath $AppDir
try {
    flutter test --no-pub test/rust_host_integration_test.dart
    if ($LASTEXITCODE -ne 0) { throw 'Host integration tests failed' }
}
finally { Pop-Location }

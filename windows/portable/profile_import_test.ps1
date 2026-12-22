# Simulate only the choice and free-space reading. Compile the production
# copy/verification code and exercise actual filesystem sharing and renames.
$ErrorActionPreference = 'Stop'
$id = [Guid]::NewGuid().ToString('N')
$root = Join-Path ([IO.Path]::GetFullPath([IO.Path]::GetTempPath())) "fq-import-$id"
$source = Join-Path $root 'ordinary'
$app = Join-Path $root 'portable'
$profile = Join-Path $app 'profile'
$compiler = "$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\csc.exe"

function Test-ReadingData([string]$phase) {
    flutter test --no-pub --dart-define=FQAPP_IMPORT_RUN=$id --dart-define=FQAPP_IMPORT_PHASE=$phase windows/portable/profile_import_test.dart -r expanded
    if ($LASTEXITCODE) { throw "$phase failed" }
}
function Invoke-Choice([string]$choice, [int]$expected = 0) {
    & "$root\test.exe" $choice
    if ($LASTEXITCODE -ne $expected) { throw "$choice exited $LASTEXITCODE" }
    Write-Output "PASS $choice"
}
function Get-Inventory {
    Get-ChildItem -LiteralPath $source -Recurse -Force -File | Sort-Object FullName | ForEach-Object {
        $_.FullName + ' ' + (Get-FileHash -LiteralPath $_.FullName).Hash
    }
}

Test-ReadingData seed
try {
    [IO.Directory]::CreateDirectory($app) | Out-Null
    @'
using System;
using System.Diagnostics;
using System.IO;
internal static class Trust { internal static string PublicKey = ""; }
internal static class ImportDialog
{
    static readonly string Root = AppDomain.CurrentDomain.BaseDirectory;
    static readonly string App = Path.Combine(Root, "portable");
    static readonly string Source = Path.Combine(Root, "ordinary");
    static readonly string Profile = Path.Combine(App, "profile");
    static string mode;
    static bool called;
    static int reads;

    static long Space() {
        if (mode == "full" || (mode == "fills" && ++reads > 1)) return 1;
        return Int64.MaxValue;
    }
    public static bool Show(long bytes, long required, long available, string problem,
                            Action<Action<int>> import) {
        called = true;
        if (mode == "blocked" || mode == "full") {
            if (problem == null) throw new Exception("Expected refusal");
            return false;
        }
        if (problem != null || bytes <= 0 || required != bytes + (16L << 20))
            throw new Exception("Invalid preview: " + problem);
        if (mode == "cancel") return false;
        if (mode == "fresh") return true;
        import(percent => {
            if ((mode == "kill-copy" && percent > 0 && percent < 90) ||
                (mode == "kill-verify" && percent == 95))
                Process.GetCurrentProcess().Kill();
            if (percent != 95) return;
            if (mode == "race") {
                Directory.CreateDirectory(Profile);
                File.WriteAllText(Path.Combine(Profile, "existing"), "original");
            }
            if (mode == "damage") {
                var dir = Directory.GetDirectories(App, "import-*")[0];
                File.AppendAllText(Path.Combine(dir, "support", "hive", "history.hive"), "damage");
            }
        });
        if (mode == "kill-published") Process.GetCurrentProcess().Kill();
        return true;
    }
    static int Main(string[] args) {
        mode = args[0];
        try {
            bool proceed = ProfileImport.Offer(App, Source, Space);
            if (called == (mode == "skip")) return 3;
            if (proceed != (mode == "fresh" || mode == "skip")) return 4;
            return 0;
        } catch (IOException) {
            return (mode == "locked" || mode == "fills" || mode == "race") ? 0 : 5;
        } catch (InvalidDataException) { return mode == "damage" ? 0 : 6; }
    }
}
'@ | Set-Content -LiteralPath "$root\test.cs" -Encoding utf8
    & $compiler /nologo /platform:x64 /codepage:65001 /r:System.IO.Compression.dll /r:System.IO.Compression.FileSystem.dll /r:System.Web.Extensions.dll "/out:$root\test.exe" "$PSScriptRoot\Package.cs" "$PSScriptRoot\ProfileImport.cs" "$root\test.cs"
    if ($LASTEXITCODE) { throw 'Import test compilation failed' }

    $prefs = "$source\shared_preferences.json"
    $saved = [IO.File]::ReadAllBytes($prefs)
    foreach ($bad in '{"flutter.fqapp_app_lock_enabled_v1":true}', 'invalid') {
        [IO.File]::WriteAllText($prefs, $bad)
        Invoke-Choice blocked
    }
    [IO.File]::WriteAllBytes($prefs, $saved)
    $marker = "$source\hive\.migration-v1.json"
    $journal = [IO.File]::ReadAllBytes($marker)
    [IO.File]::WriteAllText($marker, '{"version":2,"files":{}}')
    Invoke-Choice blocked
    [IO.File]::WriteAllBytes($marker, $journal)
    $link = Join-Path $root 'second-name.json'
    New-Item -ItemType HardLink -Path $link -Target $prefs | Out-Null
    try { Invoke-Choice blocked } finally { [IO.File]::Delete($link) }
    foreach ($bad in 'shelf_enc.hive','shelf.hivec') {
        $file = "$source\hive\$bad"
        [IO.File]::WriteAllText($file, 'incomplete')
        Invoke-Choice blocked
        [IO.File]::Delete($file)
    }
    [IO.File]::WriteAllText("$source\hive\webdav_sync_state.hive", 'excluded')
    [IO.File]::WriteAllText("$source\private.txt", 'excluded')
    $before = Get-Inventory
    foreach ($choice in 'cancel','fresh','full','fills','damage') {
        Invoke-Choice $choice
        if (Test-Path -LiteralPath $profile) { throw 'Unexpected publication' }
    }
    $lock = [IO.File]::Open("$source\hive\shelf.hive", 'Open', 'ReadWrite', 'ReadWrite')
    try { Invoke-Choice locked } finally { $lock.Dispose() }
    Invoke-Choice race
    if ([IO.File]::ReadAllText("$profile\existing") -ne 'original' -or
        @(Get-ChildItem -LiteralPath $profile -Force).Count -ne 1) { throw 'Existing data replaced' }
    Invoke-Choice skip
    [IO.Directory]::Move($profile, "$root\preserved")
    [IO.Directory]::CreateDirectory($profile) | Out-Null
    Invoke-Choice skip
    [IO.Directory]::Move($profile, "$root\empty")
    Invoke-Choice kill-copy -1
    Invoke-Choice kill-verify -1
    if (Test-Path -LiteralPath $profile) { throw 'Partial profile after kill' }
    Invoke-Choice kill-published -1
    Invoke-Choice skip
    if (Compare-Object $before (Get-Inventory)) { throw 'Ordinary data changed' }
    foreach ($name in 'private.txt','support\hive\.migration-v1.json','support\hive\webdav_sync_state.hive') {
        if (Test-Path -LiteralPath "$profile\$name") { throw "Unexpected import $name" }
    }
    Test-ReadingData verify
    Test-ReadingData source
    Write-Output 'PASS independent profiles, original data and offline reading'
} finally {
    $item = Get-Item -LiteralPath $root
    if ($item.FullName -eq $root -and $item.Name -eq "fq-import-$id" -and !$item.LinkType) {
        Remove-Item -LiteralPath $root -Recurse -Force
    }
}

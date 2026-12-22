# Exercise the supervisor with tiny disposable programs. Package signing, the
# actual Flutter bundles and the data stores are tested separately.
param([string]$Base = $env:TEMP)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$top = Join-Path $Base ('launcher test # % ' + [guid]::NewGuid().ToString('N').Substring(0,8))
[IO.Directory]::CreateDirectory($top) | Out-Null
$csc = "$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\csc.exe"
Write-Output "Launcher test $top"
@'
using System;
using System.Diagnostics;
using System.IO;
using System.Threading;

static class Transport {
    public static int Run(string root, string[] args) { return 61; }
}
static class ProfileImport {
    public static bool FirstRun(string root) { throw new Exception("Existing profile must win"); }
}
static class Package {
    public const string Index = "fixture.dll";
    public static void CheckPath(string path) {
        if ((File.Exists(path) || Directory.Exists(path)) &&
            (File.GetAttributes(path) & FileAttributes.ReparsePoint) != 0)
            throw new InvalidDataException("link");
    }
    public static string VerifySlot(string path) {
        return VerifyInventory(Path.Combine(path, Index));
    }
    public static string VerifyInventory(string file) {
        string id = File.ReadAllText(file);
        if (id.Length != 1 || id[0] < '1' || id[0] > '9') throw new InvalidDataException();
        return new string(id[0], 64);
    }
    public static string FileHash(string path) {
        using (var hash = System.Security.Cryptography.SHA256.Create())
            return BitConverter.ToString(hash.ComputeHash(File.ReadAllBytes(path))).Replace("-", "");
    }
    public static void VerifyTransition(string source, string target, string feed) {
        if (File.ReadAllText(feed) != VerifySlot(source)[0] + ">" + VerifySlot(target)[0])
            throw new InvalidDataException("unapproved transition");
    }
    public static void VerifyFallback(string fallback, string feed) {
        if (!File.ReadAllText(feed).StartsWith(VerifySlot(fallback)[0] + ">"))
            throw new InvalidDataException("unapproved rollback");
    }
}
static class Fixture {
    static string Env(string key) { return Environment.GetEnvironmentVariable(key); }
    static int Main() {
        string root = Env("FQ_PORTABLE_ROOT"), slot = Env("FQ_PORTABLE_SLOT");
        string probe = Path.Combine(root, "probe");
        string profile = Path.Combine(root, "profile");
        string id = Process.GetCurrentProcess().Id.ToString();
        string mode = File.ReadAllText(Path.Combine(probe, "mode"));
        string request = Path.Combine(root, "state", "request");
        string active = Path.Combine(root, "state", "active");
        string trigger = Path.Combine(probe, "update");
        string release = Path.Combine(probe, "release");
        string data = Path.Combine(profile, "fixture.txt");
        if (Directory.GetCurrentDirectory() != Path.Combine(root, "versions", slot) ||
            Env("TEMP") != Path.Combine(profile, "temp") || Env("TMP") != Env("TEMP") ||
            Env("APPDATA") != Path.Combine(profile, "roaming") ||
            Env("LOCALAPPDATA") != Path.Combine(profile, "local") ||
            Env("USERPROFILE") != Path.Combine(profile, "user")) return 71;
        if (Package.VerifySlot(Directory.GetCurrentDirectory()) != Env("FQ_PORTABLE_ID")) return 72;
        bool trial = mode != "busy-journal" && File.ReadAllText(active).StartsWith("trial-");
        if (!trial && mode == "close-before-ready") return 0;
        if (!trial && mode == "slow-ready") Thread.Sleep(2300);
        if (!trial && mode == "reopen-crash" && slot == "B") return 41;
        if (trial) {
            if (File.ReadAllText(active) == "trial-" + slot) return 73;
            if (mode == "trial-close") return 0;
            if (mode == "crash") return 41;
            if (mode == "write") { File.WriteAllText(data, "75"); return 42; }
            if (mode == "hang") {
                for (int i = 0; i < 500 && !File.Exists(release); ++i) Thread.Sleep(40);
                return 43;
            }
            if (mode == "bad-pid") id = "0";
        }
        File.WriteAllText(Env("FQ_PORTABLE_READY"), id);
        File.WriteAllText(Path.Combine(probe, "last"), slot + File.ReadAllText(data));
        Thread.Sleep(trial ? 700 : 220);
        if (trial && mode == "post-crash") return 46;
        if (trial && mode == "cascade" && slot == "B") {
            if (File.ReadAllText(active) != "B") return 74;
            File.WriteAllText(Path.Combine(root, "versions", "A", "fixture.dll"), "3");
            File.WriteAllText(Path.Combine(root, "state", "A.signed"), "2>3");
            File.WriteAllText(request, id + " " + Package.FileHash(Path.Combine(root, "state", "A.signed")));
        }
        if (!trial && File.Exists(trigger)) {
            File.Delete(trigger);
            string feed = Path.Combine(root, "state", slot == "A" ? "B.signed" : "A.signed");
            string pin = !File.Exists(feed) || mode == "changed" ? new string('0', 64) : Package.FileHash(feed);
            File.WriteAllText(request, (mode == "wrong" ? "0" : id) + " " + pin);
            if (mode == "exit-source") return 45;
        }
        return 0;
    }
}
'@ | Set-Content -LiteralPath "$top\Fixture.cs" -Encoding ASCII
& $csc /nologo /target:winexe /platform:x64 /main:Fixture "/out:$top\child.exe" "$top\Fixture.cs"
if ($LASTEXITCODE) { throw 'Failed to compile test child' }
& $csc /nologo /target:winexe /platform:x64 /main:Launcher '/define:PORTABLE_FIXTURE;PORTABLE_TEST' "/out:$top\launcher.exe" "$PSScriptRoot\Launcher.cs" "$top\Fixture.cs"
if ($LASTEXITCODE) { throw 'Failed to compile test launcher' }

function Write-Probe($path, $text) { [IO.File]::WriteAllText($path, $text) }
function Read-Probe($path) {
    if ([IO.File]::Exists($path)) {
        $stream = [IO.File]::Open($path, 'Open', 'Read', [IO.FileShare]'ReadWrite, Delete')
        try {
            $reader = [IO.StreamReader]::new($stream)
            try { return $reader.ReadToEnd() } finally { $reader.Dispose() }
        } finally { $stream.Dispose() }
    }
    return ''
}
function Assert-Probe($ok, $reason) {
    if (!$ok) { throw "$caseName $reason $(Read-Probe $events)" }
}
function Open-Shortcut {
    $info = [Diagnostics.ProcessStartInfo]::new()
    $info.UseShellExecute = $true
    $info.FileName = $link
    $info.WindowStyle = 'Hidden'
    $process = [Diagnostics.Process]::Start($info)
    Assert-Probe ($null -ne $process) 'No process returned'
    return $process
}
function Wait-Launcher($process, $code=0) {
    Assert-Probe ($process.WaitForExit(15000)) 'Stuck launcher'
    Assert-Probe ($process.ExitCode -eq $code) "Launcher exited with $($process.ExitCode), expected $code"
    $process.Dispose()
}
function Wait-Probe([scriptblock]$condition, $label) {
    $timer = [Diagnostics.Stopwatch]::StartNew()
    while ($timer.Elapsed.TotalSeconds -lt 12) {
        if (& $condition) { return }
        Start-Sleep -Milliseconds 40
    }
    throw "$caseName timed out waiting for $label $(Read-Probe $events)"
}
function Test-Launcher($caseName, $mode='good', $fault='', $expected='A', [switch]$Reverse) {
    $dir = Join-Path $top $caseName
    $state = "$dir\state"
    $probe = "$dir\probe"
    $events = "$state\events.log"
    foreach ($d in $state,$probe,"$dir\versions\A","$dir\versions\B","$dir\profile") {
        [IO.Directory]::CreateDirectory($d) | Out-Null
    }
    foreach ($slot in 'A','B') {
        Copy-Item -LiteralPath "$top\child.exe" -Destination "$dir\versions\$slot\fqapp.exe"
    }
    Write-Probe "$dir\versions\A\fixture.dll" '1'
    Write-Probe "$dir\versions\B\fixture.dll" '2'
    Write-Probe "$state\B.signed" '1>2'
    Copy-Item -LiteralPath "$top\launcher.exe" -Destination "$dir\fqapp.exe"
    $link = "$dir\Original.lnk"
    $shortcut = (New-Object -ComObject WScript.Shell).CreateShortcut($link)
    $shortcut.TargetPath = "$dir\fqapp.exe"
    $shortcut.WorkingDirectory = $top
    $shortcut.Save()
    Write-Probe "$dir\profile\fixture.txt" '25'
    $source = 'A'
    $target = 'B'
    if ($Reverse) {
        Write-Probe "$probe\mode" 'good'
        Write-Probe "$probe\update" 'go'
        Wait-Launcher (Open-Shortcut)
        Assert-Probe ((Read-Probe "$state\active") -eq 'B') 'First upgrade failed'
        Assert-Probe ((Read-Probe "$state\committed") -eq ('B ' + '2'*64)) 'Wrong first identity'
        $source = 'B'
        $target = 'A'
        Write-Probe $events ''
        Write-Probe "$dir\versions\A\fixture.dll" '3'
        Write-Probe "$state\A.signed" '2>3'
    }
    if ($mode -eq 'missing') { [IO.File]::Delete("$dir\versions\$target\fixture.dll") }
    if ($mode -eq 'unsigned') { [IO.File]::Delete("$state\$target.signed") }
    if ($mode -eq 'wrong-proof') { Write-Probe "$state\$target.signed" '3>4' }
    $fixed = @($link,"$dir\fqapp.exe","$dir\versions\$source\fqapp.exe")
    if ($mode -ne 'cascade') { $fixed += "$dir\versions\$source\fixture.dll" }
    $before = (Get-FileHash -LiteralPath $fixed).Hash -join ','
    Write-Probe "$probe\mode" $mode
    Write-Probe "$probe\fault" $fault
    if ($mode -in 'stale-proof','overwritten','broken-first','no-proof') {
        # B is broken and the original A has already been replaced by the
        # next candidate. Even a replayed authorization must not launch it.
        Write-Probe "$dir\versions\$source\fixture.dll" 'broken'
        if ($mode -eq 'stale-proof') { Write-Probe "$state\B.signed" '3>2' }
        if ($mode -eq 'no-proof') {
            Write-Probe "$dir\versions\A\fixture.dll" '1'
            [IO.File]::Delete("$state\B.signed")
        }
        Wait-Launcher (Open-Shortcut) $(if ($mode -eq 'broken-first') {16} else {14})
        Assert-Probe (!(Read-Probe $events).Contains('child ')) 'Unauthorized fallback'
        "$caseName PASS refused" | Tee-Object -FilePath "$top\results.txt" -Append
        return
    }
    if ($mode -eq 'stale') {
        Write-Probe "$state\request" '1234'
    } elseif ($mode -eq 'torn') {
        Write-Probe "$state\active" 'tri'
    } elseif ($mode -eq 'lost-active') {
        [IO.File]::Delete("$state\active")
    } else {
        Write-Probe "$probe\update" 'go'
    }
    $block = $null
    if ($mode -eq 'locked') {
        $block = [IO.File]::Open("$state\staging.lock",'OpenOrCreate','ReadWrite','None')
    } elseif ($mode -eq 'denied') {
        Write-Probe "$state\active" $source
        [IO.File]::SetAttributes("$state\active",'ReadOnly')
    } elseif ($mode -eq 'denied-commit') {
        [IO.File]::SetAttributes("$state\committed",'ReadOnly')
    } elseif ($mode -eq 'busy-journal') {
        $block = [IO.File]::Open("$state\active",'OpenOrCreate','ReadWrite','None')
    }
    try {
        $process = Open-Shortcut
        if ($fault) {
            Wait-Probe { (Read-Probe "$probe\paused") -eq "$($process.Id) $fault" } $fault
            Assert-Probe ($process.MainModule.FileName -eq "$dir\fqapp.exe") 'Wrong launcher'
            $process.Kill()
            Assert-Probe ($process.WaitForExit(5000)) 'Cannot interrupt test supervisor'
            $process.Dispose()
            Write-Probe "$probe\fault" ''
        }
        if ($mode -eq 'hang') {
            if (!$fault) { Wait-Probe { (Read-Probe $events).Contains("timeout $target") } 'timeout' }
            Wait-Launcher (Open-Shortcut) 13
            Assert-Probe (([regex]::Matches((Read-Probe $events),"child $source ")).Count -eq 1) 'Concurrent writer'
        }
        if ($mode -in 'locked','denied') {
            Wait-Probe { (Read-Probe $events).Contains('trial-error') } 'staging lock failure'
        }
        if ($mode -eq 'busy-journal') {
            Wait-Probe { (Read-Probe $events).Contains('state-error') } 'journal lock failure'
        }
        if ($mode -eq 'denied-commit') {
            Wait-Probe { (Read-Probe $events).Contains('health-error') } 'commit blocked'
        }
    } finally {
        if ($mode -eq 'hang') { Write-Probe "$probe\release" 'yes' }
        if ($mode -eq 'denied') { [IO.File]::SetAttributes("$state\active",'Normal') }
        if ($mode -eq 'denied-commit') { [IO.File]::SetAttributes("$state\committed",'Normal') }
        if ($null -ne $block) { $block.Dispose() }
    }
    if (!$fault) { Wait-Launcher $process $(if ($mode -in 'exit-source','post-crash') {14} else {0}) }
    Wait-Probe {
        try {
            $lease = [IO.File]::Open("$state\exclusive",'Open','ReadWrite','None')
            $lease.Dispose()
            return $true
        } catch [IO.IOException] { return $false }
    } 'child exit'
    if ($mode -eq 'broken') {
        Assert-Probe ((Read-Probe "$state\active") -eq $target) 'Initial commit failed'
        Write-Probe "$dir\versions\$target\fixture.dll" 'corrupted'
    }
    if ($mode -in 'reopen-close','reopen-slow') {
        Assert-Probe ((Read-Probe "$state\active") -eq $target) 'Initial commit failed'
        $identity = Read-Probe "$state\committed"
        Write-Probe "$probe\mode" $(if ($mode -eq 'reopen-close') {'close-before-ready'} else {'slow-ready'})
        Wait-Launcher (Open-Shortcut)
        Assert-Probe ((Read-Probe "$state\committed") -eq $identity) 'Unexpected rollback on normal exit'
        Assert-Probe (![IO.File]::Exists("$state\rollback.txt")) 'Unexpected rollback notice'
        $readyCount = ([regex]::Matches((Read-Probe $events), "ready $target ")).Count
        Assert-Probe ($readyCount -eq $(if ($mode -eq 'reopen-close') {1} else {2})) 'Unexpected readiness count'
        Write-Probe "$probe\mode" 'good'
    }
    Write-Probe "$probe\last" ''
    Wait-Launcher (Open-Shortcut)
    $progress = if ($mode -eq 'write') {'75'} else {'25'}
    Assert-Probe ((Read-Probe "$probe\last") -eq "$expected$progress") 'Wrong slot or lost data'
    $expectedId = (Read-Probe "$dir\versions\$expected\fixture.dll") * 64
    Assert-Probe ((Read-Probe "$state\active") -eq $expected) 'Wrong active slot'
    Assert-Probe ((Read-Probe "$state\committed") -eq "$expected $expectedId") 'Wrong accepted identity'
    $history = Read-Probe $events
    if ($mode -eq 'reopen-crash') {
        Assert-Probe ($history -match "(?s)committed B.*exit B 41.*rollback.*child A ") 'Missing recovery after a startup crash'
    }
    if ($mode -in 'stale','torn','lost-active','locked','denied','busy-journal','exit-source','wrong','missing','unsigned','wrong-proof','changed') {
        Assert-Probe (!$history.Contains("child $target ")) 'Unauthorized launch'
    }
    if ($mode -eq 'hang' -and !$fault) {
        Assert-Probe ($history -match "(?s)exit $target 43.*child $source ") 'Premature rollback'
    }
    if ($mode -eq 'cascade') {
        Assert-Probe ($history -match '(?s)committed B.*committed A' -and $expectedId -eq '3'*64) 'Failed to update twice'
    } elseif ($expected -eq $target) {
        Assert-Probe ($history.Contains("accepted $target")) 'Missing commit'
    } elseif ($mode -notin 'wrong','lost-active') {
        Assert-Probe ([IO.File]::Exists("$state\rollback.txt")) 'Missing rollback notice'
    }
    Assert-Probe ($before -eq ((Get-FileHash -LiteralPath $fixed).Hash -join ',')) 'Original files changed'
    "$caseName PASS reopened=$expected" | Tee-Object -FilePath "$top\results.txt" -Append
}

Test-Launcher '01-pending' good 'trial B'
Test-Launcher '02-bad-slot' missing
Test-Launcher '03-early-exit' crash
Test-Launcher '04-after-spawn' good 'after-spawn'
Test-Launcher '05-before-commit' good 'before-commit'
Test-Launcher '06-after-commit' good 'committed B' B
Test-Launcher '07-rollback' crash rollback
Test-Launcher '08-timeout' hang
Test-Launcher '09-orphan-lock' hang 'after-spawn'
Test-Launcher '10-torn' torn
Test-Launcher '11-write' write
Test-Launcher '12-success' good '' B
Test-Launcher '13-stale-request' stale
Test-Launcher '14-wrong-request' wrong
Test-Launcher '15-wrong-receipt' bad-pid
Test-Launcher '16-exit-A' exit-source
Test-Launcher '17-locked' locked
Test-Launcher '18-broken-committed' broken
Test-Launcher '19-read-only' denied
Test-Launcher '20-busy-journal' busy-journal
Test-Launcher '21-no-feed' unsigned
Test-Launcher '22-broken-first' broken-first
Test-Launcher '23-repeat' cascade
Test-Launcher '24-commit-window' good 'accepted B' B
Test-Launcher '25-post-commit-crash' post-crash '' B
Test-Launcher '26-reverse' good '' A -Reverse
Test-Launcher '27-reverse-pending' good 'trial A' B -Reverse
Test-Launcher '28-reverse-rollback' crash rollback B -Reverse
Test-Launcher '29-reverse-commit' good 'accepted A' A -Reverse
Test-Launcher '30-reverse-timeout' hang '' B -Reverse
Test-Launcher '31-reverse-broken' broken '' B -Reverse
Test-Launcher '32-reverse-busy' busy-journal '' B -Reverse
Test-Launcher '33-reverse-overwritten' overwritten '' B -Reverse
Test-Launcher '34-reverse-stale-proof' stale-proof '' B -Reverse
Test-Launcher '35-reverse-wrong-proof' wrong-proof '' B -Reverse
Test-Launcher '36-reverse-torn' torn '' B -Reverse
Test-Launcher '37-reverse-lost' lost-active '' B -Reverse
Test-Launcher '38-reverse-no-proof' no-proof '' B -Reverse
Test-Launcher '39-reverse-blocked' denied-commit '' B -Reverse
Test-Launcher '40-reverse-write' write '' B -Reverse
Test-Launcher '41-changed-after-confirmation' changed
Test-Launcher '42-committed-early-close' reopen-close '' B
Test-Launcher '43-committed-slow-start' reopen-slow '' A -Reverse
Test-Launcher '44-trial-early-close' trial-close
Test-Launcher '45-committed-startup-crash' reopen-crash

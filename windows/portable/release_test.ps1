# End-to-end test with ephemeral keys, disposable Windows programs and a
# local server. The real launcher and signer never see a network override.
$ErrorActionPreference = 'Stop'
$compiler = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
$work = Join-Path ([IO.Path]::GetFullPath([IO.Path]::GetTempPath())) ('fq-flow-' + [Guid]::NewGuid().ToString('N'))
$tools = Join-Path $work 'tools'
$payload = Join-Path $work 'payload'
$key = [Security.Cryptography.RSA]::Create(3072)

function Invoke-PortableSignature([string[]]$Arguments) {
    $key.ToXmlString($true) | & "$tools\Signer.exe" @Arguments
    if ($LASTEXITCODE) { throw 'Test signing failed' }
}
function Get-Digest([string]$File) { (Get-FileHash -LiteralPath $File).Hash.ToLowerInvariant() }
try {
    [IO.Directory]::CreateDirectory("$payload\data") | Out-Null
    & "$PSScriptRoot\build.ps1" -PublicKey $key.ToXmlString($false) -OutDir $tools
    # The test-only download helper is outside every release archive.
    & $compiler /nologo /optimize+ /platform:x64 /codepage:65001 /target:winexe /define:PORTABLE_TEST /r:System.IO.Compression.dll /r:System.IO.Compression.FileSystem.dll "/out:$work\download.exe" "$PSScriptRoot\Package.cs" "$tools\Trust.cs" "$PSScriptRoot\Launcher.cs" "$PSScriptRoot\Transport.cs" `
        /r:System.Drawing.dll /r:System.Windows.Forms.dll /r:System.Web.Extensions.dll "$PSScriptRoot\ProfileImport.cs" "$PSScriptRoot\ImportDialog.cs"
    if ($LASTEXITCODE) { throw 'Test helper compilation failed' }
    @'
using System;
using System.Diagnostics;
using System.IO;
using System.Threading;
class Reader {
    static int Main() {
        var root = Environment.GetEnvironmentVariable("FQ_PORTABLE_ROOT");
        var slot = Environment.GetEnvironmentVariable("FQ_PORTABLE_SLOT");
        var ready = Environment.GetEnvironmentVariable("FQ_PORTABLE_READY");
        var pid = Process.GetCurrentProcess().Id.ToString();
        string data = Path.Combine(root, "profile", "test.txt");
        string build = File.ReadAllText(Path.Combine("data", "app.so"));
        string prior = File.Exists(data) ? File.ReadAllText(data) : "-";
        File.AppendAllText(Path.Combine(root, "events"), slot + build + prior + "\n");
        string action = Path.Combine(root, "action");
        if (File.Exists(action) && File.ReadAllText(action) == "fail-" + build) {
            File.Delete(action);
            File.WriteAllText(data, build);
            return 7;
        }
        File.WriteAllText(ready, pid);
        Thread.Sleep(650);
        if (File.Exists(action) && File.ReadAllText(action) == "go-" + build) {
            File.Delete(action);
            File.WriteAllText(data, build);
            string manifest = Path.Combine(root, "state", slot == "A" ? "B.signed" : "A.signed");
            using (var sha = System.Security.Cryptography.SHA256.Create()) {
                string hash = BitConverter.ToString(sha.ComputeHash(File.ReadAllBytes(manifest))).Replace("-", "").ToLowerInvariant();
                File.WriteAllText(Path.Combine(root, "state", "request"), pid + " " + hash);
            }
        }
        return 0;
    }
}
'@ | Set-Content -LiteralPath "$work\Reader.cs" -Encoding ascii
    & $compiler /nologo /platform:x64 /target:winexe "/out:$payload\fqapp.exe" "$work\Reader.cs"
    if ($LASTEXITCODE) { throw 'Fixture compilation failed' }
    foreach ($file in 'flutter_windows.dll','fqapi_core.dll','fq_plugin_host.dll','libmpv-2.dll') {
        Copy-Item -LiteralPath "$payload\fqapp.exe" -Destination "$payload\$file"
    }
    # Keep a partial response large enough to exercise durable progress.
    $fixture = [byte[]]::new(1536KB)
    [System.Random]::new(74).NextBytes($fixture)
    [IO.File]::WriteAllBytes("$payload\data\fixture.bin", $fixture)
    foreach ($i in 1,2,3) {
        $release = Join-Path $work "release$i"
        $normal = "$work\base$i.zip"
        [IO.File]::WriteAllText("$payload\data\app.so", "$i")
        # Both builds reuse the same staging directory, as in windows.yml.
        Copy-Item -LiteralPath "$PSScriptRoot\..\..\WINDOWS.md" -Destination "$payload\使用说明.md" -Force
        [IO.Compression.ZipFile]::CreateFromDirectory($payload,$normal)
        Copy-Item -LiteralPath "$PSScriptRoot\USER_GUIDE.md" -Destination "$payload\使用说明.md" -Force
        Invoke-PortableSignature @('pack','preview',("$i" * 40),'1.0.207',$normal,$payload,$release)
        $zip = Join-Path $release 'fqapp-windows-portable-v1.0.207.zip'
        [IO.Compression.ZipFile]::ExtractToDirectory($zip,"$release\unpacked")
        $slot = "$release\unpacked\versions\A"
        if ((Get-Digest "$slot\使用说明.md") -ne (Get-Digest "$PSScriptRoot\USER_GUIDE.md")) {
            throw 'Wrong portable guide in signed ZIP'
        }
        $target = Get-Digest "$slot\slot.signed"
        if ($i -gt 1) {
            Invoke-PortableSignature @('approve',$zip,(Get-Digest $zip),$target,$prior,$source)
        }
        $prior = $slot
        $source = $target
    }
    & "$PSScriptRoot/preview_reuse_test.ps1" -Work $work -PublicKey $key.ToXmlString($false)
    & "$PSScriptRoot/preview_pack_test.ps1" -Work $work
    # Skip first-run discovery in the production launcher, even on a developer's PC.
    [IO.Directory]::CreateDirectory("$work\release1\unpacked\profile") | Out-Null
    python "$PSScriptRoot\release_test.py" $work
    if ($LASTEXITCODE) { throw 'Update/recovery round-trip failed' }
} finally {
    $key.Dispose()
    $item = Get-Item -LiteralPath $work
    if ($item.FullName -eq $work -and $item.Name -match '^fq-flow-[a-f0-9]{32}$' -and !$item.LinkType) {
        Remove-Item -LiteralPath $work -Recurse -Force
    }
}

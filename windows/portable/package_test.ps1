# Exercise signature, exact source/target binding and Windows ZIP path rules.
# Each bad ZIP is re-signed so the path tests reach the extraction checks.
$ErrorActionPreference = 'Stop'
$compiler = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
$temp = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
$scratch = Join-Path $temp ('fq-package-test-' + [Guid]::NewGuid().ToString('N'))
New-Item -Path $scratch -ItemType Directory | Out-Null
try {
    $source = @'
using System;
using System.Collections.Generic;
using System.IO;
using System.IO.Compression;
using System.Reflection;
using System.Security.Cryptography;

internal static class Trust { internal static string PublicKey; }
internal static class PackageTests
{
    static RSACryptoServiceProvider key;
    static string root, a, b, zip, source, target, feed;
    static int count;
    static readonly string current = new String('a',40);
    static readonly string revision = new String('b',40);
    static readonly string normal = new String('1',64);
    static readonly Package.Build build = new Package.Build("preview " + revision + " 1.0.207 " + normal);
    static void MakeFeed(string from, string to) {
        File.Delete(feed);
        Signer.MakeFeed(key, zip, feed, build, to, new string[] { from });
    }
    static string[] Args() {
        return new string[] { "--check", "preview", current, revision, "1.0.207", normal,
            Package.FileHash(zip), new FileInfo(zip).Length.ToString(), Package.FileHash(feed) };
    }

    static void Reject(string test, Action body)
    {
        try { body(); }
        catch (InvalidDataException e)
        {
            Console.WriteLine("PASS reject " + test + " (" + e.Message + ")");
            ++count;
            return;
        }
        throw new Exception("Unexpectedly accepted " + test);
    }

    static string Slot(string dir, string stamp)
    {
        File.Delete(Path.Combine(dir, Package.Index));
        var lines = new List<string>{Package.SlotHeader, stamp};
        foreach (string name in Package.Files(dir, ""))
        {
            if (name == Package.Index) continue;
            string file = Path.Combine(dir, name);
            lines.Add(Package.FileHash(file) + " " + new FileInfo(file).Length + " " + name);
        }
        return Signer.Sign(key, Path.Combine(dir, Package.Index), String.Join("\n", lines));
    }

    static void MakeZip(Action<ZipArchive> mutate)
    {
        using (var output = File.Create(zip))
        using (var archive = new ZipArchive(output, ZipArchiveMode.Create, false, Package.Utf8))
        {
            archive.CreateEntryFromFile(Assembly.GetExecutingAssembly().Location, "fqapp.exe");
            foreach (string name in Package.Files(b, ""))
                archive.CreateEntryFromFile(Path.Combine(b, name), "versions/A/" + name);
            if (mutate != null) mutate(archive);
        }
        MakeFeed(source, target);
    }

    static void Extract()
    {
        var dest = Path.Combine(root, Guid.NewGuid().ToString("N"));
        Package.Extract(feed, a, zip, dest, new Package.Offer(Args()));
        if (Package.VerifySlot(dest) != target) throw new Exception("Missing target");
    }

    static void Run()
    {
        a = Path.Combine(root, "source");
        b = Path.Combine(root, "target");
        zip = Path.Combine(root, build.Archive);
        feed = Path.Combine(root, "feed.signed");
        foreach (string dir in new[] { a, b })
        {
            Directory.CreateDirectory(Path.Combine(dir, "data"));
            foreach (string name in new[] { "fqapp.exe", "flutter_windows.dll", "fqapi_core.dll",
                                             "fq_plugin_host.dll", "libmpv-2.dll" })
                File.Copy(Assembly.GetExecutingAssembly().Location, Path.Combine(dir, name));
            File.WriteAllText(Path.Combine(dir, "data", "app.so"), dir);
            File.WriteAllText(Path.Combine(dir, "data", "test # % 书.txt"), "ok");
        }
        source = Slot(a, "preview " + current + " 1.0.207 " + normal);
        target = Slot(b, build.ToString());
        MakeZip(null);
        if (Package.VerifyFeed(feed, a, new Package.Offer(Args())) != new FileInfo(zip).Length)
            throw new Exception("Unexpected transfer size");
        Extract();
        Console.WriteLine("PASS signed 1 -> 2 round-trip");
        Package.VerifyTransition(a, b, feed);
        Package.VerifyFallback(a, feed);
        Reject("fallback to an unapproved build", () => Package.VerifyFallback(b, feed));
        Reject("wrong transition", () => Package.VerifyTransition(a, a, feed));
        var changed = new string[] { "", "release", revision, current, "1.0.206", new string('9',64),
            new string('0',64), "1", new string('0',64) };
        for (int i=1; i<=8; ++i) {
            var offer = Args();
            offer[i] = changed[i];
            Reject("changed confirmation field " + i, () => Package.VerifyFeed(feed, a, new Package.Offer(offer)));
        }
        var before = new Package.Build("release " + current + " 1.0.207 " + normal);
        new Package.Build("release " + revision + " 1.0.208 " + normal).CheckUpgradeFrom(before);
        Reject("stable downgrade", () => new Package.Build("release " + revision + " 1.0.206 " + normal).CheckUpgradeFrom(before));
        Reject("same stable version", () => new Package.Build("release " + revision + " 1.0.207 " + normal).CheckUpgradeFrom(before));
        Reject("cross-channel", () => build.CheckUpgradeFrom(before));
        Reject("preview version rollback", () => build.CheckUpgradeFrom(new Package.Build("preview " + current + " 1.0.208 " + normal)));
        Reject("malformed version", () => new Package.Build("release " + revision + " 01.0.207 " + normal));
        Reject("unknown channel", () => new Package.Build("local " + revision + " 1.0.207 " + normal));
        Reject("replay", () => Package.VerifyFeed(feed, b, null));
        using (var foreign = Package.Key())
        {
            Trust.PublicKey = foreign.ToXmlString(false);
            Reject("foreign signer", () => Package.VerifyFeed(feed, a, new Package.Offer(Args())));
            Trust.PublicKey = key.ToXmlString(false);
        }
        Reject("nonempty destination", () => Package.Extract(feed, a, zip, b, null));
        File.AppendAllText(feed, "x");
        Reject("tampered feed", Extract);
        MakeFeed(new String('0',64), target);
        Reject("different signed source", Extract);
        MakeFeed(source, new String('0',64));
        Reject("different signed target", Extract);
        MakeFeed(source, target);
        byte[] bytes = File.ReadAllBytes(zip);
        bytes[0] ^= 1;
        File.WriteAllBytes(zip, bytes);
        Reject("tampered ZIP of same length", Extract);
        File.WriteAllBytes(zip, new byte[1]);
        Reject("truncated ZIP", Extract);
        foreach (var name in new[] { "../outside", "/absolute", @"\\server\share",
            @"data\..\outside", "d:/abs", "data/file:stream", "CON.txt", "Lpt1",
            "data/aux .dat", "name.", "name ", "data//bad", "./other", "DATA/App.so",
            "data/app.so", "extra.dll" })
        {
            MakeZip(z => z.CreateEntry("versions/A/" + name));
            Reject(name, Extract);
        }
        if (File.Exists(Path.Combine(root, "outside"))) throw new Exception("Escaped temporary slot");
        foreach (string outside in new string[] { "state/active", "profile/shelf.hive", "versions/B/test", "FQAPP.EXE" }) {
            MakeZip(z => z.CreateEntry(outside));
            Reject(outside, Extract);
        }
        MakeZip(z => z.CreateEntry("versions/A/junction").ExternalAttributes = (int)FileAttributes.ReparsePoint);
        Reject("reparse entry", Extract);
        MakeZip(z => z.CreateEntry("versions/A/symlink").ExternalAttributes = unchecked((int)0xa1ff0000));
        Reject("Unix link", Extract);
        MakeZip(z => { for (int i=0; i<8192; ++i) z.CreateEntry("f" + i); });
        Reject("excess entries", Extract);
        File.AppendAllText(Path.Combine(b, "data", "app.so"), "!");
        MakeZip(null);
        Reject("modified AOT in re-signed ZIP", Extract);
        target = Slot(b, "preview " + current + " 1.0.207 " + normal);
        MakeZip(null);
        Reject("mislabeled target", Extract);
        string pe = Path.Combine(b, "fqapp.exe");
        bytes = File.ReadAllBytes(pe);
        int machine = BitConverter.ToInt32(bytes, 60) + 4;
        bytes[machine] = 0x4c;
        bytes[machine + 1] = 0x01;
        File.WriteAllBytes(pe, bytes);
        target = Slot(b, build.ToString());
        MakeZip(null);
        Reject("signed x86 image", Extract);
        File.AppendAllText(Path.Combine(a, Package.Index), "x");
        Reject("tampered inner signature", Extract);
        File.Delete(Path.Combine(a, Package.Index));
        try { Package.VerifySlot(a); throw new Exception("Unsigned legacy slot accepted"); }
        catch (FileNotFoundException) { ++count; }
        Console.WriteLine("PASS " + count + " negative checks");
    }

    public static int Main(string[] args)
    {
        try
        {
            root = args[0];
            using (key = Package.Key())
            {
                Trust.PublicKey = key.ToXmlString(false);
                Run();
            }
            return 0;
        }
        catch (Exception e) { Console.Error.WriteLine(e); return 1; }
    }
}
'@
    $source | Set-Content -LiteralPath "$scratch\Test.cs" -Encoding UTF8
    & $compiler /nologo /codepage:65001 /platform:x64 /main:PackageTests /r:System.IO.Compression.dll /r:System.IO.Compression.FileSystem.dll "/out:$scratch\Test.exe" "$PSScriptRoot\Package.cs" "$PSScriptRoot\Signer.cs" "$scratch\Test.cs"
    if ($LASTEXITCODE) { throw "Package test compilation failed" }
    & "$scratch\Test.exe" $scratch
    if ($LASTEXITCODE) { throw "Package checks failed" }
} finally {
    $item = Get-Item -LiteralPath $scratch
    if ($item.FullName -eq $scratch -and $item.Parent.FullName -eq $temp.TrimEnd('\') -and
        $item.Name -match '^fq-package-test-[a-f0-9]{32}$' -and !$item.LinkType) {
        Remove-Item -LiteralPath $scratch -Recurse -Force
    }
}

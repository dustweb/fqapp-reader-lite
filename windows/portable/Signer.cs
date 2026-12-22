// Compile only in the protected packaging environment. No signing code or
// secret material is linked into the updater. Build inputs are never executed.
using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.IO.Compression;
using System.Security.Cryptography;

internal static class Signer
{
    internal static string Sign(RSACryptoServiceProvider key, string path, string text)
    {
        var signature = Convert.ToBase64String(key.SignData(Package.Utf8.GetBytes(text), "SHA256"));
        using (var stream = File.Open(path, FileMode.CreateNew, FileAccess.Write, FileShare.None))
        using (var writer = new StreamWriter(stream, Package.Utf8))
            writer.Write(signature + "\n" + text);
        return Package.FileHash(path);
    }

    private static string Length(string path)
    {
        return new FileInfo(path).Length.ToString(CultureInfo.InvariantCulture);
    }

    internal static string Prepare(RSACryptoServiceProvider key, string from, string to,
                                   Package.Build build)
    {
        Package.CheckPath(from);
        Directory.CreateDirectory(to);
        var files = new List<string>(Package.Files(from, ""));
        files.Sort(StringComparer.Ordinal);
        var lines = new List<string> { Package.SlotHeader, build.ToString() };
        foreach (string name in files)
        {
            if (name.Equals(Package.Index, StringComparison.OrdinalIgnoreCase))
                throw new InvalidDataException("Do not re-sign historic artifacts");
            var path = Path.Combine(to, name);
            Directory.CreateDirectory(Path.GetDirectoryName(path));
            File.Copy(Path.Combine(from, name), path);
            lines.Add(Package.FileHash(path) + " " + Length(path) + " " + name);
        }
        Sign(key, Path.Combine(to, Package.Index), String.Join("\n", lines));
        return Package.VerifySlot(to);
    }

    internal static void MakeFeed(RSACryptoServiceProvider key, string zip, string destination,
                                  Package.Build build, string targetId, string[] approved)
    {
        var lines = new List<string> {
            Package.FeedHeader, build.ToString(), targetId, build.Archive,
            Package.FileHash(zip), Length(zip)
        };
        lines.AddRange(approved);
        Sign(key, destination, String.Join("\n", lines));
    }

    // Signing the inner inventory must precede hashing the final archive.
    private static void Pack(RSACryptoServiceProvider key, string[] args, string scratch)
    {
        var build = new Package.Build(String.Join(" ", args[1], args[2], args[3],
                                                   Package.FileHash(args[4])));
        string dest = Path.GetFullPath(args[6]);
        string launcher = Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "fqapp.exe");
        var targetId = Prepare(key, Path.GetFullPath(args[5]), scratch, build);
        Directory.CreateDirectory(dest);
        string zip = Path.Combine(dest, build.Archive);
        using (var stream = new FileStream(zip, FileMode.CreateNew, FileAccess.Write))
        using (var archive = new ZipArchive(stream, ZipArchiveMode.Create, false, Package.Utf8))
        {
            archive.CreateEntryFromFile(launcher, "fqapp.exe");
            foreach (var name in Package.Files(scratch, ""))
                archive.CreateEntryFromFile(Path.Combine(scratch, name), "versions/A/" + name);
        }
        Console.WriteLine("Inventory {0}\nZIP {1}", targetId, Package.FileHash(zip));
    }

    // A separate explicit approval is required for each tested source -> target.
    // The initial ZIP alone (or re-uploading an unsigned old ZIP) grants none.
    private static void Approve(RSACryptoServiceProvider key, string[] args, string scratch)
    {
        string zip = Path.GetFullPath(args[1]);
        using (var stream = File.OpenRead(zip))
        {
            if (Package.FileHash(zip) != args[2] || stream.Length > (512L << 20))
                throw new InvalidDataException("Unrecognized final ZIP");
            using (var archive = new ZipArchive(stream, ZipArchiveMode.Read, true, Package.Utf8))
                Package.Unpack(archive, scratch);
            string targetId;
            var build = Package.Slot(scratch, out targetId);
            if (targetId != args[3] || Path.GetFileName(zip) != build.Archive)
                throw new InvalidDataException("Wrong target");
            var sources = new List<string>();
            for (int i = 4; i < args.Length; i += 2)
            {
                string id;
                var prior = Package.Slot(Path.GetFullPath(args[i]), out id);
                build.CheckUpgradeFrom(prior);
                if (id != args[i+1] || sources.Contains(id))
                    throw new InvalidDataException("Missing or duplicate source approval");
                sources.Add(id);
            }
            string staged = Path.Combine(scratch, "release.signed");
            MakeFeed(key, zip, staged, build, targetId, sources.ToArray());
            for (int i = 4; i < args.Length; i += 2)
                Package.VerifyFeed(staged, Path.GetFullPath(args[i]), null);
            File.Copy(staged, zip + ".signed");
            Console.WriteLine("Manifest {0}", Package.FileHash(staged));
        }
    }

    public static int Main(string[] args)
    {
        try
        {
            bool pack = args.Length == 7 && args[0] == "pack";
            bool approve = args.Length >= 6 && args.Length % 2 == 0 && args[0] == "approve";
            if ((!pack && !approve) || !Console.IsInputRedirected) return 2;
            using (var key = Package.Key())
            {
                key.FromXmlString(Console.In.ReadToEnd().Trim());
                if (key.PublicOnly || key.KeySize != 3072 || key.ToXmlString(false) != Trust.PublicKey)
                    throw new InvalidDataException("Unexpected signing key");
                string scratch = Path.Combine(Path.GetTempPath(), "fq-sign-" + Guid.NewGuid().ToString("N"));
                Package.CheckPath(scratch);
                Directory.CreateDirectory(scratch);
                try
                {
                    if (pack) Pack(key, args, scratch);
                    else Approve(key, args, scratch);
                }
                finally { Directory.Delete(scratch, true); }
            }
            return 0;
        }
        catch (Exception e)
        {
            Console.Error.WriteLine("Signing failed ({0})", e.GetType().Name);
            return 1;
        }
    }
}

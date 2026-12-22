// .NET Framework 4.8. The launcher compiles in the release public key.
// A slot is an immutable program directory. Never point this at the user profile.
using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.IO.Compression;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;

internal static class Package
{
    internal const string Index = "slot.signed";
    internal const string SlotHeader = "fqapp-slot-v1 windows-x64 ch6vip/novel-sound";
    internal const string FeedHeader = "fqapp-feed-v1 windows-x64 ch6vip/novel-sound";
    internal static readonly Encoding Utf8 = new UTF8Encoding(false, true);
    private const int MaxEntries = 8192;
    private const long MaxFile = 512L << 20;
    private const long MaxTotal = 1024L << 20;
    private static readonly Regex Digest = new Regex(@"\A[0-9a-f]{64}\z");
    private static readonly Regex Device = new Regex(
        @"\A(?:con|prn|aux|nul|conin\$|conout\$|(?:com|lpt)[0-9\u00b9\u00b2\u00b3]) *(?:\.|\z)",
        RegexOptions.CultureInvariant | RegexOptions.IgnoreCase);

    // These fields describe the actual Windows build, independent of the
    // release's mutable tag and the repository's most recent commit.
    internal sealed class Build
    {
        internal readonly string Channel, Revision, Number, WindowsHash;
        internal string Archive { get { return "fqapp-windows-portable-v" + Number + ".zip"; } }
        internal string Tag { get { return Channel == "preview" ? "preview" : "v" + Number; } }
        public override string ToString() {
            return String.Join(" ", Channel, Revision, Number, WindowsHash);
        }

        internal Build(string line)
        {
            var f = line.Split(' ');
            Require(f.Length == 4 && (f[0] == "release" || f[0] == "preview") &&
                Regex.IsMatch(f[1], @"\A[a-f0-9]{40}\z") &&
                Regex.IsMatch(f[2], @"\A(0|[1-9][0-9]{0,8})(\.(0|[1-9][0-9]{0,8})){2}\z") &&
                Digest.IsMatch(f[3]), "Invalid Windows build");
            Channel = f[0]; Revision = f[1]; Number = f[2]; WindowsHash = f[3];
        }

        internal void CheckUpgradeFrom(Build source)
        {
            var order = new Version(Number).CompareTo(new Version(source.Number));
            Require(Channel == source.Channel && Revision != source.Revision &&
                (order > 0 || (Channel == "preview" && order == 0)),
                "Cross-channel, duplicate or older release");
        }
    }

    // Pins from the same GitHub response that the user confirmed. No
    // filename, URL or redirect target is accepted from the command line.
    internal sealed class Offer
    {
        internal readonly Build Target;
        internal readonly string Current, ZipHash, FeedHash;
        internal readonly long Length;
        internal Offer(string[] args)
        {
            Require(args.Length == 9 && Regex.IsMatch(args[2], @"\A[a-f0-9]{40}\z") &&
                    Digest.IsMatch(args[6]) && Digest.IsMatch(args[8]), "Invalid release metadata");
            Target = new Build(String.Join(" ", args[1], args[3], args[4], args[5]));
            Current = args[2]; ZipHash = args[6]; Length = Size(args[7]); FeedHash = args[8];
            Require(Length > 0, "Empty release");
        }
    }

    // Keep human-readable details local. The helper sends only these fixed
    // categories to the UI, never an exception message or a file name.
    internal enum Failure { VERIFY, SIGNATURE, INCOMPATIBLE, CHANGED, CORRUPT }

    internal static InvalidDataException Invalid(string message, Failure reason)
    {
        var error = new InvalidDataException(message);
        error.Data[typeof(Failure)] = reason;
        return error;
    }

    private static void Require(bool ok, string message, Failure reason = Failure.VERIFY)
    {
        if (!ok) throw Invalid(message, reason);
    }

    internal static Failure Reason(Exception error)
    {
        var reason = error.Data[typeof(Failure)];
        return reason is Failure ? (Failure)reason : Failure.VERIFY;
    }

    // Only local absolute paths. A missing leaf is allowed when creating a file.
    public static void CheckPath(string path)
    {
        Require(path.Length >= 3 && path[1] == ':' && path[2] == '\\' &&
                path.IndexOf(':', 2) < 0 && Path.GetFullPath(path) == path,
                "Expected an absolute local path");
        for (string p = path; p != null; p = Path.GetDirectoryName(p))
        {
            FileAttributes attr;
            try { attr = File.GetAttributes(p); }
            catch (FileNotFoundException) { if (p == path) continue; throw; }
            catch (DirectoryNotFoundException) { if (p == path) continue; throw; }
            Require((attr & FileAttributes.ReparsePoint) == 0, "Refusing a linked path");
        }
    }

    private static void CheckName(string name)
    {
        Require(name.Length <= 240 && name.IndexOf('\\') < 0, "Invalid package path");
        foreach (string part in name.Split('/'))
            Require(part.Length != 0 && part != "." && part != ".." &&
                    !part.EndsWith(" ", StringComparison.Ordinal) &&
                    !part.EndsWith(".", StringComparison.Ordinal) &&
                    part.IndexOfAny(Path.GetInvalidFileNameChars()) < 0 &&
                    !Device.IsMatch(part), "Unsafe Windows package name");
    }

    internal static IEnumerable<string> Files(string dir, string prefix)
    {
        foreach (var path in Directory.EnumerateFileSystemEntries(dir))
        {
            var attributes = File.GetAttributes(path);
            Require((attributes & FileAttributes.ReparsePoint) == 0, "Linked slot entry");
            string name = prefix + Path.GetFileName(path);
            CheckName(name);
            if ((attributes & FileAttributes.Directory) == 0)
                yield return name;
            else
                foreach (var child in Files(path, name + "/")) yield return child;
        }
    }

    private static string Hex(byte[] data)
    {
        return BitConverter.ToString(data).Replace("-", "").ToLowerInvariant();
    }

    private static string Hash(Stream stream)
    {
        using (var sha = SHA256.Create()) return Hex(sha.ComputeHash(stream));
    }

    internal static string FileHash(string file)
    {
        using (var input = File.OpenRead(file)) return Hash(input);
    }

    internal static RSACryptoServiceProvider Key()
    {
        var rsa = new RSACryptoServiceProvider(3072,
            new CspParameters(24) { Flags = CspProviderFlags.CreateEphemeralKey });
        rsa.PersistKeyInCsp = false;
        return rsa;
    }

    // Signature line followed by the exact UTF-8 payload (LF, no BOM).
    // Verify the bytes before interpreting any untrusted path or length.
    private static string[] Signed(string file, int limit, out string identity)
    {
        CheckPath(file);
        byte[] envelope;
        using (var stream = File.OpenRead(file))
        using (var reader = new BinaryReader(stream))
        {
            Require(stream.Length > 513 && stream.Length <= limit, "Invalid metadata size");
            envelope = reader.ReadBytes((int)stream.Length);
        }
        Require(envelope[512] == 10, "Invalid signature line", Failure.SIGNATURE);
        byte[] signature;
        try { signature = Convert.FromBase64String(Encoding.ASCII.GetString(envelope, 0, 512)); }
        catch (FormatException) { throw Invalid("Invalid signature encoding", Failure.SIGNATURE); }
        using (var rsa = Key())
        using (var sha = SHA256.Create())
        {
            rsa.FromXmlString(Trust.PublicKey);
            var hash = sha.ComputeHash(envelope, 513, envelope.Length - 513);
            Require(rsa.KeySize == 3072 && signature.Length == 384 && rsa.VerifyHash(hash,
                    CryptoConfig.MapNameToOID("SHA256"), signature), "Invalid update signature", Failure.SIGNATURE);
            identity = Hex(sha.ComputeHash(envelope));
        }
        return Utf8.GetString(envelope, 513, envelope.Length - 513).Split('\n');
    }

    private static long Size(string value)
    {
        long length;
        Require(long.TryParse(value, NumberStyles.None, CultureInfo.InvariantCulture,
                              out length) && length <= MaxFile, "Invalid file length");
        return length;
    }

    private static void VerifyMachine(string path)
    {
        using (var stream = File.OpenRead(path))
        using (var reader = new BinaryReader(stream))
        {
            Require(stream.Length >= 64 && reader.ReadUInt16() == 0x5a4d, "Missing MZ header");
            stream.Position = 60;
            uint offset = reader.ReadUInt32();
            Require(offset >= 64 && offset <= stream.Length - 26, "Invalid PE offset");
            stream.Position = offset;
            Require(reader.ReadUInt32() == 0x4550 && reader.ReadUInt16() == 0x8664,
                    "Expected Windows x64");
            stream.Position = offset + 24;
            Require(reader.ReadUInt16() == 0x20b, "Expected PE32+ image");
        }
    }

    internal static string VerifyInventory(string file)
    {
        string id;
        var lines = Signed(file, 4 << 20, out id);
        Require(lines.Length >= 3 && lines[0] == SlotHeader, "Unrecognized slot");
        return id;
    }

    internal static Build Slot(string dir, out string id)
    {
        CheckPath(dir);
        string[] lines = Signed(Path.Combine(dir, Index), 4 << 20, out id);
        Require(lines.Length >= 3 && lines.Length - 2 < MaxEntries && lines[0] == SlotHeader,
                "Invalid slot manifest");
        var build = new Build(lines[1]);
        var expected = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        long total = 0;
        for (int i = 2; i < lines.Length; ++i)
        {
            var fields = lines[i].Split(new[] {' '}, 3);
            Require(fields.Length == 3 && Digest.IsMatch(fields[0]), "Invalid slot entry");
            string name = fields[2];
            CheckName(name);
            Require(expected.Add(name) && !name.Equals(Index, StringComparison.OrdinalIgnoreCase),
                    "Duplicate slot entry");
            long size = Size(fields[1]);
            total += size;
            string path = Path.Combine(dir, name.Replace('/', '\\'));
            CheckPath(path);
            using (var input = File.OpenRead(path))
                Require(total <= MaxTotal && input.Length == size && Hash(input) == fields[0],
                        "Slot file mismatch: " + name);
        }
        foreach (var file in new[] { "fqapp.exe", "flutter_windows.dll", "fqapi_core.dll",
                                    "fq_plugin_host.dll", "libmpv-2.dll" })
        {
            Require(expected.Contains(file), "Missing Windows binary: " + file);
            VerifyMachine(Path.Combine(dir, file));
        }
        Require(expected.Contains("data/app.so") &&
                new FileInfo(Path.Combine(dir, "data", "app.so")).Length > 0, "Missing Flutter AOT");
        foreach (string file in Files(dir, ""))
        {
            if (file == Index || expected.Remove(file)) continue;
            var leaf = Path.GetFileName(file);
            Require(leaf.Equals("desktop.ini", StringComparison.OrdinalIgnoreCase) ||
                    leaf.Equals("Thumbs.db", StringComparison.OrdinalIgnoreCase),
                    "Unsigned slot file: " + file);
        }
        Require(expected.Count == 0, "Incomplete slot contents");
        return build;
    }

    public static string VerifySlot(string directory)
    {
        string id;
        Slot(directory, out id);
        return id;
    }

    // The allowlist contains exact signed source inventories for which a
    // reader round-trip (old -> new writes -> old reads) has been approved.
    // A signed bootstrap build without that approval can only be installed fresh.
    private sealed class Feed
    {
        internal readonly Build Target;
        internal readonly string TargetId, ZipHash;
        internal readonly long Length;
        readonly HashSet<string> approved = new HashSet<string>(StringComparer.Ordinal);
        readonly string hash;

        internal Feed(string file)
        {
            var lines = Signed(file, 65536, out hash);
            Require(lines.Length >= 7 && lines[0] == FeedHeader, "Invalid release manifest");
            Target = new Build(lines[1]);
            TargetId = lines[2]; ZipHash = lines[4]; Length = Size(lines[5]);
            Require(Digest.IsMatch(TargetId) && lines[3] == Target.Archive &&
                    Digest.IsMatch(ZipHash) && Length > 0, "Invalid release archive");
            for (int i = 6; i < lines.Length; ++i)
                Require(Digest.IsMatch(lines[i]) && approved.Add(lines[i]) &&
                    lines[i] != TargetId, "Invalid migration approval");
        }

        internal Feed(string file, string source, Offer pin) : this(file)
        {
            string sourceId;
            var current = Slot(source, out sourceId);
            if (pin != null)
                Require(hash == pin.FeedHash && pin.Current == current.Revision &&
                    pin.Target.ToString() == Target.ToString() && pin.ZipHash == ZipHash &&
                    pin.Length == Length, "Release changed since confirmation", Failure.CHANGED);
            Target.CheckUpgradeFrom(current);
            Require(approved.Contains(sourceId), "Unverified migration", Failure.INCOMPATIBLE);
        }

        internal void CheckTarget(string directory)
        {
            string id;
            Build build = Slot(directory, out id);
            Require(TargetId == id && Target.ToString() == build.ToString(), "Wrong target build");
        }
    }

    internal static long VerifyFeed(string file, string source, Offer pin)
    {
        return new Feed(file, source, pin).Length;
    }

    internal static void VerifyTransition(string source, string target, string file)
    {
        new Feed(file, source, null).CheckTarget(target);
    }

    internal static void VerifyFallback(string fallback, string file)
    {
        new Feed(file, fallback, null);
    }

    // Only for identifying files left in staging, never authorization to install.
    internal static void VerifyStagingFiles(string manifest, string archive, string extracted)
    {
        var feed = new Feed(manifest);
        if (File.Exists(archive))
            Require(new FileInfo(archive).Length == feed.Length && FileHash(archive) == feed.ZipHash,
                    "Unrecognized staged archive");
        if (Directory.Exists(extracted)) feed.CheckTarget(extracted);
    }

    internal static void Unpack(ZipArchive zip, string root, Action<long> beforeExtract = null)
    {
        Require(zip.Entries.Count > 0 && zip.Entries.Count <= MaxEntries, "Invalid ZIP entry count");
        const string prefix = "versions/A/";
        var names = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        bool launcher = false;
        long total = 0;
        foreach (var entry in zip.Entries)
        {
            CheckName(entry.FullName);
            if (entry.FullName == "fqapp.exe") launcher = true;
            else Require(entry.FullName.StartsWith(prefix, StringComparison.Ordinal),
                         "Unexpected portable archive root");
            int unixType = (entry.ExternalAttributes >> 16) & 0xf000;
            Require((unixType == 0 || unixType == 0x8000) &&
                    (entry.ExternalAttributes & (int)(FileAttributes.Directory |
                        FileAttributes.Device | FileAttributes.ReparsePoint)) == 0,
                    "Unsupported ZIP entry type");
            Require(entry.Length >= 0 && entry.Length <= MaxFile &&
                    (total += entry.Length) <= MaxTotal && names.Add(entry.FullName),
                    "Oversized or duplicate ZIP entry");
        }
        Require(launcher, "Missing portable entry point");
        if (beforeExtract != null) beforeExtract(total - zip.GetEntry("fqapp.exe").Length);
        var buffer = new byte[81920];
        foreach (var entry in zip.Entries)
        {
            string path = root;
            // The installed supervisor is immutable. Only the signed program
            // tree in the full portable ZIP is extracted into the inactive slot.
            if (entry.FullName == "fqapp.exe") continue;
            var parts = entry.FullName.Substring(prefix.Length).Split('/');
            for (int i = 0; i < parts.Length; ++i)
            {
                path = Path.Combine(path, parts[i]);
                CheckPath(path);
                if (i + 1 < parts.Length) Directory.CreateDirectory(path);
            }
            using (var input = entry.Open())
            using (var output = new FileStream(path, FileMode.CreateNew, FileAccess.Write, FileShare.None))
            {
                long remaining = entry.Length;
                int count;
                while ((count = input.Read(buffer, 0, buffer.Length)) != 0)
                {
                    Require((remaining -= count) >= 0, "Excess ZIP data");
                    output.Write(buffer, 0, count);
                }
                Require(remaining == 0, "Truncated ZIP entry");
                output.Flush(true);
            }
        }
    }

    internal static void Extract(string feedFile, string sourceSlot, string archive, string destination,
                                 Offer pin, Action<long> beforeExtract = null)
    {
        var feed = new Feed(feedFile, sourceSlot, pin);
        CheckPath(archive);
        CheckPath(destination);
        using (var input = File.OpenRead(archive))
        {
            Require(input.Length == feed.Length && Hash(input) == feed.ZipHash,
                    "ZIP digest or length mismatch", Failure.CORRUPT);
            input.Position = 0;
            Directory.CreateDirectory(destination);
            Require(Directory.GetFileSystemEntries(destination).Length == 0,
                    "Only extract into an empty slot");
            using (var zip = new ZipArchive(input, ZipArchiveMode.Read, false, Utf8))
                Unpack(zip, destination, beforeExtract);
        }
        feed.CheckTarget(destination);
    }
}

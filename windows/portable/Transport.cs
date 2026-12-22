// The supervised app invokes the same fixed launcher as a restricted helper.
// It only prepares an inactive, signed slot. The current program keeps running.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Net;
using System.Runtime.InteropServices;
using System.Text.RegularExpressions;
using System.Threading;

internal static class Transport {
    static volatile bool cancelled;
    static volatile HttpWebRequest request;

    static void Report(string status) {
        Console.Out.WriteLine(status);
        Console.Out.Flush();
    }

    static void CheckCancel() {
        if (cancelled) throw new OperationCanceledException();
    }

    sealed class SpaceFailure : Exception {
        internal readonly string Status;
        public SpaceFailure() { Status = "SPACE_CHECK"; }
        public SpaceFailure(long required, long available) {
            Status = String.Format(CultureInfo.InvariantCulture,
                "SPACE {0} {1}", required, available);
        }
    }

    // AvailableFreeSpace respects the current user's quota. Paths have
    // already been checked for redirected volumes. Never budget on deleting
    // an installed slot, and leave room for allocation overhead and state.
    static void CheckSpace(string path, long payload, string phase) {
        long required = checked(payload + (16L << 20));
        long available;
#if PORTABLE_TEST
        string simulated = Environment.GetEnvironmentVariable("FQ_TEST_SPACE_" + phase);
        if (simulated != null) {
            if (!Int64.TryParse(simulated, out available) || available < 0)
                throw new SpaceFailure();
        } else
#endif
        {
            try { available = new DriveInfo(Path.GetPathRoot(path)).AvailableFreeSpace; }
            catch (IOException) { throw new SpaceFailure(); }
            catch (UnauthorizedAccessException) { throw new SpaceFailure(); }
        }
        if (available < required) throw new SpaceFailure(required, available);
    }

    // Production always fetches assets from the official release, including
    // after preview is replaced. Both files must match the user's pinned offer.
    static Uri Source(Package.Offer offer, string name) {
#if PORTABLE_TEST
        int port;
        if (Int32.TryParse(Environment.GetEnvironmentVariable("FQ_TEST_PORT"), out port)
            && port > 1024 && port <= 65535)
            return new Uri("http://127.0.0.1:" + port + "/" + name);
        throw new InvalidOperationException("missing test server");
#else
        return new Uri("https://github.com/ch6vip/novel-sound/releases/download/" +
                       offer.Target.Tag + "/" + name);
#endif
    }

    static void Fetch(Package.Offer offer, string name, string dst, long size,
                      long offset = 0, string replacement = null) {
        long limit = size == 0 ? 65536 : size;
        Uri url = Source(offer, name);
        ServicePointManager.SecurityProtocol = SecurityProtocolType.Tls12;
        for (int hop = 0; hop <= 2; hop++) {
            CheckCancel();
            var get = (HttpWebRequest)WebRequest.Create(url);
            request = get;
            get.Method = "GET";
            get.UserAgent = "fqapp-windows-portable";
            get.AllowAutoRedirect = false;
            get.UseDefaultCredentials = false;
            get.Timeout = 15000;
            get.ReadWriteTimeout = 20000;
            if (offset > 0) get.AddRange(offset);
            if (url.IsLoopback) get.Proxy = null;
            using (var response = (HttpWebResponse)get.GetResponse()) {
                int status = (int)response.StatusCode;
                if (status == 301 || status == 302 || status == 307 || status == 308) {
                    Uri next;
                    if (url.IsLoopback ||
                        !Uri.TryCreate(response.Headers["Location"], UriKind.Absolute, out next) ||
                        next.Scheme != "https" || !next.IsDefaultPort || next.UserInfo != "" ||
                        next.Host != "release-assets.githubusercontent.com")
                        throw new InvalidDataException("redirect outside release storage");
                    url = next;
                    continue;
                }
                if (status == 206) {
                    string expected = String.Format(CultureInfo.InvariantCulture,
                        "bytes {0}-{1}/{2}", offset, size - 1, size);
                    if (offset == 0 || response.Headers["Content-Range"] != expected)
                        throw Package.Invalid("invalid range", Package.Failure.CORRUPT);
                } else if (status == 200) {
                    // A server may ignore Range. Never append a full response.
                    if (response.Headers["Content-Range"] != null)
                        throw Package.Invalid("unexpected range", Package.Failure.CORRUPT);
                    if (offset > 0) {
                        // The old prefix stays reusable until its replacement
                        // has passed verification, even if the disk fills up.
                        CheckSpace(dst, size + size, "RESTART");
                        dst = replacement;
                        offset = 0;
                    }
                } else throw new WebException("unexpected HTTP status");
                if (response.ContentLength > limit - offset ||
                    (size > 0 && response.ContentLength >= 0 && response.ContentLength != size - offset))
                    throw Package.Invalid("unexpected file length", Package.Failure.CORRUPT);
                using (Stream input = response.GetResponseStream())
                    Copy(input, dst, size, limit, offset);
                return;
            }
        }
        throw new InvalidDataException("redirect limit");
    }

    // GetFileAttributes alone cannot distinguish a hard link from a new
    // download. Check the exact handle before appending to a previous file.
    [StructLayout(LayoutKind.Explicit, Size = 52)]
    struct FileInfoByHandle {
        [FieldOffset(0)] internal FileAttributes Attributes;
        [FieldOffset(40)] internal uint Links;
    }

    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool GetFileInformationByHandle(
        Microsoft.Win32.SafeHandles.SafeFileHandle file, out FileInfoByHandle info);

    static void SingleFile(FileStream stream) {
        FileInfoByHandle info;
        if (!GetFileInformationByHandle(stream.SafeFileHandle, out info) ||
            info.Links != 1 || (info.Attributes & FileAttributes.ReparsePoint) != 0)
            throw new InvalidDataException("Unsafe temporary file");
    }

    static void Copy(Stream input, string dst, long size, long limit, long offset = 0) {
        byte[] buffer = new byte[131072];
        var elapsed = Stopwatch.StartNew();
        long count = offset, last = offset;
        Package.CheckPath(dst);
        var mode = offset == 0 ? FileMode.CreateNew : FileMode.Open;
        using (var output = new FileStream(dst, mode, FileAccess.Write, FileShare.None)) {
            if (offset > 0) {
                SingleFile(output);
                if (output.Length != offset)
                    throw new InvalidDataException("unsafe download checkpoint");
                output.Position = offset;
                Report("RESUMED " + offset + " " + size);
            }
            for (;;) {
                CheckCancel();
                if (elapsed.Elapsed.TotalMinutes > 12) throw new WebException("deadline");
                int n = input.Read(buffer, 0, buffer.Length);
                if (n == 0) break;
                count += n;
                if (count > limit) throw new InvalidDataException("response too large");
                output.Write(buffer, 0, n);
                if (size > 0 && (count == size || count - last >= 524288)) {
                    output.Flush(true);
                    Report("PROGRESS " + count + " " + size);
                    last = count;
                }
            }
            if (count == 0 || (size > 0 && count != size))
                throw new WebException("incomplete transfer");
            output.Flush(true);
        }
    }

    static long CheckpointSize(string part) {
        Package.CheckPath(part);
        if (!File.Exists(part)) return 0;
        using (var stream = File.OpenRead(part)) {
            SingleFile(stream);
            return stream.Length;
        }
    }

    static void FetchArchive(Package.Offer offer, string part, string replacement, long offset) {
        long bytes = offer.Length;
        if (offset == bytes && Package.FileHash(part) != offer.ZipHash) {
            // A previous resume produced a bad ZIP. Do not repeatedly append
            // to a possibly bad prefix, or discard it before a valid retry.
            CheckSpace(part, bytes + bytes, "RESTART");
            Fetch(offer, offer.Target.Archive, replacement, bytes);
        } else if (offset < bytes) {
            if (offset == 0 && File.Exists(part)) File.Delete(part);
            Fetch(offer, offer.Target.Archive, part, bytes, offset, replacement);
        } else {
            Report("PROGRESS " + bytes + " " + bytes);
        }
        if (File.Exists(replacement)) {
            if (Package.FileHash(replacement) != offer.ZipHash)
                throw Package.Invalid("Invalid replacement archive", Package.Failure.CORRUPT);
            CheckCancel();
            File.Replace(replacement, part, null);
        }
    }

    static void RemoveWork(string path) {
        Package.CheckPath(path);
        foreach (string entry in Directory.EnumerateFileSystemEntries(path)) {
            Package.CheckPath(entry);
            if (Directory.Exists(entry)) RemoveWork(entry);
            else File.Delete(entry);
        }
        Directory.Delete(path);
    }

    // A previous helper may have been killed before its finally block ran.
    // Collect an exact deletion list. Never sweep by age, recurse through
    // unknown directories, or treat a retired/rejected slot as scratch.
    static void CollectFiles(string dir, List<string> files, List<string> dirs) {
        int start = files.Count;
        foreach (string entry in Directory.EnumerateFileSystemEntries(dir)) {
            Package.CheckPath(entry);
            string name = Path.GetFileName(entry);
            if (Directory.Exists(entry)) {
                if (dir == dirs[0] && name != "verified")
                    throw new InvalidDataException("Unexpected staging directory");
                dirs.Add(entry);
                CollectFiles(entry, files, dirs);
            } else {
                if ((dir == dirs[0] && name != "feed.signed" && name != "program.zip") ||
                    name.Equals("desktop.ini", StringComparison.OrdinalIgnoreCase) ||
                    name.Equals("Thumbs.db", StringComparison.OrdinalIgnoreCase))
                    throw new InvalidDataException("Unexpected staging file");
                using (var handle = File.Open(entry, FileMode.Open, FileAccess.Read, FileShare.None))
                    SingleFile(handle);
                files.Add(entry);
            }
        }
        // The extractor creates parents only for files in the signed inventory.
        if (files.Count == start) throw new InvalidDataException("Empty staging directory");
    }

    static void CleanTransfers(string state, string current) {
        string[] candidates;
        try { candidates = Directory.GetDirectories(state, "transfer-*"); }
        catch (IOException) { return; }
        catch (UnauthorizedAccessException) { return; }
        foreach (var dir in candidates) {
            CheckCancel();
            if (dir == current || !Regex.IsMatch(Path.GetFileName(dir), @"\Atransfer-[0-9a-f]{32}\z"))
                continue;
            try {
                Package.CheckPath(dir);
                var manifest = Path.Combine(dir, "feed.signed");
                if (!File.Exists(manifest)) continue;
                var files = new List<string>();
                var dirs = new List<string> { dir };
                CollectFiles(dir, files, dirs);
                Package.VerifyStagingFiles(manifest, Path.Combine(dir, "program.zip"),
                    Path.Combine(dir, "verified"));
                // A late addition must not be picked up for deletion. Remove
                // the proof last so an interrupted cleanup can be retried.
                files.Remove(manifest);
                foreach (var file in files) {
                    Package.CheckPath(file);
                    File.Delete(file);
                }
                for (int i = dirs.Count - 1; i > 0; --i) {
                    Package.CheckPath(dirs[i]);
                    Directory.Delete(dirs[i]);
                }
                Package.CheckPath(manifest);
                File.Delete(manifest);
                Directory.Delete(dir);
            } catch (Exception) { /* Unrecognized, incomplete or in use: leave it alone. */ }
        }
    }

    static void Active(string state, string slot, string source) {
        var active = Path.Combine(state, "active");
        var committed = Path.Combine(state, "committed");
        Package.CheckPath(active);
        Package.CheckPath(committed);
        string id = Environment.GetEnvironmentVariable("FQ_PORTABLE_ID");
        if ((slot != "A" && slot != "B") || File.ReadAllText(active).Trim() != slot ||
            File.ReadAllText(committed).Trim() != slot + " " + id ||
            File.Exists(Path.Combine(state, "request")) || Package.VerifySlot(source) != id)
            throw new InvalidOperationException("session no longer active");
    }

    static int Prepare(string root, string state, string tmp, bool stage, Package.Offer offer) {
        string slot = Environment.GetEnvironmentVariable("FQ_PORTABLE_SLOT");
        if ((slot != "A" && slot != "B") || root != Environment.GetEnvironmentVariable("FQ_PORTABLE_ROOT"))
            throw new InvalidOperationException("not a supervised session");
        string next = slot == "A" ? "B" : "A";
        string source = Path.Combine(root, "versions", slot);
        string target = Path.Combine(root, "versions", next);
        string approval = Path.Combine(state, next + ".signed");
        string manifest = Path.Combine(tmp, "feed.signed");
        string zip = Path.Combine(tmp, "program.zip");
        string fresh = Path.Combine(tmp, "verified");
        Active(state, slot, source);
        Package.CheckPath(target);
        Package.CheckPath(approval);
        Fetch(offer, offer.Target.Archive + ".signed", manifest, 0);
        long bytes = Package.VerifyFeed(manifest, source, offer);
        CheckCancel();
        if (stage) CleanTransfers(state, tmp);
        string part = Path.Combine(state, offer.FeedHash + ".part");
        long offset = CheckpointSize(part);
        if (offset > bytes) {
            // Only a signed length for this exact feed can disqualify a prefix.
            if (stage) File.Delete(part);
            offset = 0;
        }
        // v1 signs the compressed length. Budget one more ZIP's worth of
        // space up front, then use the validated entry sizes before writing.
        long estimate = bytes - offset + bytes;
        try { CheckSpace(state, estimate, "DOWNLOAD"); }
        catch (SpaceFailure failure) {
            if (stage || failure.Status == "SPACE_CHECK") throw;
            // A failed --check cannot reach --stage. Reclaim proven scratch
            // once under the same lock and measure again before refusing.
            CleanTransfers(state, tmp);
            CheckSpace(state, estimate, "DOWNLOAD");
        }
        CheckCancel();
        Report("AVAILABLE " + bytes);
        if (!stage) return 0;
        string previousFailure = Path.Combine(state, "rollback.txt");
        Package.CheckPath(previousFailure);
        FetchArchive(offer, part, zip, offset);
        CheckCancel();
        Report("VERIFY");
        try {
            Package.Extract(manifest, source, part, fresh, offer,
                length => CheckSpace(state, length, "EXTRACT"));
        } catch (InvalidDataException e) {
            if (offset == 0 && Package.Reason(e) == Package.Failure.CORRUPT) File.Delete(part);
            throw;
        }
        CheckCancel();
        Active(state, slot, source);
        Install(state, tmp, target, fresh, manifest, approval);
        try { File.Delete(part); File.Delete(previousFailure); }
        catch (IOException) { /* Staging already succeeded. */ }
        catch (UnauthorizedAccessException) { }
        Report("STAGED");
        return 0;
    }

    static void Install(string state, string tmp, string target, string fresh,
                        string manifest, string approval) {
        // Never overwrite an unfamiliar folder. An intact signed slot can
        // be retired. If Windows has removed a DLL, preserve the damaged
        // directory intact and permit another download.
        string previous = null;
        if (Directory.Exists(target)) {
            var installed = Path.Combine(target, Package.Index);
            Package.VerifyInventory(installed);
            bool intact = false;
            try { Package.VerifySlot(target); intact = true; }
            catch (InvalidDataException) { }
            catch (FileNotFoundException) { }
            catch (DirectoryNotFoundException) { }
            previous = intact ? Path.Combine(tmp, "retired") :
                Path.Combine(state, "rejected-" + Guid.NewGuid().ToString("N"));
            CheckCancel();
            Directory.Move(target, previous);
        }
        // Authorization must survive a restart. No request is issued by
        // Dart until both files and the replacement directory are in place.
        try {
            CheckCancel();
            Directory.Move(fresh, target);
            CheckCancel();
            if (File.Exists(approval)) File.Replace(manifest, approval, null);
            else File.Move(manifest, approval);
        } catch {
            if (!Directory.Exists(fresh)) Directory.Move(target, fresh);
            if (previous != null) Directory.Move(previous, target);
            throw;
        }
    }

    public static int Run(string root, string[] args) {
        if (args.Length != 9 || (args[0] != "--check" && args[0] != "--stage")) return 2;
        try {
            var offer = new Package.Offer(args);
            string state = Path.Combine(root, "state");
            Package.CheckPath(state);
            string lease = Path.Combine(state, "staging.lock");
            Package.CheckPath(lease);
            using (File.Open(lease, FileMode.OpenOrCreate, FileAccess.ReadWrite, FileShare.None)) {
                string tmp = Path.Combine(state, "transfer-" + Guid.NewGuid().ToString("N"));
                Directory.CreateDirectory(tmp);
                bool completed = false;
                try {
                    ThreadPool.QueueUserWorkItem(delegate {
                        try {
                            if (Console.ReadLine() == "cancel") {
                                cancelled = true;
                                var current = request;
                                if (current != null) current.Abort();
                            }
                        } catch (Exception) { }
                    });
                    int result = Prepare(root, state, tmp, args[0] == "--stage", offer);
                    completed = true;
                    return result;
                } finally {
                    // If even restoration was blocked, keep the old slot for recovery.
                    if (completed || !Directory.Exists(Path.Combine(tmp, "retired"))) {
                        try { RemoveWork(tmp); } catch (Exception) { }
                    }
                }
            }
        } catch (Exception e) {
            if (cancelled || e is OperationCanceledException) return 20;
            int win32 = e.HResult & 0xffff;
            var response = e is WebException ? ((WebException)e).Response as HttpWebResponse : null;
            string reason =
                e is SpaceFailure ? ((SpaceFailure)e).Status :
                e is InvalidDataException ? Package.Reason(e).ToString() :
                response != null && response.StatusCode == HttpStatusCode.NotFound ? "CHANGED" :
                e is WebException ? "NETWORK" :
                e is UnauthorizedAccessException ? "ACCESS" :
                e is InvalidOperationException ? "BUSY" :
                e is IOException && (win32 == 112 || win32 == 39) ? "SPACE" :
                e is IOException && (win32 == 32 || win32 == 33) ? "LOCKED" :
                e is IOException ? "IO" : "VERIFY";
            Report("ERROR " + reason);
            return 21;
        }
    }
}

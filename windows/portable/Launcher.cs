// Fixed Windows ZIP entry. No dependency on either slot's Flutter engine.
using System;
using System.ComponentModel;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;

static class Launcher
{
    static readonly string Root = Path.GetDirectoryName(typeof(Launcher).Assembly.Location);
    static readonly string State = Path.Combine(Root, "state");
    static readonly int Supervisor = Process.GetCurrentProcess().Id;
    static readonly string Active = Path.Combine(State, "active");
    static readonly string Committed = Path.Combine(State, "committed");
    static readonly string Request = Path.Combine(State, "request");
    static readonly string Profile = Path.Combine(Root, "profile");

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern bool MoveFileEx(string from, string to, int flags);

    [DllImport("kernel32.dll")]
    static extern uint SetErrorMode(uint mode);

    static string EnsureDirectory(string path)
    {
        Package.CheckPath(path);
        Directory.CreateDirectory(path);
        Package.CheckPath(path);
        return path;
    }

    static FileStream Exclusive(string file, FileShare share)
    {
        string path = Path.Combine(State, file);
        Package.CheckPath(path);
        return new FileStream(path, FileMode.OpenOrCreate, FileAccess.ReadWrite, share);
    }

    static string Read(string path, int maxLength = 64)
    {
        Package.CheckPath(path);
        if (!File.Exists(path)) return null;
        if (new FileInfo(path).Length > maxLength) return "";
        return File.ReadAllText(path).Trim();
    }

    // Write and flush a new file before publishing it within the same directory.
    // Nothing treats a .tmp file as authoritative after a power interruption.
    static void Publish(string path, string value)
    {
        Package.CheckPath(path);
        string temp = path + "." + Guid.NewGuid().ToString("N") + ".tmp";
        using (var output = new FileStream(temp, FileMode.CreateNew, FileAccess.Write,
                                          FileShare.None, 4096, FileOptions.WriteThrough))
        {
            byte[] data = Encoding.ASCII.GetBytes(value);
            output.Write(data, 0, data.Length);
            output.Flush(true);
        }
        const int replace = 1, writeThrough = 8;
        if (!MoveFileEx(temp, path, replace | writeThrough))
        {
            int error = Marshal.GetLastWin32Error();
            File.Delete(temp);
            throw new Win32Exception(error);
        }
    }

    static void Log(string message)
    {
        try
        {
            string file = Path.Combine(State, "events.log");
            Package.CheckPath(file);
            File.AppendAllText(file, Supervisor + " " + message + Environment.NewLine);
        }
        catch (Exception) { /* Diagnostics must never interrupt recovery. */ }
    }

    static void Checkpoint(string message)
    {
        Log(message);
#if PORTABLE_TEST
        if (Directory.Exists(Path.Combine(Root, "probe")) &&
            Read(Path.Combine(Root, "probe", "fault")) == message)
        {
            // Synchronize fault injection separately from best-effort logging.
            Publish(Path.Combine(Root, "probe", "paused"), Supervisor + " " + message);
            Thread.Sleep(60000);
        }
#endif
    }

    static string SlotDir(string slot) { return Path.Combine(Root, "versions", slot); }
    static string Index(string slot) { return Path.Combine(SlotDir(slot), Package.Index); }
    static string Feed(string slot) { return Path.Combine(State, slot + ".signed"); }
    static string Recovery(string slot) { return Path.Combine(State, slot + ".recovery"); }
    static string Other(string slot) { return slot == "A" ? "B" : "A"; }

    // The committed identity is authoritative even when interrupted between
    // publishing the successful build and enabling updates in the new slot.
    static void Commit(string slot, string digest)
    {
        Publish(Committed, slot + " " + digest);
        Checkpoint("accepted " + slot);
        EnableUpdates(slot);
    }

    static void EnableUpdates(string slot)
    {
        try { Publish(Active, slot); }
        catch (Exception e) { Log("state-error " + e.Message); }
    }

    static Process Start(string slot, string digest, string receipt)
    {
        string directory = SlotDir(slot);
        Package.CheckPath(directory);
        if (Package.VerifySlot(directory) != digest)
            throw new InvalidDataException("Windows build changed in slot " + slot);
        var start = new ProcessStartInfo(Path.Combine(directory, "fqapp.exe")) {
            UseShellExecute = false, WorkingDirectory = directory
        };
        var env = start.EnvironmentVariables;
        env["FQ_PORTABLE_ROOT"] = Root;
        env["FQ_PORTABLE_SLOT"] = slot;
        env["FQ_PORTABLE_ID"] = digest;
        env["FQ_PORTABLE_READY"] = receipt;
        EnsureDirectory(Profile);
        env["TEMP"] = env["TMP"] = EnsureDirectory(Path.Combine(Profile, "temp"));
        env["APPDATA"] = EnsureDirectory(Path.Combine(Profile, "roaming"));
        env["LOCALAPPDATA"] = EnsureDirectory(Path.Combine(Profile, "local"));
        env["USERPROFILE"] = EnsureDirectory(Path.Combine(Profile, "user"));
        return Process.Start(start);
    }

    static bool WaitUntilReady(Process child, string slot, string receipt, string id, bool trial)
    {
#if PORTABLE_FIXTURE
        const int deadlineMs = 1800;
#else
        const int deadlineMs = 90000;
#endif
        Stopwatch elapsed = Stopwatch.StartNew();
        while (!child.WaitForExit(40))
        {
            try
            {
                if (Read(receipt) == id && !child.HasExited)
                {
                    Log("ready " + slot + " " + id);
                    return true;
                }
            }
            catch (IOException) { /* The writer may still hold the receipt. */ }
            // Only a new build is on probation. A slow ordinary launch may
            // still become ready and request an update in the same session.
            if (trial && elapsed.ElapsedMilliseconds >= deadlineMs)
            {
                Log("timeout " + slot);
                return false;
            }
        }
        return false;
    }

    enum LaunchResult { StartFailed, ClosedBeforeReady, ClosedAfterReady, CrashedAfterReady }

    static LaunchResult Run(string slot, string digest, bool trial, out string id)
    {
        id = null;
        var receipt = Path.Combine(State, Guid.NewGuid().ToString("N") + ".ready");
        Process child;
        try { child = Start(slot, digest, receipt); }
        catch (Exception e)
        {
            Log("start-error " + slot + " " + e.Message);
            return LaunchResult.StartFailed;
        }
        using (child)
        {
            id = child.Id.ToString(CultureInfo.InvariantCulture);
            bool healthy = false;
            Log("child " + slot + " " + id);
            try
            {
                if (trial) Checkpoint("after-spawn");
                healthy = WaitUntilReady(child, slot, receipt, id, trial);
                if (trial && healthy)
                {
                    Checkpoint("before-commit");
                    healthy = !child.WaitForExit(300);
                    if (healthy)
                    {
                        Commit(slot, digest);
                        Checkpoint("committed " + slot);
                    }
                }
            }
            catch (Exception e)
            {
                healthy = false;
                Log("health-error " + slot + " " + e.Message);
            }
            if (trial && !healthy)
            {
                // A timed-out or uncommittable trial may still be running.
                try { if (!child.HasExited) child.CloseMainWindow(); }
                catch (Exception e) { Log("close-error " + e.Message); }
            }
            // An error waiting for the exact process is fatal to this launch,
            // never permission to start the fallback while it may still run.
            child.WaitForExit();
            Log("exit " + slot + " " + child.ExitCode);
            try { File.Delete(receipt); }
            catch (Exception) { /* A later launch always uses a new nonce. */ }
            // Closing a known-good build during startup neither authorizes
            // an update nor invalidates the last successful installation.
            if (!healthy)
                return !trial && child.ExitCode == 0
                    ? LaunchResult.ClosedBeforeReady : LaunchResult.StartFailed;
            return child.ExitCode == 0
                ? LaunchResult.ClosedAfterReady : LaunchResult.CrashedAfterReady;
        }
    }

    static void Rollback(string slot, string reason)
    {
        Checkpoint("rollback");
        Log("reason " + reason);
        try { Package.CheckPath(Request); File.Delete(Request); }
        catch (Exception e) { Log("request-error " + e.Message); }
        try { Publish(Path.Combine(State, "rollback.txt"), reason); }
        catch (Exception e) { Log("warning " + e.Message); }
        EnableUpdates(slot);
    }

    static string Resume(out string digest, out bool allowUpdate)
    {
        allowUpdate = true;
        string active = null;
        bool stale = false;
        try
        {
            active = Read(Active);
            Package.CheckPath(Request);
            stale = File.Exists(Request);
            if (stale) File.Delete(Request);
        }
        catch (Exception e)
        {
            // A locked active marker should not prevent use of the last
            // committed slot. The helper also checks both files before staging.
            stale = true;
            allowUpdate = false;
            Log("state-error " + e.Message);
        }

        string record = Read(Committed, 66);
        string slot;
        if (record == null)
        {
            // Only a first install can assume A. After slot reuse A may hold a
            // staged, never launched build. Do not infer success from its files.
            if (File.Exists(Recovery("A")) || File.Exists(Recovery("B")) ||
                File.Exists(Feed("A")) || active == "B" || active == "trial-B")
                throw new InvalidDataException("Missing committed build");
            slot = "A";
            digest = Package.VerifyInventory(Index(slot));
            // Ask before creating profile, committing A or starting a health
            // timer. The exclusive lease covers the entire first-run choice.
            if (!Directory.Exists(Profile) && !File.Exists(Profile))
            {
                if (Package.VerifySlot(SlotDir(slot)) != digest)
                    throw new InvalidDataException("First build changed");
                if (!ProfileImport.FirstRun(Root)) throw new OperationCanceledException();
            }
            Publish(Committed, slot + " " + digest);
        }
        else
        {
            if (!Regex.IsMatch(record, @"\A[AB] [0-9a-f]{64}\z"))
                throw new InvalidDataException("Invalid committed build");
            slot = record.Substring(0, 1);
            digest = record.Substring(2);
        }
        if (stale || (active != null && active != slot && active != "trial-" + Other(slot)))
            Rollback(slot, "interrupted");
        else if (active != slot)
            EnableUpdates(slot);
        return slot;
    }

    // Pin the proof and inventories across verification and journal writes.
    // The staging lock covers cooperating helpers only.
    static FileStream Pin(string path)
    {
        Package.CheckPath(path);
        return File.OpenRead(path);
    }

    static string BeginTrial(string source, string fromId, string target, string approved)
    {
        using (Exclusive("staging.lock", FileShare.None))
        using (Pin(Feed(target)))
        using (Pin(Index(source)))
        using (Pin(Index(target)))
        {
            if (Read(Active) != source || Read(Committed, 66) != source + " " + fromId ||
                Package.VerifyInventory(Index(source)) != fromId)
                throw new InvalidDataException("Source changed");
            string manifest = Feed(target);
            if (Package.FileHash(manifest) != approved)
                throw new InvalidDataException("Release changed after confirmation");
            Package.VerifyTransition(SlotDir(source), SlotDir(target), manifest);
            string toId = Package.VerifyInventory(Index(target));
            // The other slot may be replaced in a subsequent staging pass.
            // Save the precise authorized pair and its signed proof together.
            Publish(Recovery(target), toId + " " + fromId + " " + approved);
            Publish(Active, "trial-" + source);
            File.Delete(Request);
            Checkpoint("trial " + target);
            return toId;
        }
    }

    static string RestorePrevious(string broken, string brokenId)
    {
        string backup = Other(broken);
        using (Exclusive("staging.lock", FileShare.None))
        using (Pin(Feed(broken)))
        using (Pin(Index(backup)))
        {
            string manifest = Feed(broken);
            string record = Read(Recovery(broken), 194);
            if (record == null) throw new InvalidDataException("No recovery record");
            Package.VerifyFallback(SlotDir(backup), manifest);
            string digest = Package.VerifyInventory(Index(backup));
            if (record != brokenId + " " + digest + " " + Package.FileHash(manifest))
                throw new InvalidDataException("Stale recovery record");
            Commit(backup, digest);
            return digest;
        }
    }

    static int Supervise()
    {
        string digest;
        bool allowUpdate;
        string slot = Resume(out digest, out allowUpdate);
        string id;
        var result = Run(slot, digest, false, out id);
        if (result == LaunchResult.StartFailed)
        {
            // A previously committed slot itself became unusable. Only the
            // exact build it superseded can be a recovery candidate.
            try { digest = RestorePrevious(slot, digest); }
            catch (Exception e)
            {
                Log("recovery-error " + e.Message);
                return 14;
            }
            slot = Other(slot);
            Rollback(slot, "failed");
            result = Run(slot, digest, false, out id);
        }
        while (result == LaunchResult.ClosedAfterReady)
        {
            // A stale PID is discarded on startup; only the child that just
            // exited cleanly can ask to activate a staged build.
            string request = allowUpdate ? Read(Request, 80) : null;
            if (request == null || !request.StartsWith(id + " ", StringComparison.Ordinal))
                return 0;
            string target = Other(slot);
            string next;
            try { next = BeginTrial(slot, digest, target, request.Substring(id.Length + 1)); }
            catch (Exception e)
            {
                Log("trial-error " + e.Message);
                Rollback(slot, "blocked");
                result = Run(slot, digest, false, out id);
                continue;
            }
            result = Run(target, next, true, out id);
            if (result == LaunchResult.StartFailed)
            {
                Rollback(slot, "failed");
                result = Run(slot, digest, false, out id);
                continue;
            }
            slot = target;
            digest = next;
        }
        return result == LaunchResult.ClosedBeforeReady ? 0 : 14;
    }

    [STAThread]
    public static int Main(string[] args)
    {
        SetErrorMode(0x8003); // Avoid Windows loader error dialogs on bad DLLs.
        try
        {
            if (args.Length != 0) return Transport.Run(Root, args);
            EnsureDirectory(State);
            FileStream lease;
            // .NET Framework CreateProcess with UseShellExecute=false passes
            // the inheritable exclusive handle to Flutter. If this supervisor
            // is interrupted, the child still prevents a concurrent writer.
            try { lease = Exclusive("exclusive", FileShare.Inheritable); }
            catch (IOException e)
            {
                if ((e.HResult & 0xffff) != 32) throw;
                Log("busy");
                return 13;
            }
            using (lease) return Supervise();
        }
        catch (OperationCanceledException) { return 0; }
        catch (Exception e)
        {
            Log("error " + e.Message);
            return 16;
        }
    }
}

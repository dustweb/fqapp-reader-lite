// First install only. The launcher owns state/exclusive; no Flutter process
// or health timer exists yet. Never open the ordinary profile through Hive.
using System;
using System.Collections.Generic;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Web.Script.Serialization;

internal static class ProfileImport
{
    const string Preferences = "shared_preferences.json";
    const string Marker = ".migration-v1.json";
    const string Format = "fqapp-portable/plain-hive-v1";
    const long Reserve = 16L << 20;

    // Only our own fixed messages may be shown by the dialog.
    sealed class ImportBlocked : Exception
    {
        internal ImportBlocked(string message) : base(message) { }
    }

    // Only plaintext stores understood by the portable reader. In particular,
    // omit sync state, credentials, plugins and path-based download catalogs.
    static readonly string[] Boxes = {
        "shelf", "shelf_groups_v1", "history", "read_time", "watched_episodes",
        "reader_bookmarks_v1", "reader_underlines_v1", "pending_local_marks_v1",
        "chapter_cache_v1", "chapter_cache_catalog_v1", "chapter_offline_images_v1"
    };

    // A scalar subset of portableSettingsAllowlist plus built-in theme modes.
    // No serialized reader styles (can contain absolute paths) or account data.
    static readonly string[] Settings = {
        "theme_mode", "eink_mode", "oled_mode", "shelfLayout", "shelfSort",
        "shelfGridDensity", "shelf3dEnabled", "reader_font_size", "reader_font_weight",
        "reader_line_height", "reader_paragraph_spacing", "reader_horizontal_padding",
        "reader_vertical_padding", "reader_theme_preset", "reader_letter_spacing",
        "reader_first_line_indent", "reader_justify_text", "reader_page_mode",
        "reader_page_turn_style", "reader_column_mode", "reader_keep_screen_on",
        "reader_show_system_status_bar", "reader_show_system_navigation_bar",
        "reader_show_paragraph_bubbles", "reader_continuous_reading"
    };

    internal static bool FirstRun(string root)
    {
        // Match path_provider_windows + windows/runner/Runner.rc. Do not
        // create the ordinary app's support folder or scan Documents.
        string roaming = Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData,
            Environment.SpecialFolderOption.DoNotVerify);
        if (String.IsNullOrEmpty(roaming)) return true;
        return Offer(root, Path.Combine(roaming, "com.fqapp", "fqapp Desktop"),
            () => new DriveInfo(Path.GetPathRoot(root)).AvailableFreeSpace);
    }

    internal static bool Offer(string root, string source, Func<long> freeSpace)
    {
        string profile = Path.Combine(root, "profile");
        Package.CheckPath(profile);
        if (Directory.Exists(profile) || File.Exists(profile)) return true;
        string hive = Path.Combine(source, "hive");
        if (!Directory.Exists(hive)) return true;

        long bytes = -1, required = -1, free = -1;
        string problem = null;
        try
        {
            var files = Inventory(hive);
            if (files.Count == 0) return true;
            using (var snapshot = new Snapshot())
                bytes = snapshot.ReadSettings(source).Length;
            foreach (string name in files)
                bytes = checked(bytes + new FileInfo(Path.Combine(hive, name)).Length);
            required = checked(bytes + Reserve);
            free = freeSpace();
            if (free < required) problem = "可用空间不足。请释放空间后重新打开便携版。";
        }
        catch (ImportBlocked e) { problem = e.Message; }
        catch (Exception) { problem = "无法读取普通版数据。请退出普通版，检查目录权限后重新打开便携版。"; }
        return ImportDialog.Show(bytes, required, free, problem,
            report => Copy(source, profile, freeSpace, report));
    }

    static List<string> Inventory(string hive)
    {
        Package.CheckPath(hive);
        var files = new List<string>();
        foreach (string box in Boxes)
        {
            foreach (string suffix in new[] { ".hivec", "_enc.hive", "_enc.hivec" })
                if (File.Exists(Path.Combine(hive, box + suffix)))
                    throw new ImportBlocked("存在待恢复或加密的数据。请先在普通版确认数据完整并正常退出。");
            string path = Path.Combine(hive, box + ".hive");
            Package.CheckPath(path);
            if (File.Exists(path)) files.Add(box + ".hive");
        }
        return files;
    }

    [StructLayout(LayoutKind.Explicit, Size = 52)]
    struct FileInfoByHandle {
        [FieldOffset(0)] internal FileAttributes Attributes;
        [FieldOffset(40)] internal uint Links;
    }

    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool GetFileInformationByHandle(
        Microsoft.Win32.SafeHandles.SafeFileHandle file, out FileInfoByHandle info);

    // Hold read-only handles without write/delete sharing until the directory
    // switch. A running ordinary app, replacement or compaction must not race us.
    sealed class Snapshot : IDisposable
    {
        readonly List<FileStream> pinned = new List<FileStream>();

        internal FileStream Pin(string path)
        {
            Package.CheckPath(path);
            var file = File.OpenRead(path);
            pinned.Add(file);
            FileInfoByHandle info;
            if (!GetFileInformationByHandle(file.SafeFileHandle, out info) || info.Links != 1 ||
                (info.Attributes & FileAttributes.ReparsePoint) != 0)
                throw new ImportBlocked("数据文件包含链接，无法安全导入。");
            return file;
        }

        internal void PinIfPresent(string path)
        {
            if (File.Exists(path)) Pin(path);
        }

        readonly JavaScriptSerializer json = new JavaScriptSerializer {
            MaxJsonLength = 4 << 20, RecursionLimit = 32
        };

        Dictionary<string, object> ReadJson(string path)
        {
            var input = Pin(path);
            if (input.Length > json.MaxJsonLength)
                throw new ImportBlocked("普通版设置文件过大，无法导入。");
            using (var reader = new StreamReader(input, new UTF8Encoding(false, true), false, 4096, true))
            {
                var map = json.DeserializeObject(reader.ReadToEnd()) as Dictionary<string, object>;
                if (map == null) throw new ImportBlocked("无法识别普通版数据格式。");
                return map;
            }
        }

        internal byte[] ReadSettings(string source)
        {
            // The ordinary migration journal can name files to DELETE. Only
            // inspect its format. Never follow 'source' or copy the journal.
            var journal = ReadJson(Path.Combine(source, "hive", Marker));
            object value;
            if (!journal.TryGetValue("version", out value) || !Equals(value, 1) ||
                !journal.TryGetValue("files", out value) || !(value is Dictionary<string, object>))
                throw new ImportBlocked("普通版数据格式尚不支持，请先用最新版普通版确认数据。");
            var prefs = ReadJson(Path.Combine(source, Preferences));
            foreach (string key in new[] { "flutter.fqapp_app_lock_enabled_v1", "fqapp_app_lock_enabled_v1" })
                if (prefs.TryGetValue(key, out value) && !Equals(value, false))
                    throw new ImportBlocked("普通版已启用应用锁。请在普通版中关闭应用锁并退出后再导入。");
            var selected = new Dictionary<string, object>();
            foreach (string name in Settings)
            {
                string key = "flutter." + name;
                if (prefs.TryGetValue(key, out value) && (value is bool || value is int ||
                    value is long || value is decimal || value is double ||
                    (value is string && ((string)value).Length <= 128)))
                    selected.Add(key, value);
            }
            return Encoding.UTF8.GetBytes(json.Serialize(selected));
        }

        public void Dispose()
        {
            foreach (var file in pinned) file.Dispose();
        }
    }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern bool MoveFileEx(string from, string to, int flags);

    static void Write(string path, byte[] bytes)
    {
        using (var output = new FileStream(path, FileMode.CreateNew, FileAccess.Write, FileShare.None))
        {
            output.Write(bytes, 0, bytes.Length);
            output.Flush(true);
        }
    }

    static void Copy(string source, string profile, Func<long> freeSpace, Action<int> report)
    {
        Package.CheckPath(profile);
        if (File.Exists(profile) || Directory.Exists(profile)) throw new IOException();
        string hive = Path.Combine(source, "hive");
        using (var snapshot = new Snapshot())
        {
            snapshot.PinIfPresent(Path.Combine(source, ".hive-migration.lock"));
            byte[] settings = snapshot.ReadSettings(source);
            var names = Inventory(hive);
            if (names.Count == 0) throw new InvalidDataException();
            var inputs = new List<FileStream>();
            long total = settings.Length;
            foreach (string name in names)
            {
                snapshot.PinIfPresent(Path.Combine(hive, Path.ChangeExtension(name, ".lock")));
                var input = snapshot.Pin(Path.Combine(hive, name));
                total = checked(total + input.Length);
                inputs.Add(input);
            }
            if (freeSpace() < checked(total + Reserve)) throw new IOException();

            // Scratch is a sibling on the same volume. Neither a partial copy
            // nor an interrupted validation can be opened as the real profile.
            string stage = Path.Combine(Path.GetDirectoryName(profile), "import-" + Guid.NewGuid().ToString("N"));
            string support = Path.Combine(stage, "support");
            string target = Path.Combine(support, "hive");
            var created = new List<string>();
            try
            {
                Directory.CreateDirectory(target);
                Package.CheckPath(target);
                var buffer = new byte[131072];
                long copied = 0;
                int previous = -1;
                foreach (var input in inputs)
                {
                    string path = Path.Combine(target, Path.GetFileName(input.Name));
                    using (var output = new FileStream(path, FileMode.CreateNew, FileAccess.Write, FileShare.None))
                    {
                        created.Add(path);
                        int count;
                        while ((count = input.Read(buffer, 0, buffer.Length)) > 0)
                        {
                            output.Write(buffer, 0, count);
                            copied += count;
                            int percent = (int)(90.0 * copied / total);
                            if (percent != previous)
                            {
                                previous = percent;
                                report(percent);
                            }
                        }
                        output.Flush(true);
                    }
                }
                string prefs = Path.Combine(support, Preferences);
                Write(prefs, settings);
                created.Add(prefs);
                string format = Path.Combine(stage, ".portable-format");
                Write(format, Encoding.ASCII.GetBytes(Format));
                created.Add(format);
                report(95);
                Package.CheckPath(target);
                var expected = new HashSet<string>(created);
                foreach (string name in Package.Files(stage, ""))
                    if (!expected.Remove(Path.Combine(stage, name.Replace('/', '\\'))))
                        throw new InvalidDataException("Unexpected staged file");
                if (expected.Count != 0 || File.ReadAllText(prefs) != Encoding.UTF8.GetString(settings) ||
                    File.ReadAllText(format) != Format ||
                    !new HashSet<string>(names).SetEquals(Inventory(hive)))
                    throw new InvalidDataException("Snapshot changed");
                foreach (var input in inputs)
                    if (Package.FileHash(input.Name) != Package.FileHash(Path.Combine(target, Path.GetFileName(input.Name))))
                        throw new InvalidDataException("Copy mismatch");
                Package.CheckPath(profile);
                // MOVEFILE_WRITE_THROUGH only. Never replace the destination,
                // even if somebody created an empty profile during the copy.
                if (!MoveFileEx(stage, profile, 8)) throw new IOException("Cannot publish profile");
            }
            catch
            {
                // No recursive cleanup or reuse of an interrupted import.
                try
                {
                    foreach (string path in created) { Package.CheckPath(path); File.Delete(path); }
                    foreach (string dir in new[] { target, support, stage })
                    {
                        Package.CheckPath(dir);
                        Directory.Delete(dir);
                    }
                }
                catch (Exception) { /* Unknown contents must be left alone. */ }
                throw;
            }
        }
    }
}

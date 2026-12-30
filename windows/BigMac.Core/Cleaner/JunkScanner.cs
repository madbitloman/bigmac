using BigMac.Core.Models;
using BigMac.Core.Security;

namespace BigMac.Core.Cleaner;

/// <summary>
/// Scans Windows-native reclaimable locations on demand.
/// Safe caches are eligible for quick selection; downloads, large files, and build artifacts
/// are flagged for review and never pre-selected.
/// </summary>
public sealed class JunkScanner
{
    public async Task<IReadOnlyList<CleanCategorySummary>> ScanAsync(
        CancellationToken ct = default,
        IProgress<string>? progress = null,
        string? customRootForTesting = null)
    {
        return await Task.Run(() => ScanInternal(ct, progress, customRootForTesting), ct);
    }

    private static IReadOnlyList<CleanCategorySummary> ScanInternal(
        CancellationToken ct,
        IProgress<string>? progress,
        string? customRoot)
    {
        var items = new List<CleanItem>();
        var userProfile = customRoot ?? Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        var localAppData = customRoot is not null
            ? Path.Combine(customRoot, "AppData", "Local")
            : Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
        var roamingAppData = customRoot is not null
            ? Path.Combine(customRoot, "AppData", "Roaming")
            : Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData);

        // 1. Temp files
        progress?.Report("Scanning temporary folders...");
        var tempPaths = new List<(string Label, string Dir)>
        {
            ("User Temp", customRoot is not null ? Path.Combine(localAppData, "Temp") : Path.GetTempPath())
        };
        if (OperatingSystem.IsWindows() && customRoot is null)
        {
            var winDir = Environment.GetFolderPath(Environment.SpecialFolder.Windows);
            if (!string.IsNullOrEmpty(winDir))
                tempPaths.Add(("Windows Temp", Path.Combine(winDir, "Temp")));
        }

        foreach (var (label, dir) in tempPaths)
        {
            ct.ThrowIfCancellationRequested();
            CollectDirectoryChildren(dir, CleanCategoryKind.TempFiles, isSafe: true, caution: null, items, ct, prefixLabel: label);
        }

        // 2. Browser caches (Chrome, Edge, Brave, Opera, Vivaldi, Firefox)
        progress?.Report("Scanning browser caches...");
        (string Name, string Path)[] browserCaches =
        [
            ("Chrome Cache", Path.Combine(localAppData, "Google", "Chrome", "User Data", "Default", "Cache", "Cache_Data")),
            ("Chrome Code Cache", Path.Combine(localAppData, "Google", "Chrome", "User Data", "Default", "Code Cache")),
            ("Edge Cache", Path.Combine(localAppData, "Microsoft", "Edge", "User Data", "Default", "Cache", "Cache_Data")),
            ("Edge Code Cache", Path.Combine(localAppData, "Microsoft", "Edge", "User Data", "Default", "Code Cache")),
            ("Brave Cache", Path.Combine(localAppData, "BraveSoftware", "Brave-Browser", "User Data", "Default", "Cache", "Cache_Data")),
            ("Firefox Cache2", Path.Combine(localAppData, "Mozilla", "Firefox", "Profiles"))
        ];
        foreach (var (name, path) in browserCaches)
        {
            ct.ThrowIfCancellationRequested();
            if (name == "Firefox Cache2" && Directory.Exists(path))
            {
                foreach (var profile in SafeEnumerateDirectories(path))
                {
                    var cache2 = Path.Combine(profile, "cache2");
                    AddDirectoryItemIfNonEmpty($"Firefox ({Path.GetFileName(profile)})", cache2, CleanCategoryKind.BrowserCaches, isSafe: true, null, items, ct);
                }
            }
            else
            {
                AddDirectoryItemIfNonEmpty(name, path, CleanCategoryKind.BrowserCaches, isSafe: true, null, items, ct);
            }
        }

        // 3. Developer package manager caches
        progress?.Report("Scanning package manager caches...");
        (string Name, string Path)[] pkgCaches =
        [
            ("npm cache", Path.Combine(localAppData, "npm-cache")),
            ("npm cache (Roaming)", Path.Combine(roamingAppData, "npm-cache")),
            ("pip cache", Path.Combine(localAppData, "pip", "Cache")),
            ("NuGet HTTP cache", Path.Combine(localAppData, "NuGet", "v3-cache")),
            ("NuGet global packages", Path.Combine(userProfile, ".nuget", "packages")),
            ("Cargo registry cache", Path.Combine(userProfile, ".cargo", "registry", "cache")),
            ("Gradle caches", Path.Combine(userProfile, ".gradle", "caches")),
            ("Yarn cache", Path.Combine(localAppData, "Yarn", "Cache")),
            ("pnpm store", Path.Combine(localAppData, "pnpm", "store")),
            ("uv cache", Path.Combine(localAppData, "uv", "cache"))
        ];
        foreach (var (name, path) in pkgCaches)
        {
            ct.ThrowIfCancellationRequested();
            bool safe = !name.Contains("global packages", StringComparison.OrdinalIgnoreCase);
            var caution = safe ? null : "Restored automatically on next dotnet build";
            AddDirectoryItemIfNonEmpty(name, path, CleanCategoryKind.PackageManagers, safe, caution, items, ct);
        }

        // 4. Crash dumps & logs
        progress?.Report("Scanning crash dumps and logs...");
        (string Name, string Path)[] dumpDirs =
        [
            ("Windows CrashDumps", Path.Combine(localAppData, "CrashDumps")),
            ("WER ReportArchive", Path.Combine(localAppData, "Microsoft", "Windows", "WER", "ReportArchive")),
            ("D3D Shader Cache", Path.Combine(localAppData, "D3DSCache")),
            ("NVIDIA DXCache", Path.Combine(localAppData, "NVIDIA", "DXCache"))
        ];
        foreach (var (name, path) in dumpDirs)
        {
            ct.ThrowIfCancellationRequested();
            AddDirectoryItemIfNonEmpty(name, path, CleanCategoryKind.CrashDumpsAndLogs, isSafe: true, null, items, ct);
        }

        // 5. Old downloads (90+ days, always marked review)
        progress?.Report("Checking old downloads...");
        var downloads = Path.Combine(userProfile, "Downloads");
        if (Directory.Exists(downloads))
        {
            var cutoff = DateTimeOffset.UtcNow.AddDays(-90);
            foreach (var file in SafeEnumerateFiles(downloads))
            {
                ct.ThrowIfCancellationRequested();
                try
                {
                    var fi = new FileInfo(file);
                    if (fi.Length < 1024 * 1024) continue;
                    var modified = new DateTimeOffset(fi.LastWriteTimeUtc, TimeSpan.Zero);
                    if (modified < cutoff && PathSafety.IsSafeToTrash(file, out _, userProfile))
                    {
                        items.Add(new CleanItem(
                            Id: $"dl:{file}",
                            Name: fi.Name,
                            Path: file,
                            Category: CleanCategoryKind.OldDownloads,
                            SizeBytes: fi.Length,
                            IsSafe: false,
                            CautionNote: $"Downloaded {(int)(DateTimeOffset.UtcNow - modified).TotalDays} days ago",
                            LastModified: modified,
                            IsDirectory: false));
                    }
                }
                catch { }
            }
        }

        // 6. Large files (500 MB+ in Downloads / Desktop / Videos, always marked review)
        progress?.Report("Checking large files (500 MB+)...");
        const long largeThreshold = 500L * 1024 * 1024;
        string[] largeRoots =
        [
            downloads,
            Path.Combine(userProfile, "Desktop"),
            Path.Combine(userProfile, "Videos")
        ];
        var seenLarge = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var root in largeRoots.Where(Directory.Exists))
        {
            foreach (var file in SafeEnumerateFilesRecursive(root, maxDepth: 2, ct))
            {
                if (!seenLarge.Add(file)) continue;
                try
                {
                    var fi = new FileInfo(file);
                    if (fi.Length >= largeThreshold && PathSafety.IsSafeToTrash(file, out _, userProfile))
                    {
                        items.Add(new CleanItem(
                            Id: $"large:{file}",
                            Name: fi.Name,
                            Path: file,
                            Category: CleanCategoryKind.LargeFiles,
                            SizeBytes: fi.Length,
                            IsSafe: false,
                            CautionNote: "Large personal file — verify before moving to Recycle Bin",
                            LastModified: new DateTimeOffset(fi.LastWriteTimeUtc, TimeSpan.Zero),
                            IsDirectory: false));
                    }
                }
                catch { }
            }
        }

        return GroupCategories(items);
    }

    public static IReadOnlyList<CleanCategorySummary> GroupCategories(IEnumerable<CleanItem> items)
    {
        var meta = new Dictionary<CleanCategoryKind, (string Title, string Description)>
        {
            [CleanCategoryKind.TempFiles] = ("Temporary files", "Windows and user temporary files left behind by installers and apps"),
            [CleanCategoryKind.BrowserCaches] = ("Browser caches", "Rebuilt automatically by Chrome, Edge, Brave, and Firefox"),
            [CleanCategoryKind.PackageManagers] = ("Package manager caches", "Downloaded npm, pip, NuGet, Cargo, Gradle, Yarn, and pnpm caches"),
            [CleanCategoryKind.CrashDumpsAndLogs] = ("Crash dumps & shader caches", "Windows Error Reporting archives, crash dumps, and GPU shader caches"),
            [CleanCategoryKind.BuildArtifacts] = ("Build & Docker artifacts", "Local build outputs and unused container caches"),
            [CleanCategoryKind.OldDownloads] = ("Old downloads (90+ days)", "Files untouched in Downloads for over 90 days — marked for review"),
            [CleanCategoryKind.LargeFiles] = ("Large files (500 MB+)", "Biggest files in Downloads, Desktop, and Videos — marked for review"),
            [CleanCategoryKind.RecycleBin] = ("Recycle Bin", "Items waiting in the Windows Recycle Bin")
        };

        return items
            .GroupBy(i => i.Category)
            .Select(g =>
            {
                var (title, desc) = meta[g.Key];
                var sorted = g.OrderByDescending(i => i.SizeBytes).ToList();
                return new CleanCategorySummary(g.Key, title, desc, sorted);
            })
            .OrderByDescending(c => c.TotalBytes)
            .ToList();
    }

    private static void CollectDirectoryChildren(
        string dir,
        CleanCategoryKind category,
        bool isSafe,
        string? caution,
        List<CleanItem> sink,
        CancellationToken ct,
        string prefixLabel)
    {
        if (!Directory.Exists(dir)) return;
        foreach (var entry in SafeEnumerateFileSystemEntries(dir))
        {
            ct.ThrowIfCancellationRequested();
            if (!PathSafety.IsSafeToTrash(entry, out _)) continue;
            try
            {
                bool isDir = Directory.Exists(entry);
                long size = isDir ? ComputeDirectorySize(entry, ct, maxEntries: 5000) : new FileInfo(entry).Length;
                if (size < 64 * 1024) continue; // skip tiny <64 KB noise
                var name = $"{Path.GetFileName(entry)} ({prefixLabel})";
                sink.Add(new CleanItem(
                    Id: $"tmp:{entry}",
                    Name: name,
                    Path: entry,
                    Category: category,
                    SizeBytes: size,
                    IsSafe: isSafe,
                    CautionNote: caution,
                    LastModified: new DateTimeOffset(File.GetLastWriteTimeUtc(entry), TimeSpan.Zero),
                    IsDirectory: isDir));
            }
            catch { }
        }
    }

    private static void AddDirectoryItemIfNonEmpty(
        string displayName,
        string path,
        CleanCategoryKind category,
        bool isSafe,
        string? caution,
        List<CleanItem> sink,
        CancellationToken ct)
    {
        if (!Directory.Exists(path)) return;
        if (!PathSafety.IsSafeToTrash(path, out _)) return;
        long size = ComputeDirectorySize(path, ct, maxEntries: 25000);
        if (size < 256 * 1024) return;

        sink.Add(new CleanItem(
            Id: $"dir:{path}",
            Name: displayName,
            Path: path,
            Category: category,
            SizeBytes: size,
            IsSafe: isSafe,
            CautionNote: caution,
            LastModified: new DateTimeOffset(Directory.GetLastWriteTimeUtc(path), TimeSpan.Zero),
            IsDirectory: true));
    }

    public static long ComputeDirectorySize(string dir, CancellationToken ct, int maxEntries = 20000)
    {
        long total = 0;
        int seen = 0;
        var stack = new Stack<string>();
        stack.Push(dir);

        while (stack.Count > 0 && seen < maxEntries)
        {
            ct.ThrowIfCancellationRequested();
            var current = stack.Pop();
            try
            {
                if ((File.GetAttributes(current) & FileAttributes.ReparsePoint) != 0) continue;
                foreach (var file in Directory.EnumerateFiles(current))
                {
                    if (++seen > maxEntries) break;
                    try { total += new FileInfo(file).Length; } catch { }
                }
                foreach (var sub in Directory.EnumerateDirectories(current))
                {
                    if (seen > maxEntries) break;
                    stack.Push(sub);
                }
            }
            catch { }
        }
        return total;
    }

    private static IEnumerable<string> SafeEnumerateFiles(string dir)
    {
        try { return Directory.EnumerateFiles(dir).ToList(); }
        catch { return []; }
    }

    private static IEnumerable<string> SafeEnumerateDirectories(string dir)
    {
        try { return Directory.EnumerateDirectories(dir).ToList(); }
        catch { return []; }
    }

    private static IEnumerable<string> SafeEnumerateFileSystemEntries(string dir)
    {
        try { return Directory.EnumerateFileSystemEntries(dir).ToList(); }
        catch { return []; }
    }

    private static IEnumerable<string> SafeEnumerateFilesRecursive(string root, int maxDepth, CancellationToken ct)
    {
        var results = new List<string>();
        var queue = new Queue<(string Dir, int Depth)>();
        queue.Enqueue((root, 0));

        while (queue.Count > 0)
        {
            ct.ThrowIfCancellationRequested();
            var (dir, depth) = queue.Dequeue();
            try
            {
                if ((File.GetAttributes(dir) & FileAttributes.ReparsePoint) != 0) continue;
                results.AddRange(Directory.EnumerateFiles(dir));
                if (depth < maxDepth)
                {
                    foreach (var sub in Directory.EnumerateDirectories(dir))
                        queue.Enqueue((sub, depth + 1));
                }
            }
            catch { }
        }

        return results;
    }
}

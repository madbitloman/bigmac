using System.Diagnostics;
using System.Globalization;
using BigMac.Core.Models;
using BigMac.Core.Security;

namespace BigMac.Core.Cleaner;

/// <summary>
/// Scans Windows-native reclaimable locations on demand, including Dev Cleaner targets:
/// - Package manager caches (npm, pnpm, yarn, NuGet, Cargo, Gradle, uv, pip, HuggingFace hub)
/// - Docker containers, dangling volumes, build cache (via docker CLI if present) + Docker Desktop ext4.vhdx (inspection-only/blocked)
/// - Linked Git worktrees (clean/dirty/locked detection with Review/Blocked guards)
/// Safe caches are eligible for quick selection; downloads, large files, HuggingFace weights,
/// Docker containers/volumes, and Git worktrees are flagged for review or blocked and never pre-selected.
/// </summary>
public sealed class JunkScanner
{
    public async Task<IReadOnlyList<CleanCategorySummary>> ScanAsync(
        CancellationToken ct = default,
        IProgress<string>? progress = null,
        string? customRootForTesting = null,
        bool includeDockerCli = true)
    {
        return await Task.Run(() => ScanInternal(ct, progress, customRootForTesting, includeDockerCli), ct);
    }

    private static IReadOnlyList<CleanCategorySummary> ScanInternal(
        CancellationToken ct,
        IProgress<string>? progress,
        string? customRoot,
        bool includeDockerCli)
    {
        var items = new List<CleanItem>();
        var userProfile = customRoot ?? Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        var localAppData = customRoot is not null
            ? Path.Combine(customRoot, "AppData", "Local")
            : Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
        var roamingAppData = customRoot is not null
            ? Path.Combine(customRoot, "AppData", "Roaming")
            : Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData);

        long minDirBytes = customRoot is not null ? 1 : 256 * 1024;
        long minTempBytes = customRoot is not null ? 1 : 64 * 1024;

        // 1. Developer package manager caches (npm, pnpm, yarn, NuGet, Cargo, Gradle, uv, pip, HuggingFace hub)
        progress?.Report("Scanning developer package caches...");
        ScanPackageManagerCaches(userProfile, localAppData, roamingAppData, minDirBytes, items, ct);

        // 2. Docker Desktop VM disks (inspection-only / blocked) + Docker CLI containers/volumes/build cache
        progress?.Report("Checking Docker Desktop disks and caches...");
        items.AddRange(ScanDockerVmDisks(localAppData));
        if (includeDockerCli && customRoot is null)
        {
            items.AddRange(ScanDockerCli(ct));
        }

        // 3. Linked Git worktrees (clean / dirty / locked with Review / Blocked guards)
        progress?.Report("Scanning Git worktrees...");
        var devRoots = DiscoverDevRoots(userProfile);
        items.AddRange(ScanGitWorktrees(devRoots, ct));

        // 4. Temp files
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
            CollectDirectoryChildren(dir, CleanCategoryKind.TempFiles, isSafe: true, caution: null, items, ct, prefixLabel: label, minBytes: minTempBytes);
        }

        // 5. Browser caches (Chrome, Edge, Brave, Opera, Opera GX, Vivaldi, Firefox)
        progress?.Report("Scanning browser caches...");
        (string Name, string Path)[] browserCaches =
        [
            ("Chrome Cache", Path.Combine(localAppData, "Google", "Chrome", "User Data", "Default", "Cache", "Cache_Data")),
            ("Chrome Code Cache", Path.Combine(localAppData, "Google", "Chrome", "User Data", "Default", "Code Cache")),
            ("Edge Cache", Path.Combine(localAppData, "Microsoft", "Edge", "User Data", "Default", "Cache", "Cache_Data")),
            ("Edge Code Cache", Path.Combine(localAppData, "Microsoft", "Edge", "User Data", "Default", "Code Cache")),
            ("Brave Cache", Path.Combine(localAppData, "BraveSoftware", "Brave-Browser", "User Data", "Default", "Cache", "Cache_Data")),
            ("Opera Cache", Path.Combine(localAppData, "Opera Software", "Opera Stable", "Cache", "Cache_Data")),
            ("Opera GX Cache", Path.Combine(localAppData, "Opera Software", "Opera GX Stable", "Cache", "Cache_Data")),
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
                    AddDirectoryItemIfNonEmpty($"Firefox ({Path.GetFileName(profile)})", cache2, CleanCategoryKind.BrowserCaches, isSafe: true, isDev: false, null, items, ct, minDirBytes, userProfile);
                }
            }
            else
            {
                AddDirectoryItemIfNonEmpty(name, path, CleanCategoryKind.BrowserCaches, isSafe: true, isDev: false, null, items, ct, minDirBytes, userProfile);
            }
        }

        // 6. Crash dumps & logs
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
            AddDirectoryItemIfNonEmpty(name, path, CleanCategoryKind.CrashDumpsAndLogs, isSafe: true, isDev: false, null, items, ct, minDirBytes, userProfile);
        }

        // 7. Old downloads (90+ days, always marked review)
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

        // 8. Large files (500 MB+ in Downloads / Desktop / Videos, always marked review)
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

    private static void ScanPackageManagerCaches(
        string userProfile,
        string localAppData,
        string roamingAppData,
        long minDirBytes,
        List<CleanItem> items,
        CancellationToken ct)
    {
        (string Name, string Path, bool IsSafe, string? Caution)[] pkgCaches =
        [
            ("npm cache", Path.Combine(localAppData, "npm-cache"), true, null),
            ("npm cache (Roaming)", Path.Combine(roamingAppData, "npm-cache"), true, null),
            ("npm _cacache", Path.Combine(userProfile, ".npm", "_cacache"), true, null),
            ("pnpm store", Path.Combine(localAppData, "pnpm", "store"), true, null),
            ("pnpm cache", Path.Combine(localAppData, "pnpm-cache"), true, null),
            ("pnpm store (home)", Path.Combine(userProfile, ".pnpm-store"), true, null),
            ("Yarn cache", Path.Combine(localAppData, "Yarn", "Cache"), true, null),
            ("Yarn Berry cache", Path.Combine(userProfile, ".yarn", "berry", "cache"), true, null),
            ("NuGet HTTP cache", Path.Combine(localAppData, "NuGet", "v3-cache"), true, null),
            ("NuGet global packages", Path.Combine(userProfile, ".nuget", "packages"), false, "Restored automatically on next dotnet build"),
            ("Cargo registry cache", Path.Combine(userProfile, ".cargo", "registry", "cache"), true, null),
            ("Cargo registry sources", Path.Combine(userProfile, ".cargo", "registry", "src"), true, null),
            ("Cargo git checkouts", Path.Combine(userProfile, ".cargo", "git", "checkouts"), true, null),
            ("Gradle caches", Path.Combine(userProfile, ".gradle", "caches"), true, null),
            ("Gradle wrapper dists", Path.Combine(userProfile, ".gradle", "wrapper", "dists"), true, null),
            ("uv cache", Path.Combine(localAppData, "uv", "cache"), true, null),
            ("uv cache (home)", Path.Combine(userProfile, ".cache", "uv"), true, null),
            ("pip cache", Path.Combine(localAppData, "pip", "Cache"), true, null),
            ("pip cache (home)", Path.Combine(userProfile, ".cache", "pip"), true, null),
            ("HuggingFace hub cache", Path.Combine(userProfile, ".cache", "huggingface", "hub"), false, "Large ML model weights — slow to re-download")
        ];

        var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var (name, path, isSafe, caution) in pkgCaches)
        {
            ct.ThrowIfCancellationRequested();
            var norm = Path.GetFullPath(path);
            if (!seen.Add(norm)) continue;
            AddDirectoryItemIfNonEmpty(name, path, CleanCategoryKind.PackageManagers, isSafe, isDev: true, caution, items, ct, minDirBytes, userProfile);
        }
    }

    // MARK: - Docker Desktop VM Disks (Inspection-Only / Blocked) & Docker CLI

    public static IReadOnlyList<CleanItem> ScanDockerVmDisks(string localAppData)
    {
        var items = new List<CleanItem>();
        (string Label, string Path)[] candidates =
        [
            ("Docker Desktop ext4.vhdx", Path.Combine(localAppData, "Docker", "wsl", "data", "ext4.vhdx")),
            ("Docker Desktop docker_data.vhdx", Path.Combine(localAppData, "Docker", "wsl", "disk", "docker_data.vhdx")),
            ("Docker Desktop main ext4.vhdx", Path.Combine(localAppData, "Docker", "wsl", "main", "ext4.vhdx"))
        ];

        foreach (var (label, path) in candidates)
        {
            if (!File.Exists(path)) continue;
            try
            {
                var fi = new FileInfo(path);
                if (fi.Length <= 0) continue;
                items.Add(new CleanItem(
                    Id: $"vmdisk:{path}",
                    Name: label,
                    Path: path,
                    Category: CleanCategoryKind.Docker,
                    SizeBytes: fi.Length,
                    IsSafe: false,
                    CautionNote: "Inspection-only: compact or clean data inside Docker Desktop without corrupting WSL2 VM state",
                    LastModified: new DateTimeOffset(fi.LastWriteTimeUtc, TimeSpan.Zero),
                    IsDirectory: false,
                    IsDev: true,
                    BlockedReason: "Inspection-only — compact or reset inside Docker Desktop",
                    ActionKind: CleanActionKind.VmDiskInspectionOnly));
            }
            catch { }
        }
        return items;
    }

    public static IReadOnlyList<CleanItem> ScanDockerCli(CancellationToken ct = default)
    {
        var items = new List<CleanItem>();
        var ver = RunProcess("docker", ["version", "--format", "{{.Server.Version}}"], timeoutMs: 4000);
        if (!ver.Ok) return items;

        var ctxRes = RunProcess("docker", ["context", "show"], timeoutMs: 3000);
        var ctx = ctxRes.Ok && !string.IsNullOrWhiteSpace(ctxRes.Stdout) ? ctxRes.Stdout.Trim() : "default";
        bool isLocal = IsLocalDockerContext(ctx);
        string? remoteBlock = isLocal ? null : $"Remote Docker context '{ctx}' — switch to a local context first";

        ct.ThrowIfCancellationRequested();

        // 1. Running containers
        var runPs = RunProcess("docker", ["--context", ctx, "ps", "--size", "--filter", "status=running", "--format", "{{.ID}}\t{{.Names}}\t{{.Image}}\t{{.Size}}\t{{.Status}}"], 8000);
        if (runPs.Ok)
        {
            items.AddRange(ParseDockerContainersOutput(runPs.Stdout, running: true, ctx, remoteBlock));
        }

        // 2. Stopped / exited / created / paused / dead containers
        var stopPs = RunProcess("docker", ["--context", ctx, "ps", "-a", "--size", "--filter", "status=exited", "--filter", "status=created", "--filter", "status=paused", "--filter", "status=dead", "--format", "{{.ID}}\t{{.Names}}\t{{.Image}}\t{{.Size}}\t{{.Status}}"], 8000);
        if (stopPs.Ok)
        {
            items.AddRange(ParseDockerContainersOutput(stopPs.Stdout, running: false, ctx, remoteBlock));
        }

        ct.ThrowIfCancellationRequested();

        // 3. Dangling volumes with sizes from `docker system df -v`
        var dfv = RunProcess("docker", ["--context", ctx, "system", "df", "-v"], 10000);
        var volSizes = dfv.Ok ? ParseDockerVolumeSizes(dfv.Stdout) : new Dictionary<string, long>(StringComparer.Ordinal);
        var vols = RunProcess("docker", ["--context", ctx, "volume", "ls", "-q", "--filter", "dangling=true"], 6000);
        if (vols.Ok)
        {
            foreach (var raw in vols.Stdout.Replace("\r\n", "\n").Split('\n'))
            {
                var vname = raw.Trim();
                if (string.IsNullOrEmpty(vname)) continue;
                volSizes.TryGetValue(vname, out long vbytes);
                items.Add(new CleanItem(
                    Id: $"docker:volume:{vname}",
                    Name: $"volume/{vname}",
                    Path: $"docker:/volume/{vname}",
                    Category: CleanCategoryKind.Docker,
                    SizeBytes: vbytes,
                    IsSafe: false,
                    CautionNote: "Unattached Docker volume (permanent removal — may contain database data)",
                    IsDirectory: false,
                    IsDev: true,
                    BlockedReason: remoteBlock,
                    ActionKind: CleanActionKind.DockerVolume,
                    ActionTargetId: vname,
                    DockerContext: ctx));
            }
        }

        // 4. Reclaimable BuildKit cache (safe & regenerable)
        var df = RunProcess("docker", ["--context", ctx, "system", "df", "--format", "{{.Type}}\t{{.Reclaimable}}"], 6000);
        if (df.Ok)
        {
            items.AddRange(ParseDockerBuildCacheOutput(df.Stdout, ctx, remoteBlock));
        }

        return items;
    }

    public static IReadOnlyList<CleanItem> ParseDockerContainersOutput(
        string output,
        bool running,
        string dockerContext = "default",
        string? blockedReason = null)
    {
        var items = new List<CleanItem>();
        foreach (var raw in output.Replace("\r\n", "\n").Split('\n'))
        {
            if (string.IsNullOrWhiteSpace(raw)) continue;
            var cols = raw.Split('\t');
            if (cols.Length < 5) continue;
            var id = cols[0].Trim();
            var name = cols[1].Trim();
            var image = cols[2].Trim();
            var writable = ParseDockerSize(cols[3]);
            var status = cols[4].Trim();
            if (string.IsNullOrEmpty(id)) continue;

            items.Add(new CleanItem(
                Id: running ? $"docker:running:{id}" : $"docker:stopped:{id}",
                Name: running ? $"running/{name}" : $"container/{name}",
                Path: running ? $"docker:/running/{name}" : $"docker:/container/{name}",
                Category: CleanCategoryKind.Docker,
                SizeBytes: writable,
                IsSafe: false,
                CautionNote: running
                    ? $"Running container ({image}) · {status} — stops gracefully before removing"
                    : $"Stopped container ({image}) · {status} — permanent removal",
                IsDirectory: false,
                IsDev: true,
                BlockedReason: blockedReason,
                ActionKind: running ? CleanActionKind.DockerRunningContainer : CleanActionKind.DockerStoppedContainer,
                ActionTargetId: id,
                DockerContext: dockerContext));
        }
        return items;
    }

    public static IReadOnlyList<CleanItem> ParseDockerBuildCacheOutput(
        string output,
        string dockerContext = "default",
        string? blockedReason = null)
    {
        var items = new List<CleanItem>();
        foreach (var raw in output.Replace("\r\n", "\n").Split('\n'))
        {
            var cols = raw.Split('\t');
            if (cols.Length != 2) continue;
            if (!cols[0].Trim().Equals("Build Cache", StringComparison.OrdinalIgnoreCase)) continue;
            long bytes = ParseDockerSize(cols[1]);
            if (bytes <= 0) continue;

            items.Add(new CleanItem(
                Id: "docker:buildcache",
                Name: "Docker build cache",
                Path: "docker:/build-cache",
                Category: CleanCategoryKind.Docker,
                SizeBytes: bytes,
                IsSafe: string.IsNullOrWhiteSpace(blockedReason),
                CautionNote: $"Reclaimable BuildKit cache (ctx={dockerContext})",
                IsDirectory: false,
                IsDev: true,
                BlockedReason: blockedReason,
                ActionKind: CleanActionKind.DockerBuildCache,
                ActionTargetId: "build-cache",
                DockerContext: dockerContext));
        }
        return items;
    }

    public static Dictionary<string, long> ParseDockerVolumeSizes(string dfVerbose)
    {
        var map = new Dictionary<string, long>(StringComparer.Ordinal);
        bool inVols = false;
        foreach (var raw in dfVerbose.Replace("\r\n", "\n").Split('\n'))
        {
            var line = raw.Trim();
            if (line.StartsWith("Local Volumes space usage:", StringComparison.OrdinalIgnoreCase))
            {
                inVols = true;
                continue;
            }
            if (inVols && line.StartsWith("Build cache usage:", StringComparison.OrdinalIgnoreCase))
                break;
            if (!inVols || string.IsNullOrEmpty(line) || line.StartsWith("VOLUME NAME", StringComparison.OrdinalIgnoreCase))
                continue;

            var cols = line.Split(' ', StringSplitOptions.RemoveEmptyEntries);
            if (cols.Length >= 3)
            {
                map[cols[0]] = ParseDockerSize(cols[2]);
            }
        }
        return map;
    }

    public static long ParseDockerSize(string raw)
    {
        if (string.IsNullOrWhiteSpace(raw)) return 0;
        var first = raw.Trim().Split(' ', StringSplitOptions.RemoveEmptyEntries).FirstOrDefault() ?? "";
        (string Suffix, double Scale)[] units =
        [
            ("TB", 1_000_000_000_000d),
            ("TiB", 1_099_511_627_776d),
            ("GB", 1_000_000_000d),
            ("GiB", 1_073_741_824d),
            ("MB", 1_000_000d),
            ("MiB", 1_048_576d),
            ("kB", 1_000d),
            ("KB", 1_000d),
            ("KiB", 1_024d),
            ("B", 1d)
        ];

        foreach (var (suffix, scale) in units)
        {
            if (first.EndsWith(suffix, StringComparison.Ordinal))
            {
                var numStr = first[..^suffix.Length];
                if (double.TryParse(numStr, NumberStyles.Float, CultureInfo.InvariantCulture, out double val) && val > 0)
                    return (long)(val * scale);
                return 0;
            }
        }
        return 0;
    }

    private static bool IsLocalDockerContext(string ctx)
    {
        var res = RunProcess("docker", ["context", "inspect", ctx, "--format", "{{.Endpoints.docker.Host}}"], 3000);
        if (!res.Ok) return false;
        var host = res.Stdout.Trim();
        return string.IsNullOrEmpty(host)
            || host.StartsWith("npipe://", StringComparison.OrdinalIgnoreCase)
            || host.StartsWith("unix://", StringComparison.OrdinalIgnoreCase);
    }

    // MARK: - Git Worktrees (clean / dirty / locked detection with Review / Blocked guards)

    public static IReadOnlyList<string> DiscoverDevRoots(string userProfile)
    {
        string[] candidates =
        [
            Path.Combine(userProfile, "Documents", "projects"),
            Path.Combine(userProfile, "Documents", "Projects"),
            Path.Combine(userProfile, "Projects"),
            Path.Combine(userProfile, "source", "repos"),
            Path.Combine(userProfile, "Developer"),
            Path.Combine(userProfile, "dev"),
            Path.Combine(userProfile, "Code"),
            Path.Combine(userProfile, "src"),
            Path.Combine(userProfile, "work"),
            Path.Combine(userProfile, "repos")
        ];

        var roots = new List<string>();
        var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var c in candidates)
        {
            if (!Directory.Exists(c)) continue;
            var norm = NormalizeDirPath(c);
            if (seen.Add(norm))
                roots.Add(c);
        }
        return roots;
    }

    public static IReadOnlyList<CleanItem> ScanGitWorktrees(IEnumerable<string> roots, CancellationToken ct = default)
    {
        var items = new List<CleanItem>();
        var seenWorktrees = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var stack = new Stack<(string Dir, int Depth)>();

        foreach (var r in roots)
        {
            if (Directory.Exists(r))
                stack.Push((r, 0));
        }

        while (stack.Count > 0)
        {
            ct.ThrowIfCancellationRequested();
            var (dir, depth) = stack.Pop();
            if (depth > 4) continue;

            try
            {
                if ((File.GetAttributes(dir) & FileAttributes.ReparsePoint) != 0) continue;
            }
            catch { continue; }

            var gitDir = Path.Combine(dir, ".git");
            if (Directory.Exists(gitDir))
            {
                foreach (var wt in InspectRepoWorktrees(dir, ct))
                {
                    var key = NormalizeDirPath(wt.Path);
                    if (seenWorktrees.Add(key))
                        items.Add(wt);
                }
                continue;
            }

            if (depth >= 4) continue;
            foreach (var sub in SafeEnumerateDirectories(dir))
            {
                var name = Path.GetFileName(sub);
                if (name is "node_modules" or ".git" or ".venv" or "venv" or "bin" or "obj" or "target" or ".build" or ".vs")
                    continue;
                stack.Push((sub, depth + 1));
            }
        }

        return items;
    }

    public sealed record ParsedWorktreeEntry(string WorktreePath, string Branch, bool Locked, bool Prunable);

    public static IReadOnlyList<ParsedWorktreeEntry> ParseWorktreePorcelain(string porcelainOutput)
    {
        var entries = new List<ParsedWorktreeEntry>();
        string? curPath = null;
        string curBranch = "detached";
        bool curLocked = false;
        bool curPrunable = false;

        void Flush()
        {
            if (!string.IsNullOrWhiteSpace(curPath))
            {
                entries.Add(new ParsedWorktreeEntry(curPath, curBranch, curLocked, curPrunable));
            }
            curPath = null;
            curBranch = "detached";
            curLocked = false;
            curPrunable = false;
        }

        foreach (var raw in porcelainOutput.Replace("\r\n", "\n").Split('\n'))
        {
            var line = raw.Trim();
            if (string.IsNullOrEmpty(line))
            {
                Flush();
            }
            else if (line.StartsWith("worktree ", StringComparison.Ordinal))
            {
                curPath = line["worktree ".Length..].Trim();
            }
            else if (line.StartsWith("branch refs/heads/", StringComparison.Ordinal))
            {
                curBranch = line["branch refs/heads/".Length..].Trim();
            }
            else if (line.StartsWith("locked", StringComparison.Ordinal))
            {
                curLocked = true;
            }
            else if (line.StartsWith("prunable", StringComparison.Ordinal))
            {
                curPrunable = true;
            }
        }
        Flush();
        return entries;
    }

    public static IReadOnlyList<CleanItem> InspectRepoWorktrees(string repoRoot, CancellationToken ct = default)
    {
        var items = new List<CleanItem>();
        var res = RunProcess("git", ["-C", repoRoot, "worktree", "list", "--porcelain"], 5000);
        if (!res.Ok) return items;

        var parsed = ParseWorktreePorcelain(res.Stdout);
        var mainNorm = NormalizeDirPath(repoRoot);
        var repoName = Path.GetFileName(mainNorm);

        for (int i = 0; i < parsed.Count; i++)
        {
            ct.ThrowIfCancellationRequested();
            // Skip main checkout (index 0) and prunable entries
            if (i == 0 || parsed[i].Prunable) continue;

            var entry = parsed[i];
            var norm = NormalizeDirPath(entry.WorktreePath);
            if (norm.Equals(mainNorm, StringComparison.OrdinalIgnoreCase)) continue;
            if (!Directory.Exists(norm)) continue;

            // Reciprocal .git file check inside linked worktree
            var gitPointer = Path.Combine(norm, ".git");
            if (!File.Exists(gitPointer) && !Directory.Exists(gitPointer)) continue;

            GitWorktreeState state;
            if (entry.Locked)
            {
                state = GitWorktreeState.Locked;
            }
            else
            {
                var st = RunProcess("git", ["-C", norm, "status", "--porcelain"], 5000);
                if (!st.Ok)
                    state = GitWorktreeState.Unknown;
                else if (!string.IsNullOrWhiteSpace(st.Stdout))
                    state = GitWorktreeState.Dirty;
                else
                    state = GitWorktreeState.Clean;
            }

            long size = ComputeDirectorySize(norm, ct, maxEntries: 5000);
            var stateText = state switch
            {
                GitWorktreeState.Clean => "clean",
                GitWorktreeState.Dirty => "uncommitted changes",
                GitWorktreeState.Locked => "locked",
                _ => "status unknown (git check failed)"
            };
            string? blocked = state switch
            {
                GitWorktreeState.Locked => "Worktree is locked (run 'git worktree unlock' first)",
                GitWorktreeState.Unknown => "Blocked: git status failed — inspect manually before removing",
                _ => null
            };

            items.Add(new CleanItem(
                Id: $"worktree:{norm}",
                Name: Path.GetFileName(norm),
                Path: norm,
                Category: CleanCategoryKind.GitWorktrees,
                SizeBytes: size,
                IsSafe: false, // Whole worktrees ALWAYS require review, never auto-selected
                CautionNote: $"Git worktree of {repoName} ({entry.Branch}) · {stateText}",
                LastModified: new DateTimeOffset(Directory.GetLastWriteTimeUtc(norm), TimeSpan.Zero),
                IsDirectory: true,
                IsDev: true,
                BlockedReason: blocked,
                ActionKind: CleanActionKind.GitWorktree,
                ActionTargetId: entry.Branch,
                RepoRoot: mainNorm,
                WorktreeState: state));
        }

        return items;
    }

    // MARK: - Safe Execution (Revalidating Worktrees, Blocking Inspection-Only VM Disks, Docker CLI)

    public static TrashOutcome ExecuteCleanItems(IEnumerable<CleanItem> items, bool dryRun = false)
    {
        var failures = new List<string>();
        int succeeded = 0;
        long reclaimed = 0;

        foreach (var item in items)
        {
            if (item.IsBlocked || item.ActionKind == CleanActionKind.VmDiskInspectionOnly)
            {
                failures.Add($"{item.Path}: refused ({item.BlockedReason ?? "inspection-only item"})");
                continue;
            }

            if (item.ActionKind == CleanActionKind.GitWorktree)
            {
                if (!dryRun && !string.IsNullOrWhiteSpace(item.RepoRoot))
                {
                    var live = InspectRepoWorktrees(item.RepoRoot);
                    var match = live.FirstOrDefault(w => NormalizeDirPath(w.Path).Equals(NormalizeDirPath(item.Path), StringComparison.OrdinalIgnoreCase));
                    if (match is null)
                    {
                        failures.Add($"{item.Path}: refused (worktree is no longer registered)");
                        continue;
                    }
                    if (match.WorktreeState is GitWorktreeState.Locked or GitWorktreeState.Unknown)
                    {
                        failures.Add($"{item.Path}: refused ({match.BlockedReason ?? "worktree is locked or unknown"})");
                        continue;
                    }
                    if (item.WorktreeState == GitWorktreeState.Clean && match.WorktreeState == GitWorktreeState.Dirty)
                    {
                        failures.Add($"{item.Path}: refused (worktree gained uncommitted changes since scan)");
                        continue;
                    }
                }

                var wtRes = RecycleBin.MoveToRecycleBin([(item.Path, item.SizeBytes)], dryRun);
                succeeded += wtRes.SucceededCount;
                reclaimed += wtRes.ReclaimedBytes;
                failures.AddRange(wtRes.Failures);
                continue;
            }

            if (item.IsPermanentAction)
            {
                if (dryRun)
                {
                    succeeded++;
                    reclaimed += item.SizeBytes;
                    continue;
                }

                var (ok, err) = ExecuteDockerAction(item);
                if (ok)
                {
                    succeeded++;
                    reclaimed += item.SizeBytes;
                }
                else
                {
                    failures.Add($"{item.Path}: {err}");
                }
                continue;
            }

            var res = RecycleBin.MoveToRecycleBin([(item.Path, item.SizeBytes)], dryRun);
            succeeded += res.SucceededCount;
            reclaimed += res.ReclaimedBytes;
            failures.AddRange(res.Failures);
        }

        return new TrashOutcome(succeeded, reclaimed, failures);
    }

    private static (bool Ok, string Error) ExecuteDockerAction(CleanItem item)
    {
        var ctx = string.IsNullOrWhiteSpace(item.DockerContext) ? "default" : item.DockerContext;
        if (!IsLocalDockerContext(ctx))
            return (false, $"refused: Docker context '{ctx}' is not local");

        var id = item.ActionTargetId ?? string.Empty;
        switch (item.ActionKind)
        {
            case CleanActionKind.DockerStoppedContainer:
            {
                var r = RunProcess("docker", ["--context", ctx, "rm", id], 20000);
                return r.Ok ? (true, string.Empty) : (false, $"docker rm failed: {r.Stderr.Trim()}");
            }
            case CleanActionKind.DockerRunningContainer:
            {
                var stop = RunProcess("docker", ["--context", ctx, "stop", "--time", "10", id], 20000);
                if (!stop.Ok)
                    return (false, $"aborted: container failed to stop gracefully ({stop.Stderr.Trim()})");
                var rm = RunProcess("docker", ["--context", ctx, "rm", id], 20000);
                return rm.Ok ? (true, string.Empty) : (false, $"docker rm failed: {rm.Stderr.Trim()}");
            }
            case CleanActionKind.DockerVolume:
            {
                var r = RunProcess("docker", ["--context", ctx, "volume", "rm", id], 20000);
                return r.Ok ? (true, string.Empty) : (false, $"docker volume rm failed: {r.Stderr.Trim()}");
            }
            case CleanActionKind.DockerBuildCache:
            {
                var r = RunProcess("docker", ["--context", ctx, "builder", "prune", "-f"], 60000);
                return r.Ok ? (true, string.Empty) : (false, $"docker builder prune failed: {r.Stderr.Trim()}");
            }
            default:
                return (false, "unsupported action");
        }
    }

    public static IReadOnlyList<CleanCategorySummary> GroupCategories(IEnumerable<CleanItem> items)
    {
        var meta = new Dictionary<CleanCategoryKind, (string Title, string Description)>
        {
            [CleanCategoryKind.TempFiles] = ("Temporary files", "Windows and user temporary files left behind by installers and apps"),
            [CleanCategoryKind.BrowserCaches] = ("Browser caches", "Rebuilt automatically by Chrome, Edge, Brave, Opera, and Firefox"),
            [CleanCategoryKind.PackageManagers] = ("Package manager caches", "npm, pnpm, yarn, NuGet, Cargo, Gradle, uv, pip, and HuggingFace hub caches"),
            [CleanCategoryKind.CrashDumpsAndLogs] = ("Crash dumps & shader caches", "Windows Error Reporting archives, crash dumps, and GPU shader caches"),
            [CleanCategoryKind.BuildArtifacts] = ("Build artifacts", "Local build outputs and frontend caches"),
            [CleanCategoryKind.Docker] = ("Docker containers, volumes & VM disks", "Unused containers, dangling volumes, BuildKit cache, and inspection-only WSL2 VM disk images"),
            [CleanCategoryKind.GitWorktrees] = ("Git worktrees", "Linked Git worktrees detected across developer folders — always reviewed before removal"),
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
        string prefixLabel,
        long minBytes = 64 * 1024)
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
                if (size < minBytes) continue;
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
        bool isDev,
        string? caution,
        List<CleanItem> sink,
        CancellationToken ct,
        long minBytes = 256 * 1024,
        string? userProfileOverride = null)
    {
        if (!Directory.Exists(path)) return;
        if (!PathSafety.IsSafeToTrash(path, out _, userProfileOverride)) return;
        long size = ComputeDirectorySize(path, ct, maxEntries: 25000);
        if (size < minBytes) return;

        sink.Add(new CleanItem(
            Id: $"dir:{path}",
            Name: displayName,
            Path: path,
            Category: category,
            SizeBytes: size,
            IsSafe: isSafe,
            CautionNote: caution,
            LastModified: new DateTimeOffset(Directory.GetLastWriteTimeUtc(path), TimeSpan.Zero),
            IsDirectory: true,
            IsDev: isDev));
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

    private static string NormalizeDirPath(string path) =>
        Path.GetFullPath(path).TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar);

    private static (bool Ok, string Stdout, string Stderr) RunProcess(string fileName, string[] args, int timeoutMs)
    {
        try
        {
            var psi = new ProcessStartInfo
            {
                FileName = fileName,
                RedirectStandardOutput = true,
                RedirectStandardError = true,
                UseShellExecute = false,
                CreateNoWindow = true
            };
            foreach (var a in args) psi.ArgumentList.Add(a);
            using var p = Process.Start(psi);
            if (p is null) return (false, string.Empty, "failed to start process");
            var stdoutTask = p.StandardOutput.ReadToEndAsync();
            var stderrTask = p.StandardError.ReadToEndAsync();
            if (!p.WaitForExit(timeoutMs))
            {
                try { p.Kill(entireProcessTree: true); } catch { }
                return (false, string.Empty, "timed out");
            }
            return (p.ExitCode == 0, stdoutTask.Result, stderrTask.Result);
        }
        catch (Exception ex)
        {
            return (false, string.Empty, ex.Message);
        }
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

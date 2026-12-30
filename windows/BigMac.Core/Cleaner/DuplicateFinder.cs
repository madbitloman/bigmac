using System.Security.Cryptography;
using BigMac.Core.Models;
using BigMac.Core.Security;

namespace BigMac.Core.Cleaner;

/// <summary>
/// Byte-identical duplicate finder:
/// Phase 1: group by exact file size (>= minBytes)
/// Phase 2: 64 KB head + 64 KB tail partial SHA-256
/// Phase 3: full SHA-256 verification
/// Invariant: at least one copy (oldest / shortest path) is always marked Keep = true.
/// </summary>
public sealed class DuplicateFinder
{
    private const int PartialChunkSize = 64 * 1024;

    public async Task<IReadOnlyList<DuplicateGroup>> ScanAsync(
        IEnumerable<string> roots,
        long minBytes = 1024 * 1024,
        CancellationToken ct = default,
        IProgress<string>? progress = null)
    {
        return await Task.Run(() => ScanInternal(roots, minBytes, ct, progress), ct);
    }

    private static IReadOnlyList<DuplicateGroup> ScanInternal(
        IEnumerable<string> roots,
        long minBytes,
        CancellationToken ct,
        IProgress<string>? progress)
    {
        var bySize = new Dictionary<long, List<string>>();
        var visited = new HashSet<string>(StringComparer.OrdinalIgnoreCase);

        progress?.Report("Indexing file sizes...");
        foreach (var root in roots.Where(Directory.Exists))
        {
            var stack = new Stack<string>();
            stack.Push(root);
            while (stack.Count > 0)
            {
                ct.ThrowIfCancellationRequested();
                var dir = stack.Pop();
                var dirName = Path.GetFileName(dir);
                if (dirName is ".git" or "node_modules" or ".vs" or "bin" or "obj") continue;

                try
                {
                    if ((File.GetAttributes(dir) & FileAttributes.ReparsePoint) != 0) continue;

                    foreach (var file in Directory.EnumerateFiles(dir))
                    {
                        ct.ThrowIfCancellationRequested();
                        if (!visited.Add(file)) continue;
                        try
                        {
                            var attrs = File.GetAttributes(file);
                            if ((attrs & (FileAttributes.ReparsePoint | FileAttributes.System)) != 0) continue;
                            var len = new FileInfo(file).Length;
                            if (len < minBytes) continue;
                            if (!PathSafety.IsSafeToTrash(file, out _)) continue;

                            if (!bySize.TryGetValue(len, out var list))
                            {
                                list = [];
                                bySize[len] = list;
                            }
                            list.Add(file);
                        }
                        catch { }
                    }

                    foreach (var sub in Directory.EnumerateDirectories(dir))
                        stack.Push(sub);
                }
                catch { }
            }
        }

        progress?.Report("Comparing 64 KB partial hashes...");
        var byPartial = new Dictionary<string, List<(string Path, long Size)>>();
        foreach (var (size, paths) in bySize)
        {
            if (paths.Count < 2) continue;
            foreach (var p in paths)
            {
                ct.ThrowIfCancellationRequested();
                var partial = ComputePartialHash(p, size);
                if (partial is null) continue;
                var key = $"{size}:{partial}";
                if (!byPartial.TryGetValue(key, out var list))
                {
                    list = [];
                    byPartial[key] = list;
                }
                list.Add((p, size));
            }
        }

        progress?.Report("Verifying full SHA-256 digests...");
        var byFull = new Dictionary<string, (long Size, List<string> Paths)>();
        foreach (var candidates in byPartial.Values)
        {
            if (candidates.Count < 2) continue;
            foreach (var (path, size) in candidates)
            {
                ct.ThrowIfCancellationRequested();
                var full = ComputeFullSha256(path);
                if (full is null) continue;
                if (!byFull.TryGetValue(full, out var entry))
                {
                    entry = (size, []);
                    byFull[full] = entry;
                }
                entry.Paths.Add(path);
            }
        }

        var groups = new List<DuplicateGroup>();
        foreach (var (sha, (size, paths)) in byFull)
        {
            if (paths.Count < 2) continue;
            var ordered = paths
                .Select(p => (Path: p, Modified: new DateTimeOffset(File.GetLastWriteTimeUtc(p), TimeSpan.Zero)))
                .OrderBy(x => x.Path.Length)
                .ThenBy(x => x.Modified)
                .ToList();

            var entries = ordered
                .Select((item, idx) => new DuplicateFileEntry(
                    Path: item.Path,
                    Folder: Path.GetDirectoryName(item.Path) ?? "",
                    FileName: Path.GetFileName(item.Path),
                    LastModified: item.Modified,
                    Keep: idx == 0))
                .ToList();

            groups.Add(new DuplicateGroup(sha, size, entries));
        }

        return groups.OrderByDescending(g => g.ReclaimableBytes).ToList();
    }

    private static string? ComputePartialHash(string path, long size)
    {
        try
        {
            using var fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite);
            using var sha = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
            var buf = new byte[Math.Min(PartialChunkSize, (int)Math.Min(size, PartialChunkSize))];
            int read = fs.Read(buf, 0, buf.Length);
            sha.AppendData(buf, 0, read);

            if (size > PartialChunkSize)
            {
                long tailOffset = Math.Max(PartialChunkSize, size - PartialChunkSize);
                fs.Seek(tailOffset, SeekOrigin.Begin);
                int tailRead = fs.Read(buf, 0, buf.Length);
                sha.AppendData(buf, 0, tailRead);
            }

            return Convert.ToHexString(sha.GetHashAndReset()).ToLowerInvariant();
        }
        catch
        {
            return null;
        }
    }

    private static string? ComputeFullSha256(string path)
    {
        try
        {
            using var fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite);
            return Convert.ToHexString(SHA256.HashData(fs)).ToLowerInvariant();
        }
        catch
        {
            return null;
        }
    }
}

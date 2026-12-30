namespace BigMac.Core.Models;

public enum CleanCategoryKind
{
    TempFiles,
    BrowserCaches,
    PackageManagers,
    CrashDumpsAndLogs,
    BuildArtifacts,
    OldDownloads,
    LargeFiles,
    RecycleBin
}

public sealed record CleanItem(
    string Id,
    string Name,
    string Path,
    CleanCategoryKind Category,
    long SizeBytes,
    bool IsSafe,
    string? CautionNote = null,
    DateTimeOffset? LastModified = null,
    bool IsDirectory = false);

public sealed record CleanCategorySummary(
    CleanCategoryKind Kind,
    string Title,
    string Description,
    IReadOnlyList<CleanItem> Items)
{
    public long TotalBytes => Items.Sum(i => i.SizeBytes);
    public int SafeCount => Items.Count(i => i.IsSafe);
}

public sealed record DuplicateFileEntry(
    string Path,
    string Folder,
    string FileName,
    DateTimeOffset LastModified,
    bool Keep);

public sealed record DuplicateGroup(
    string Sha256,
    long FileSizeBytes,
    IReadOnlyList<DuplicateFileEntry> Files)
{
    public long ReclaimableBytes => FileSizeBytes * Math.Max(0, Files.Count - 1);
}

public sealed record InstalledApp(
    string Id,
    string Name,
    string Publisher,
    string Version,
    string? InstallLocation,
    string? UninstallCommand,
    long EstimatedSizeBytes,
    DateTimeOffset? InstallDate,
    IReadOnlyList<string> LeftoverPaths,
    long LeftoverBytes,
    bool IsSystemComponent = false);

public sealed record TrashOutcome(
    int SucceededCount,
    long ReclaimedBytes,
    IReadOnlyList<string> Failures);

public static class ByteFormat
{
    public static string Format(long bytes)
    {
        if (bytes < 0) bytes = 0;
        string[] units = ["B", "KB", "MB", "GB", "TB"];
        double value = bytes;
        int idx = 0;
        while (value >= 1024.0 && idx < units.Length - 1)
        {
            value /= 1024.0;
            idx++;
        }
        return idx == 0 ? $"{bytes} B" : $"{value:0.##} {units[idx]}";
    }
}

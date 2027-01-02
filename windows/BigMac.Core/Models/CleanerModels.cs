namespace BigMac.Core.Models;

public enum CleanCategoryKind
{
    TempFiles,
    BrowserCaches,
    PackageManagers,
    CrashDumpsAndLogs,
    BuildArtifacts,
    Docker,
    GitWorktrees,
    OldDownloads,
    LargeFiles,
    RecycleBin
}

public enum CleanActionKind
{
    FileRecycleBin,
    DockerStoppedContainer,
    DockerRunningContainer,
    DockerVolume,
    DockerBuildCache,
    VmDiskInspectionOnly,
    GitWorktree
}

public enum GitWorktreeState
{
    None,
    Clean,
    Dirty,
    Locked,
    Unknown
}

public static class CleanCategoryHelper
{
    public static bool IsDev(CleanCategoryKind kind) => kind is
        CleanCategoryKind.PackageManagers or
        CleanCategoryKind.BuildArtifacts or
        CleanCategoryKind.Docker or
        CleanCategoryKind.GitWorktrees;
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
    bool IsDirectory = false,
    bool IsDev = false,
    string? BlockedReason = null,
    CleanActionKind ActionKind = CleanActionKind.FileRecycleBin,
    string? ActionTargetId = null,
    string? DockerContext = null,
    string? RepoRoot = null,
    GitWorktreeState WorktreeState = GitWorktreeState.None)
{
    public bool IsBlocked => !string.IsNullOrWhiteSpace(BlockedReason);

    public bool IsDevItem => IsDev || CleanCategoryHelper.IsDev(Category);

    public bool IsPermanentAction => ActionKind is
        CleanActionKind.DockerStoppedContainer or
        CleanActionKind.DockerRunningContainer or
        CleanActionKind.DockerVolume or
        CleanActionKind.DockerBuildCache;
}

public sealed record CleanCategorySummary(
    CleanCategoryKind Kind,
    string Title,
    string Description,
    IReadOnlyList<CleanItem> Items)
{
    public long TotalBytes => Items.Where(i => !i.IsBlocked).Sum(i => i.SizeBytes);
    public int SafeCount => Items.Count(i => i.IsSafe && !i.IsBlocked);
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

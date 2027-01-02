using System.Diagnostics;
using BigMac.Core.Cleaner;
using BigMac.Core.Models;
using Xunit;

namespace BigMac.Tests;

public sealed class DevCleanerAndWorktreeTests
{
    [Fact]
    public async Task ScansDevPackageManagerCachesAndMarksHuggingFaceForReview()
    {
        var root = Path.Combine(Path.GetTempPath(), $"bigmac-dev-{Guid.NewGuid():N}");
        Directory.CreateDirectory(root);
        try
        {
            string[] dirs =
            [
                Path.Combine(root, "AppData", "Local", "npm-cache"),
                Path.Combine(root, "AppData", "Local", "pnpm", "store"),
                Path.Combine(root, "AppData", "Local", "Yarn", "Cache"),
                Path.Combine(root, "AppData", "Local", "NuGet", "v3-cache"),
                Path.Combine(root, ".cargo", "registry", "cache"),
                Path.Combine(root, ".gradle", "caches"),
                Path.Combine(root, "AppData", "Local", "uv", "cache"),
                Path.Combine(root, "AppData", "Local", "pip", "Cache"),
                Path.Combine(root, ".cache", "huggingface", "hub")
            ];

            foreach (var d in dirs)
            {
                Directory.CreateDirectory(d);
                await File.WriteAllBytesAsync(Path.Combine(d, "blob.bin"), new byte[4096]);
            }

            var scanner = new JunkScanner();
            var cats = await scanner.ScanAsync(customRootForTesting: root, includeDockerCli: false);
            var pkgCat = cats.Single(c => c.Kind == CleanCategoryKind.PackageManagers);

            Assert.True(pkgCat.Items.All(i => i.IsDevItem));
            Assert.Contains(pkgCat.Items, i => i.Name.Contains("npm", StringComparison.OrdinalIgnoreCase) && i.IsSafe);
            Assert.Contains(pkgCat.Items, i => i.Name.Contains("pnpm", StringComparison.OrdinalIgnoreCase) && i.IsSafe);
            Assert.Contains(pkgCat.Items, i => i.Name.Contains("Yarn", StringComparison.OrdinalIgnoreCase) && i.IsSafe);
            Assert.Contains(pkgCat.Items, i => i.Name.Contains("NuGet HTTP", StringComparison.OrdinalIgnoreCase) && i.IsSafe);
            Assert.Contains(pkgCat.Items, i => i.Name.Contains("Cargo", StringComparison.OrdinalIgnoreCase) && i.IsSafe);
            Assert.Contains(pkgCat.Items, i => i.Name.Contains("Gradle", StringComparison.OrdinalIgnoreCase) && i.IsSafe);
            Assert.Contains(pkgCat.Items, i => i.Name.Contains("uv", StringComparison.OrdinalIgnoreCase) && i.IsSafe);
            Assert.Contains(pkgCat.Items, i => i.Name.Contains("pip", StringComparison.OrdinalIgnoreCase) && i.IsSafe);

            var hf = pkgCat.Items.Single(i => i.Name.Contains("HuggingFace", StringComparison.OrdinalIgnoreCase));
            Assert.False(hf.IsSafe);
            Assert.False(hf.IsBlocked);
        }
        finally
        {
            Directory.Delete(root, true);
        }
    }

    [Fact]
    public void DockerDesktopVhdxIsBlockedInspectionOnlyAndRefusedByExecution()
    {
        var localAppData = Path.Combine(Path.GetTempPath(), $"bigmac-docker-{Guid.NewGuid():N}");
        var vhdxPath = Path.Combine(localAppData, "Docker", "wsl", "data", "ext4.vhdx");
        Directory.CreateDirectory(Path.GetDirectoryName(vhdxPath)!);
        try
        {
            File.WriteAllBytes(vhdxPath, new byte[8192]);

            var disks = JunkScanner.ScanDockerVmDisks(localAppData);
            var disk = Assert.Single(disks);
            Assert.Equal(CleanCategoryKind.Docker, disk.Category);
            Assert.True(disk.IsDevItem);
            Assert.False(disk.IsSafe);
            Assert.True(disk.IsBlocked);
            Assert.Equal(CleanActionKind.VmDiskInspectionOnly, disk.ActionKind);

            // Summary excludes blocked VM disks from reclaimable total
            var summary = JunkScanner.GroupCategories(disks).Single();
            Assert.Equal(0, summary.TotalBytes);

            // Execution refuses to touch the VM disk image
            var outcome = JunkScanner.ExecuteCleanItems([disk], dryRun: false);
            Assert.Equal(0, outcome.SucceededCount);
            Assert.Single(outcome.Failures);
            Assert.True(File.Exists(vhdxPath));
        }
        finally
        {
            Directory.Delete(localAppData, true);
        }
    }

    [Fact]
    public void ParsesDockerContainersVolumesAndBuildCacheCorrectly()
    {
        Assert.Equal(2_500_000_000L, JunkScanner.ParseDockerSize("2.5GB (virtual 4.1GB)"));
        Assert.Equal(120_000_000L, JunkScanner.ParseDockerSize("120MB"));
        Assert.Equal(512_000L, JunkScanner.ParseDockerSize("512kB"));

        var containers = JunkScanner.ParseDockerContainersOutput(
            "abc123\told_api\tnode:22\t45MB (virtual 900MB)\tExited (0) 3 days ago\n",
            running: false,
            dockerContext: "desktop-linux");
        var c = Assert.Single(containers);
        Assert.Equal(CleanActionKind.DockerStoppedContainer, c.ActionKind);
        Assert.False(c.IsSafe);
        Assert.Equal(45_000_000L, c.SizeBytes);

        var dfVerbose = """
            Local Volumes space usage:

            VOLUME NAME          LINKS     SIZE
            pg_data_old          0         1.2GB
            redis_tmp            0         34MB

            Build cache usage: 2.1GB
            """;
        var volSizes = JunkScanner.ParseDockerVolumeSizes(dfVerbose);
        Assert.Equal(1_200_000_000L, volSizes["pg_data_old"]);
        Assert.Equal(34_000_000L, volSizes["redis_tmp"]);

        var cache = JunkScanner.ParseDockerBuildCacheOutput("Images\t1GB\nBuild Cache\t3.4GB (100%)\n", "desktop-linux");
        var bc = Assert.Single(cache);
        Assert.True(bc.IsSafe);
        Assert.Equal(CleanActionKind.DockerBuildCache, bc.ActionKind);
        Assert.Equal(3_400_000_000L, bc.SizeBytes);
    }

    [Fact]
    public void DetectsCleanDirtyAndLockedGitWorktreesWithSafetyGuards()
    {
        var root = Path.Combine(Path.GetTempPath(), $"bigmac-wt-{Guid.NewGuid():N}");
        var repo = Path.Combine(root, "sample-repo");
        var wtClean = Path.Combine(root, "wt-clean");
        var wtDirty = Path.Combine(root, "wt-dirty");
        var wtLocked = Path.Combine(root, "wt-locked");
        Directory.CreateDirectory(repo);

        try
        {
            Assert.True(RunGit(repo, "init"));
            Assert.True(RunGit(repo, "config user.email test@example.com"));
            Assert.True(RunGit(repo, "config user.name TestUser"));
            File.WriteAllText(Path.Combine(repo, "README.md"), "hello\n");
            Assert.True(RunGit(repo, "add README.md"));
            Assert.True(RunGit(repo, "commit -m init"));

            Assert.True(RunGit(repo, $"worktree add -b feat-clean \"{wtClean}\""));
            Assert.True(RunGit(repo, $"worktree add -b feat-dirty \"{wtDirty}\""));
            File.WriteAllText(Path.Combine(wtDirty, "untracked.txt"), "dirty\n");
            Assert.True(RunGit(repo, $"worktree add -b feat-locked \"{wtLocked}\""));
            Assert.True(RunGit(repo, $"worktree lock \"{wtLocked}\""));

            var items = JunkScanner.InspectRepoWorktrees(repo);
            Assert.Equal(3, items.Count);
            Assert.All(items, i =>
            {
                Assert.Equal(CleanCategoryKind.GitWorktrees, i.Category);
                Assert.True(i.IsDevItem);
                Assert.False(i.IsSafe); // Worktrees are always review-required, never auto-selected
            });

            var clean = items.Single(i => i.Name == "wt-clean");
            Assert.Equal(GitWorktreeState.Clean, clean.WorktreeState);
            Assert.False(clean.IsBlocked);

            var dirty = items.Single(i => i.Name == "wt-dirty");
            Assert.Equal(GitWorktreeState.Dirty, dirty.WorktreeState);
            Assert.False(dirty.IsBlocked);

            var locked = items.Single(i => i.Name == "wt-locked");
            Assert.Equal(GitWorktreeState.Locked, locked.WorktreeState);
            Assert.True(locked.IsBlocked);

            // Locked worktree must be refused by execution
            var lockedOutcome = JunkScanner.ExecuteCleanItems([locked], dryRun: false);
            Assert.Equal(0, lockedOutcome.SucceededCount);
            Assert.Single(lockedOutcome.Failures);
            Assert.True(Directory.Exists(wtLocked));

            // Revalidation guard: if clean worktree becomes dirty before execution, refuse removal!
            File.WriteAllText(Path.Combine(wtClean, "new-change.txt"), "unsaved\n");
            var staleOutcome = JunkScanner.ExecuteCleanItems([clean], dryRun: false);
            Assert.Equal(0, staleOutcome.SucceededCount);
            Assert.Contains(staleOutcome.Failures, f => f.Contains("uncommitted changes", StringComparison.OrdinalIgnoreCase));
            Assert.True(Directory.Exists(wtClean));
        }
        finally
        {
            RunGit(repo, $"worktree unlock \"{wtLocked}\"");
            if (Directory.Exists(root))
                Directory.Delete(root, true);
        }
    }

    private static bool RunGit(string cwd, string args)
    {
        try
        {
            var psi = new ProcessStartInfo
            {
                FileName = "git",
                Arguments = args,
                WorkingDirectory = cwd,
                RedirectStandardOutput = true,
                RedirectStandardError = true,
                UseShellExecute = false,
                CreateNoWindow = true
            };
            using var p = Process.Start(psi);
            if (p is null) return false;
            p.WaitForExit(10000);
            return p.ExitCode == 0;
        }
        catch
        {
            return false;
        }
    }
}

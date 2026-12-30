using BigMac.Core.Security;
using Xunit;

namespace BigMac.Tests;

public sealed class PathSafetyTests
{
    private const string FakeProfile = @"C:\Users\Alex";

    [Theory]
    [InlineData("")]
    [InlineData("   ")]
    [InlineData(@"C:\")]
    [InlineData(@"D:\")]
    [InlineData(@"C:\Windows")]
    [InlineData(@"C:\Windows\System32\cmd.exe")]
    [InlineData(@"C:\Program Files\Git\bin\git.exe")]
    [InlineData(@"C:\Program Files (x86)\Common Files")]
    [InlineData(@"C:\ProgramData\Microsoft")]
    [InlineData(@"C:\Users")]
    [InlineData(@"C:\Users\Alex")]
    [InlineData(@"C:\Users\Alex\AppData")]
    [InlineData(@"C:\Users\Alex\AppData\Local")]
    [InlineData(@"C:\Users\Alex\Downloads")]
    [InlineData(@"C:\Users\Alex\.ssh\id_ed25519")]
    [InlineData(@"C:\Users\Alex\.aws\credentials")]
    [InlineData(@"C:\Users\Alex\NTUSER.DAT")]
    [InlineData(@"\\server\share\temp\foo.txt")]
    [InlineData(@"\\?\C:\Users\Alex\AppData\Local\Temp\foo.txt")]
    [InlineData(@"C:\Users\Alex\AppData\Local\Temp\..\..\Windows\System32")]
    public void RefusesDangerousWindowsPaths(string path)
    {
        Assert.False(PathSafety.IsSafeToTrash(path, out var reason, FakeProfile));
        Assert.False(string.IsNullOrWhiteSpace(reason));
    }

    [Theory]
    [InlineData(@"C:\Users\Alex\AppData\Local\Temp\installer_123.tmp")]
    [InlineData(@"C:\Users\Alex\AppData\Local\npm-cache")]
    [InlineData(@"C:\Users\Alex\Downloads\old-archive.zip")]
    [InlineData(@"C:\Windows\Temp\stale_setup.log")]
    [InlineData(@"C:\Windows\Minidump\010126-12345-01.dmp")]
    public void AllowsSafeWindowsCacheAndTempPaths(string path)
    {
        Assert.True(PathSafety.IsSafeToTrash(path, out var reason, FakeProfile), reason);
    }

    [Fact]
    public void RefusesSymlinksOnDisk()
    {
        var dir = Path.Combine(Path.GetTempPath(), $"bigmac-sym-{Guid.NewGuid():N}");
        Directory.CreateDirectory(dir);
        try
        {
            var realFile = Path.Combine(dir, "target.txt");
            File.WriteAllText(realFile, "data");
            var linkPath = Path.Combine(dir, "link.txt");
            File.CreateSymbolicLink(linkPath, realFile);

            Assert.True(PathSafety.IsSafeToTrash(realFile, out _));
            Assert.False(PathSafety.IsSafeToTrash(linkPath, out var reason));
            Assert.Contains("symbolic", reason, StringComparison.OrdinalIgnoreCase);
        }
        finally
        {
            Directory.Delete(dir, true);
        }
    }
}

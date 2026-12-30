using BigMac.Core.Cleaner;
using BigMac.Core.Models;
using BigMac.Core.Network;
using Xunit;

namespace BigMac.Tests;

public sealed class CleanerAndDuplicateTests
{
    [Fact]
    public async Task DuplicateFinderGroupsIdenticalFilesAndAlwaysKeepsOne()
    {
        var dir = Path.Combine(Path.GetTempPath(), $"bigmac-dup-{Guid.NewGuid():N}");
        Directory.CreateDirectory(dir);
        try
        {
            var payload = new byte[160_000];
            new Random(7).NextBytes(payload);

            var f1 = Path.Combine(dir, "orig.bin");
            var f2 = Path.Combine(dir, "copy1.bin");
            var f3 = Path.Combine(dir, "different.bin");
            await File.WriteAllBytesAsync(f1, payload);
            await File.WriteAllBytesAsync(f2, payload);

            var diffPayload = (byte[])payload.Clone();
            diffPayload[80_000] ^= 0xFF; // same size, same head/tail, different middle!
            await File.WriteAllBytesAsync(f3, diffPayload);

            var finder = new DuplicateFinder();
            var groups = await finder.ScanAsync([dir], minBytes: 1024);

            Assert.Single(groups);
            Assert.Equal(2, groups[0].Files.Count);
            Assert.Equal(1, groups[0].Files.Count(f => f.Keep));
            Assert.Equal(1, groups[0].Files.Count(f => !f.Keep));
            Assert.Equal(160_000, groups[0].ReclaimableBytes);
        }
        finally
        {
            Directory.Delete(dir, true);
        }
    }

    [Fact]
    public void ParsesWindowsNetstatOutputAndScoresRiskySockets()
    {
        var sample = """
            Active Connections

              Proto  Local Address          Foreign Address        State           PID
              TCP    192.168.1.50:54112     185.220.101.42:4444    ESTABLISHED     9001
              TCP    0.0.0.0:8080           0.0.0.0:0              LISTENING       9002
              TCP    192.168.1.50:54120     142.250.190.78:443     ESTABLISHED     9003
            """;

        var procs = new Dictionary<int, (string Name, string? Path, string Signer)>
        {
            [9001] = ("loader", @"C:\Users\Alex\AppData\Local\Temp\loader.exe", "Unsigned (temp/download)"),
            [9002] = ("devserver", @"C:\Tools\devserver.exe", "Unsigned"),
            [9003] = ("chrome", @"C:\Program Files\Google\Chrome\Application\chrome.exe", "Google LLC")
        };

        var conns = ConnectionMonitor.ParseNetstatOutput(sample, procs);
        Assert.Equal(3, conns.Count);
        Assert.Equal(RiskLevel.High, conns.Single(c => c.Pid == 9001).Risk);
        Assert.Equal(RiskLevel.Medium, conns.Single(c => c.Pid == 9002).Risk);
        Assert.Equal(RiskLevel.None, conns.Single(c => c.Pid == 9003).Risk);
    }
}

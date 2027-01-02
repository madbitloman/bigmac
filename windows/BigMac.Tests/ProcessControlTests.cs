using BigMac.Core.Network;
using Xunit;

namespace BigMac.Tests;

public sealed class ProcessControlTests
{
    [Theory]
    [InlineData(0, "System Idle")]
    [InlineData(4, "System")]
    [InlineData(-1, "invalid")]
    public void RefusesProtectedSystemPids(int pid, string name)
    {
        Assert.False(ConnectionMonitor.ValidateProcessTarget(pid, name, out var reason, currentPidOverride: 99999));
        Assert.Contains("protected", reason, StringComparison.OrdinalIgnoreCase);

        var suspend = ConnectionMonitor.SuspendProcess(pid, name, dryRun: true, currentPidOverride: 99999);
        Assert.False(suspend.Ok);

        var term = ConnectionMonitor.TerminateProcess(pid, name, dryRun: true, currentPidOverride: 99999);
        Assert.False(term.Ok);
    }

    [Fact]
    public void RefusesSelfProcessForIsolateAndTerminate()
    {
        int selfPid = Environment.ProcessId;
        Assert.False(ConnectionMonitor.ValidateProcessTarget(selfPid, "testhost", out var reason));
        Assert.Contains("own process", reason, StringComparison.OrdinalIgnoreCase);

        Assert.False(ConnectionMonitor.SuspendProcess(selfPid, "testhost", dryRun: true).Ok);
        Assert.False(ConnectionMonitor.TerminateProcess(selfPid, "testhost", dryRun: false).Ok);
    }

    [Theory]
    [InlineData("lsass")]
    [InlineData("csrss.exe")]
    [InlineData("svchost.exe")]
    [InlineData("explorer.exe")]
    [InlineData("MsMpEng.exe")]
    [InlineData("BigMac.exe")]
    public void RefusesCriticalSystemProcessNames(string procName)
    {
        Assert.False(ConnectionMonitor.ValidateProcessTarget(4242, procName, out var reason, currentPidOverride: 99999));
        Assert.Contains("protected", reason, StringComparison.OrdinalIgnoreCase);
    }

    [Fact]
    public void AllowsSuspiciousNonSystemProcessAndGuardsCrossPlatformCalls()
    {
        Assert.True(ConnectionMonitor.ValidateProcessTarget(14820, "helper_upd.exe", out var reason, currentPidOverride: 99999));
        Assert.Equal(string.Empty, reason);

        var drySuspend = ConnectionMonitor.SuspendProcess(14820, "helper_upd.exe", dryRun: true, currentPidOverride: 99999);
        Assert.True(drySuspend.Ok);
        Assert.Equal("isolate", drySuspend.Action);

        var dryResume = ConnectionMonitor.ResumeProcess(14820, "helper_upd.exe", dryRun: true, currentPidOverride: 99999);
        Assert.True(dryResume.Ok);
        Assert.Equal("resume", dryResume.Action);

        var dryTerminate = ConnectionMonitor.TerminateProcess(14820, "helper_upd.exe", dryRun: true, currentPidOverride: 99999);
        Assert.True(dryTerminate.Ok);
        Assert.Equal("terminate", dryTerminate.Action);

        if (!OperatingSystem.IsWindows())
        {
            // Non-Windows guard must return clean error without throwing DllNotFoundException
            var nonWinSuspend = ConnectionMonitor.SuspendProcess(14820, "helper_upd.exe", dryRun: false, currentPidOverride: 99999);
            Assert.False(nonWinSuspend.Ok);
            Assert.Contains("Windows", nonWinSuspend.Message, StringComparison.OrdinalIgnoreCase);

            var nonWinResume = ConnectionMonitor.ResumeProcess(14820, "helper_upd.exe", dryRun: false, currentPidOverride: 99999);
            Assert.False(nonWinResume.Ok);
            Assert.Contains("Windows", nonWinResume.Message, StringComparison.OrdinalIgnoreCase);
        }
    }

    [Fact]
    public void ValidatesBlockableRemoteAddresses()
    {
        Assert.False(ConnectionMonitor.IsBlockableRemoteAddress("*"));
        Assert.False(ConnectionMonitor.IsBlockableRemoteAddress("0.0.0.0"));
        Assert.False(ConnectionMonitor.IsBlockableRemoteAddress("127.0.0.1"));
        Assert.False(ConnectionMonitor.IsBlockableRemoteAddress("::1"));
        Assert.True(ConnectionMonitor.IsBlockableRemoteAddress("185.220.101.42"));
    }
}

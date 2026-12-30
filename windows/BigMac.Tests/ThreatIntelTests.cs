using BigMac.Core.Audit;
using BigMac.Core.Models;
using Xunit;

namespace BigMac.Tests;

public sealed class ThreatIntelTests
{
    [Fact]
    public void EnrichesWindowsPersistencePowerShellAndArtexWithMitreAttack()
    {
        var items = new[]
        {
            new AuditItem("1", AuditKind.Persistence, "EvilRun", "HKCU Run", RiskLevel.Low, true, null,
                [], [@"command: C:\Users\Alex\AppData\Local\Temp\dropper.exe"]),
            new AuditItem("2", AuditKind.Process, "powershell.exe", "Hidden script", RiskLevel.Low, true, null,
                [], ["powershell.exe -WindowStyle Hidden -EncodedCommand SQBFAFgA"]),
            new AuditItem("3", AuditKind.Interception, "Superfish Inc", "Root CA", RiskLevel.Low, true, null,
                [], ["Trusted root: CN=Superfish, Inc."]),
            new AuditItem("4", AuditKind.AgentDefense, "MCP shell", "Cursor", RiskLevel.Low, true, null,
                ["MCP server invokes a raw shell interpreter"], ["command: cmd.exe"])
        };

        var enriched = ThreatIntel.Enrich(items);

        Assert.All(enriched, item =>
        {
            Assert.Equal(RiskLevel.High, item.Severity);
            Assert.False(item.Routine);
            Assert.Contains(item.Signals, s => s.Contains("ATT&CK T"));
        });
    }
}

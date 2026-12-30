using BigMac.Core.AdBlock;
using BigMac.Core.Models;
using BigMac.Core.Network;
using Xunit;

namespace BigMac.Tests;

public sealed class HostsAndTrafficFilterInvariantTests
{
    [Fact]
    public void InvertedEndBeforeBeginMarkersNeverCorruptUserLines()
    {
        var corrupted = string.Join("\n", [
            "127.0.0.1 localhost",
            HostsBlocker.EndMarker,
            "10.0.0.5 corp.internal",
            HostsBlocker.BeginMarker,
            "0.0.0.0 ad1.example.com",
            "0.0.0.0 ad2.example.com",
            HostsBlocker.EndMarker,
            "10.0.0.6 db.internal"
        ]) + "\n";

        var cleaned = HostsBlocker.RemoveMarkedBlock(corrupted);
        Assert.Contains("127.0.0.1 localhost", cleaned);
        Assert.Contains("10.0.0.5 corp.internal", cleaned);
        Assert.Contains("10.0.0.6 db.internal", cleaned);
        Assert.DoesNotContain("ad1.example.com", cleaned);
        Assert.DoesNotContain(HostsBlocker.BeginMarker, cleaned);
        Assert.DoesNotContain(HostsBlocker.EndMarker, cleaned);
    }

    [Fact]
    public void EmptyDomainSetProducesEmptyBlockNotEmptyFence()
    {
        var block = HostsBlocker.BuildBlock(["ads.example.com", "sub.ads.example.com"], ["example.com"]);
        Assert.Equal(string.Empty, block);
    }

    [Theory]
    [InlineData("localhost")]
    [InlineData("bad domain.com")]
    [InlineData("evil.com\n1.2.3.4 bank.com")]
    [InlineData("#comment.com")]
    [InlineData("-leading.com")]
    public void RejectsInvalidOrInjectedDomains(string raw)
    {
        Assert.False(HostsBlocker.IsValidDomain(raw, out _));
    }

    [Fact]
    public void StateMachineApplyAndRemovePreservesUserContentAcross250Steps()
    {
        var rng = new Random(42);
        const string userLines = "127.0.0.1 localhost\r\n::1 localhost\r\n192.168.1.10 nas.local\r\n";
        string hosts = userLines;
        string[] universe = ["ads.alpha.com", "track.beta.io", "cdn.gamma.net", "pixel.delta.org"];

        for (int step = 0; step < 250; step++)
        {
            int op = rng.Next(4);
            if (op == 0)
            {
                var allow = rng.Next(2) == 0 ? new[] { "beta.io" } : Array.Empty<string>();
                var block = HostsBlocker.BuildBlock(universe, allow);
                hosts = HostsBlocker.ApplyBlock(hosts, block);
            }
            else if (op == 1)
            {
                hosts = HostsBlocker.RemoveMarkedBlock(hosts);
            }
            else if (op == 2)
            {
                var rules = new[] { new TrafficRule("r1", TrafficRuleKind.Domain, "bad.c2.example", "Hosts", "test", DateTimeOffset.UtcNow) };
                hosts = TrafficFilter.ApplyDomainRulesToHosts(hosts, rules);
            }
            else
            {
                hosts = TrafficFilter.RemoveDomainRulesFromHosts(hosts);
            }

            Assert.Contains("127.0.0.1 localhost", hosts);
            Assert.Contains("192.168.1.10 nas.local", hosts);
        }

        // Clearing both fences restores exact user lines
        var final = TrafficFilter.RemoveDomainRulesFromHosts(HostsBlocker.RemoveMarkedBlock(hosts));
        Assert.DoesNotContain("BigMac", final);
        Assert.Contains("192.168.1.10 nas.local", final);
    }

    [Fact]
    public void TrafficFilterValidatesIpsCidrsAndGeneratesCleanFirewallScript()
    {
        Assert.True(TrafficFilter.TryValidateRuleTarget(TrafficRuleKind.IpOrCidr, "185.220.101.42", out var ip, out _));
        Assert.Equal("185.220.101.42", ip);

        Assert.True(TrafficFilter.TryValidateRuleTarget(TrafficRuleKind.IpOrCidr, "185.220.101.0/24", out var cidr, out _));
        Assert.Equal("185.220.101.0/24", cidr);

        Assert.False(TrafficFilter.TryValidateRuleTarget(TrafficRuleKind.IpOrCidr, "127.0.0.1", out _, out _));
        Assert.False(TrafficFilter.TryValidateRuleTarget(TrafficRuleKind.IpOrCidr, "10.0.0.1/99", out _, out _));

        var rules = new[]
        {
            new TrafficRule("1", TrafficRuleKind.IpOrCidr, "185.220.101.42", "In+Out", "c2", DateTimeOffset.UtcNow)
        };
        var script = TrafficFilter.BuildFirewallApplyScript(rules);
        Assert.Contains("BigMac_Block_*", script);
        Assert.Contains("Remove-NetFirewallRule", script);
        Assert.Contains("-RemoteAddress '185.220.101.42'", script);
    }
}

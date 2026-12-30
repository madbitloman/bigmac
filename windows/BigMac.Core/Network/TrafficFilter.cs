using System.Net;
using System.Net.Sockets;
using System.Text;
using BigMac.Core.AdBlock;
using BigMac.Core.Models;
using BigMac.Core.Security;

namespace BigMac.Core.Network;

/// <summary>
/// Manages BigMac's Windows traffic filter rules:
/// - Domain rules: marker-fenced section in Windows hosts file (`# BEGIN BigMac TrafficFilter`).
/// - IP / CIDR rules: Windows Defender Firewall rules prefixed with `BigMac_Block_` via netsh advfirewall.
/// Every mutation validates inputs strictly and supports atomic Revert All.
/// </summary>
public static class TrafficFilter
{
    public const string BeginMarker = "# BEGIN BigMac TrafficFilter";
    public const string EndMarker = "# END BigMac TrafficFilter";
    public const string FirewallRulePrefix = "BigMac_Block_";

    public static bool TryValidateRuleTarget(TrafficRuleKind kind, string rawTarget, out string normalized, out string error)
    {
        normalized = string.Empty;
        error = string.Empty;
        var trimmed = rawTarget?.Trim() ?? string.Empty;
        if (string.IsNullOrEmpty(trimmed))
        {
            error = "Target cannot be empty.";
            return false;
        }

        if (kind == TrafficRuleKind.Domain)
        {
            if (!HostsBlocker.IsValidDomain(trimmed, out normalized))
            {
                error = "Enter a valid domain name (e.g. tracker.example.com).";
                return false;
            }
            return true;
        }

        // IP or CIDR validation
        var parts = trimmed.Split('/');
        if (parts.Length > 2 || !IPAddress.TryParse(parts[0], out var ip))
        {
            error = "Enter a valid IPv4/IPv6 address or CIDR range.";
            return false;
        }

        if (IPAddress.IsLoopback(ip))
        {
            error = "Loopback addresses cannot be blocked.";
            return false;
        }

        if (parts.Length == 2)
        {
            int maxPrefix = ip.AddressFamily == AddressFamily.InterNetwork ? 32 : 128;
            if (!int.TryParse(parts[1], out int prefix) || prefix < 0 || prefix > maxPrefix)
            {
                error = $"CIDR prefix must be between 0 and {maxPrefix}.";
                return false;
            }
            normalized = $"{ip}/{prefix}";
            return true;
        }

        normalized = ip.ToString();
        return true;
    }

    public static string BuildHostsBlock(IEnumerable<TrafficRule> rules)
    {
        var domains = new List<string>();
        var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);

        foreach (var r in rules.Where(r => r.Kind == TrafficRuleKind.Domain))
        {
            if (HostsBlocker.IsValidDomain(r.Target, out var norm) && seen.Add(norm))
                domains.Add(norm);
        }

        if (domains.Count == 0)
            return string.Empty;

        var sb = new StringBuilder();
        sb.AppendLine(BeginMarker);
        foreach (var d in domains)
            sb.Append("0.0.0.0 ").AppendLine(d);
        sb.Append(EndMarker);
        return sb.ToString();
    }

    public static string ApplyDomainRulesToHosts(string existingHosts, IEnumerable<TrafficRule> rules)
    {
        var block = BuildHostsBlock(rules);
        return HostsBlocker.ApplyBlock(existingHosts, block, BeginMarker, EndMarker);
    }

    public static string RemoveDomainRulesFromHosts(string existingHosts) =>
        HostsBlocker.RemoveMarkedBlock(existingHosts, BeginMarker, EndMarker);

    public static string BuildFirewallApplyScript(IEnumerable<TrafficRule> rules)
    {
        var sb = new StringBuilder();
        sb.AppendLine("$ErrorActionPreference = 'Stop'");
        // Remove all prior BigMac rules cleanly first
        sb.AppendLine($"Get-NetFirewallRule -DisplayName '{FirewallRulePrefix}*' -ErrorAction SilentlyContinue | Remove-NetFirewallRule");

        int i = 0;
        foreach (var r in rules.Where(r => r.Kind == TrafficRuleKind.IpOrCidr))
        {
            if (!TryValidateRuleTarget(TrafficRuleKind.IpOrCidr, r.Target, out var normalized, out _))
                continue;

            var nameOut = $"{FirewallRulePrefix}Out_{++i}";
            var nameIn = $"{FirewallRulePrefix}In_{i}";
            sb.AppendLine($"New-NetFirewallRule -DisplayName '{nameOut}' -Direction Outbound -Action Block -RemoteAddress '{normalized}' -Profile Any | Out-Null");
            sb.AppendLine($"New-NetFirewallRule -DisplayName '{nameIn}' -Direction Inbound -Action Block -RemoteAddress '{normalized}' -Profile Any | Out-Null");
        }

        return sb.ToString();
    }

    public static async Task<(bool Ok, string Message)> SyncRulesElevatedAsync(
        IReadOnlyList<TrafficRule> rules,
        string? hostsPath = null,
        CancellationToken ct = default)
    {
        if (!OperatingSystem.IsWindows())
            return (false, "Applying Windows Firewall & hosts traffic rules requires Windows.");

        var targetHosts = hostsPath ?? HostsBlocker.DefaultHostsPath;
        var currentHosts = File.Exists(targetHosts) ? await File.ReadAllTextAsync(targetHosts, ct) : string.Empty;
        var desiredHosts = ApplyDomainRulesToHosts(currentHosts, rules);

        var hostsRes = await HostsBlocker.WriteHostsElevatedAsync(desiredHosts, targetHosts, ct);
        if (!hostsRes.Ok) return hostsRes;

        var fwScript = BuildFirewallApplyScript(rules);
        return await ElevationHelper.RunElevatedPowerShellAsync(fwScript, ct);
    }

    public static Task<(bool Ok, string Message)> RevertAllElevatedAsync(
        string? hostsPath = null,
        CancellationToken ct = default) =>
        SyncRulesElevatedAsync([], hostsPath, ct);
}

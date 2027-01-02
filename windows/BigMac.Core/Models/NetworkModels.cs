namespace BigMac.Core.Models;

public sealed record ConnectionEntry(
    string Id,
    string Protocol,
    int Pid,
    string ProcessName,
    string? ExecutablePath,
    string LocalAddress,
    int LocalPort,
    string RemoteAddress,
    int RemotePort,
    string State,
    string Signer,
    RiskLevel Risk,
    IReadOnlyList<string> Signals,
    bool IsSuspended = false);

public sealed record ProcessActionOutcome(
    bool Ok,
    int Pid,
    string Action,
    string Message);

public enum TrafficRuleKind
{
    Domain,
    IpOrCidr
}

public sealed record TrafficRule(
    string Id,
    TrafficRuleKind Kind,
    string Target,
    string Direction,
    string Note,
    DateTimeOffset CreatedAt);

public sealed record HostsBlockStatus(
    bool Enabled,
    int BlockedDomainCount,
    string HostsFilePath,
    int AllowlistCount,
    bool BlocklistBundled);

public sealed record BrowserInstallInfo(
    string Id,
    string Name,
    string Family,
    bool Installed,
    string ExtensionsPageUrl,
    string ProfilePath,
    string InstallSteps);

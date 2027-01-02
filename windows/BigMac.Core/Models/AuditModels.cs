namespace BigMac.Core.Models;

public enum RiskLevel
{
    None = 0,
    Low = 1,
    Medium = 2,
    High = 3
}

public enum AuditKind
{
    Persistence,
    Process,
    Interception,
    RemoteAccess,
    Browser,
    AgentDefense,
    Network,
    Posture
}

public sealed record AuditItem(
    string Id,
    AuditKind Kind,
    string Title,
    string Subtitle,
    RiskLevel Severity,
    bool Routine,
    string? Path,
    IReadOnlyList<string> Signals,
    IReadOnlyList<string> Evidence,
    string? RemediationHint = null,
    string? AiSummary = null,
    int? ProcessId = null,
    bool IsProcessSuspended = false,
    string? ExtensionBrowser = null,
    string? ExtensionId = null,
    string? ExtensionRemovePath = null,
    bool ExtensionRemovable = false)
{
    public AuditItem WithEnrichment(RiskLevel severity, bool routine, IReadOnlyList<string> signals) =>
        this with { Severity = severity, Routine = routine, Signals = signals };
}

public sealed record ExtensionRemoveOutcome(
    bool Ok,
    int RemovedCount,
    long ReclaimedBytes,
    string Message,
    IReadOnlyList<string> Failures);

public sealed record PostureCheck(
    string Name,
    string StatusText,
    bool Healthy,
    string Detail);

public sealed record AuditReport(
    DateTimeOffset Timestamp,
    IReadOnlyList<PostureCheck> Posture,
    IReadOnlyList<AuditItem> Items)
{
    public int HighCount => Items.Count(i => i.Severity == RiskLevel.High);
    public int MediumCount => Items.Count(i => i.Severity == RiskLevel.Medium);
    public int LowCount => Items.Count(i => i.Severity == RiskLevel.Low);
    public int FlaggedCount => Items.Count(i => !i.Routine && i.Severity >= RiskLevel.Low);
}

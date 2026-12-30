namespace BigMac.Core.Models;

public sealed record SystemMetrics(
    string HostName,
    string OsVersion,
    double CpuPercent,
    long MemoryUsedBytes,
    long MemoryTotalBytes,
    long DiskFreeBytes,
    long DiskTotalBytes,
    string SystemDriveLabel)
{
    public double MemoryPercent => MemoryTotalBytes > 0 ? Math.Clamp((double)MemoryUsedBytes / MemoryTotalBytes * 100.0, 0, 100) : 0;
    public double DiskUsedPercent => DiskTotalBytes > 0 ? Math.Clamp((double)(DiskTotalBytes - DiskFreeBytes) / DiskTotalBytes * 100.0, 0, 100) : 0;
}

public sealed class AppSettings
{
    public string ThemeMode { get; set; } = "System"; // System, Dark, Light
    public bool AdBlockEnabled { get; set; } = true;
    public bool BlockAds { get; set; } = true;
    public bool BlockTrackers { get; set; } = true;
    public bool BlockPopups { get; set; } = true;
    public bool StrictPopups { get; set; } = false;
    public bool BlockCookies { get; set; } = true;
    public bool BlockSocial { get; set; } = false;
    public bool SkipYouTubeAds { get; set; } = true;
    public List<string> AllowedDomains { get; set; } = [];
    public List<TrafficRule> TrafficRules { get; set; } = [];

    // Optional AI triage (strictly off by default)
    public bool AiTriageEnabled { get; set; } = false;
    public string AiProvider { get; set; } = "Anthropic"; // Anthropic, OpenAICompatible
    public string AiBaseUrl { get; set; } = "https://api.openai.com/v1";
    public string AiModel { get; set; } = "claude-haiku-4-5-20251001";
    public bool ReducedMotion { get; set; } = false;
}

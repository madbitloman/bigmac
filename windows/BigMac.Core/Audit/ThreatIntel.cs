using System.Text.RegularExpressions;
using BigMac.Core.Models;

namespace BigMac.Core.Audit;

/// <summary>
/// Built-in Windows + cross-platform behavioural threat intelligence mapped to MITRE ATT&CK.
/// Enriches every AuditItem after collection: matches add a `known technique:` signal,
/// raise severity to the rule's floor, and clear `Routine`.
/// </summary>
public static class ThreatIntel
{
    public sealed record Rule(
        string Name,
        string Technique,
        RiskLevel Floor,
        IReadOnlySet<AuditKind> Kinds,
        Func<AuditItem, string, bool> Matches);

    private static Func<AuditItem, string, bool> Re(string pattern)
    {
        var rx = new Regex(pattern, RegexOptions.IgnoreCase | RegexOptions.CultureInvariant | RegexOptions.Compiled);
        return (_, text) => rx.IsMatch(text);
    }

    public static readonly IReadOnlyList<Rule> Rules =
    [
        new("Registry Run/RunOnce or startup item executes from Temp, Downloads, or Public folder",
            "T1547.001", RiskLevel.High, new HashSet<AuditKind> { AuditKind.Persistence },
            Re(@"(command|path):\s*""?[A-Za-z]:\\(Users\\[^\\]+\\AppData\\Local\\Temp|Users\\Public|Users\\[^\\]+\\Downloads|Windows\\Temp|ProgramData\\[^\\]+\\tmp)\\")),

        new("Scheduled task invokes a script engine or LOLBin (PowerShell/mshta/wscript/rundll32)",
            "T1053.005", RiskLevel.High, new HashSet<AuditKind> { AuditKind.Persistence },
            Re(@"scheduled task[\s\S]*(powershell|pwsh|mshta|wscript|cscript|rundll32|regsvr32|certutil)")),

        new("Windows service binary runs from a user-writable or temporary directory",
            "T1543.003", RiskLevel.High, new HashSet<AuditKind> { AuditKind.Persistence },
            Re(@"service binary:.*(\\Users\\|\\Temp\\|\\ProgramData\\[^\\]+\.exe)")),

        new("Encoded or hidden PowerShell payload execution",
            "T1059.001", RiskLevel.High, new HashSet<AuditKind> { AuditKind.Persistence, AuditKind.Process },
            Re(@"(powershell|pwsh)(\.exe)?[\s\S]*(-enc\b|-encodedcommand\b|-windowstyle\s+hidden|-w\s+hidden|frombase64string|iex\s*\()")),

        new("Signed Binary Proxy Execution (LOLBin download or script execution)",
            "T1218", RiskLevel.High, new HashSet<AuditKind> { AuditKind.Persistence, AuditKind.Process },
            Re(@"(mshta(\.exe)?\s+https?:|certutil(\.exe)?\s+.*-urlcache|regsvr32(\.exe)?\s+.*scrobj|rundll32(\.exe)?\s+javascript:)")),

        new("Download-and-execute cradle via curl, Invoke-WebRequest, or bitsadmin",
            "T1105", RiskLevel.High, new HashSet<AuditKind> { AuditKind.Persistence, AuditKind.Process },
            Re(@"(invoke-webrequest|iwr|downloadstring|bitsadmin\s+/transfer|curl\.exe.*\|\s*(cmd|powershell))")),

        new("Credential dumping or LSASS memory access attempt",
            "T1003.001", RiskLevel.High, new HashSet<AuditKind> { AuditKind.Process, AuditKind.Persistence },
            Re(@"(comsvcs\.dll.*minidump|sekurlsa|mimikatz|procdump.*lsass|reg\s+save\s+hklm\\sam)")),

        new("Trusted root certificate from known HTTPS-intercepting adware (Superfish, Komodia, PrivDog, eDellRoot, Wajam)",
            "T1553.004", RiskLevel.High, new HashSet<AuditKind> { AuditKind.Interception },
            Re(@"Trusted root:.*(superfish|komodia|privdog|edellroot|wajam)")),

        new("Windows system proxy or PAC URL pointing to localhost (traffic interception)",
            "T1557", RiskLevel.Medium, new HashSet<AuditKind> { AuditKind.Interception },
            Re(@"(ProxyServer|AutoConfigURL)\s*:\s*\S*(127\.0\.0\.1|localhost)")),

        new("Unattended remote control software or exposed RDP service",
            "T1219", RiskLevel.Medium, new HashSet<AuditKind> { AuditKind.RemoteAccess },
            Re(@"(running now:|starts automatically|RDP enabled on port 3389)")),

        new("SSH config executes a local command on connect (ProxyCommand/LocalCommand)",
            "T1546", RiskLevel.Medium, new HashSet<AuditKind> { AuditKind.Persistence },
            Re(@"(?m)^\s*(proxycommand|localcommand)\s+")),

        new("Unsigned binary listening on all network interfaces",
            "T1571", RiskLevel.Medium, new HashSet<AuditKind> { AuditKind.Network },
            (item, _) => item.Signals.Any(s => s.Contains("listening on all network interfaces", StringComparison.OrdinalIgnoreCase))
                         && item.Signals.Any(s => s.Contains("unsigned", StringComparison.OrdinalIgnoreCase))),

        new("Browser extension that can read and rewrite every page (ad injection, session theft)",
            "T1176", RiskLevel.Medium, new HashSet<AuditKind> { AuditKind.Browser },
            Re(@"all websites[\s\S]*powerful permissions:.*(webRequest|declarativeNetRequest|debugger|proxy|cookies)")),

        new("Browser extension with session-cookie hijacking capability",
            "T1539", RiskLevel.High, new HashSet<AuditKind> { AuditKind.Browser },
            Re(@"session hijacking capability|reads all browser cookies via extension API")),

        new("Browser extension with DevTools debugger, proxy control, policy force-install, or obfuscated eval",
            "T1176", RiskLevel.High, new HashSet<AuditKind> { AuditKind.Browser },
            Re(@"attaches browser DevTools debugger|modifies browser proxy routing|force-installs extensions|decodes and dynamically executes obfuscated JavaScript")),

        new("Browser Native Messaging host bridging directly to an interpreter or untrusted binary",
            "T1059", RiskLevel.High, new HashSet<AuditKind> { AuditKind.Browser },
            Re(@"native messaging host directly invokes an interpreter|system-wide native messaging host runs a user-writable target")),

        // ARTEX Agent Defense rules (full parity with macOS v0.3.3)
        new("Browser launched with remote debugging (CDP) or disabled web security (session hijack vector)",
            "T1185", RiskLevel.High, new HashSet<AuditKind> { AuditKind.AgentDefense },
            Re(@"DevTools Protocol \(CDP\)|Same-Origin Policy is disabled|force-loaded an unpacked extension")),

        new("Static plaintext credentials or overly broad key permissions on disk (access debt for automated agents)",
            "T1552.001", RiskLevel.Medium, new HashSet<AuditKind> { AuditKind.AgentDefense },
            Re(@"static AWS access keys|plaintext credentials on disk|npm _authToken stored in plaintext|base64-encoded registry passwords")),

        new("Untrusted or shell-injecting AI/MCP server tool configuration",
            "T1195", RiskLevel.High, new HashSet<AuditKind> { AuditKind.AgentDefense },
            Re(@"MCP server (executes a binary from a temporary|invokes a raw shell)|remote MCP server (uses unencrypted HTTP|connects to a raw public IP)")),

        new("Active autonomous offensive, red-team, or reverse-tunnel tooling",
            "T1572", RiskLevel.High, new HashSet<AuditKind> { AuditKind.AgentDefense },
            Re(@"running (autonomous|C2|Metasploit|automated vulnerability|high-speed network|TCP/UDP reverse|Fast Reverse Proxy|internet reverse|network attack)")),

        new("AI agent launched with permission bypass or unrestricted shell execution flags",
            "T1059", RiskLevel.Medium, new HashSet<AuditKind> { AuditKind.AgentDefense },
            Re(@"--dangerously-skip-permissions|bypassPermissions|--yolo|--allow-all")),

        new("Prompt-injection or hidden Unicode control characters in repository agent instructions",
            "T1027", RiskLevel.High, new HashSet<AuditKind> { AuditKind.AgentDefense },
            Re(@"hidden Unicode (bidi|zero-width)|prompt-injection pattern detected"))
    ];

    public static string Label(Rule rule) => $"known technique: {rule.Name} (ATT&CK {rule.Technique})";

    public static IReadOnlyList<AuditItem> Enrich(IEnumerable<AuditItem> items)
    {
        var enriched = new List<AuditItem>();
        foreach (var item in items)
        {
            var signals = item.Signals.ToList();
            var severity = item.Severity;
            var routine = item.Routine;
            var text = string.Join("\n",
                new[] { item.Title, item.Subtitle, item.Path ?? "" }
                    .Concat(item.Evidence)
                    .Concat(item.Signals));

            foreach (var rule in Rules)
            {
                if (!rule.Kinds.Contains(item.Kind)) continue;
                if (!rule.Matches(item, text)) continue;

                var sig = Label(rule);
                if (!signals.Contains(sig))
                    signals.Add(sig);
                if (rule.Floor > severity)
                    severity = rule.Floor;
                routine = false;
            }

            enriched.Add(item.WithEnrichment(severity, routine, signals));
        }

        return enriched
            .OrderByDescending(i => i.Severity)
            .ThenBy(i => i.Routine)
            .ThenBy(i => i.Kind)
            .ThenBy(i => i.Title, StringComparer.OrdinalIgnoreCase)
            .ToList();
    }
}

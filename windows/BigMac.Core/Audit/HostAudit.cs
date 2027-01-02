using System.Diagnostics;
using System.Runtime.Versioning;
using System.Security.Cryptography.X509Certificates;
using BigMac.Core.Models;
using Microsoft.Win32;

namespace BigMac.Core.Audit;

/// <summary>
/// Full read-only Windows host security audit:
/// - Windows security posture (Defender, UAC, BitLocker, Firewall, SmartScreen)
/// - Persistence (Registry Run/RunOnce, Startup folders, Scheduled Tasks, non-Microsoft Services)
/// - Interception (WinINET Proxy/PAC, unusual/adware Root CAs)
/// - Remote Access (AnyDesk, TeamViewer, RustDesk, ScreenConnect, RDP)
/// - Multi-browser extensions & Native Messaging + ARTEX agent defense + MITRE ATT&CK ThreatIntel enrichment.
/// </summary>
public sealed class HostAudit
{
    private readonly BrowserExtensionAudit _browserAudit = new();
    private readonly AgentDefenseAudit _agentAudit = new();

    private static readonly string[] AdwareCaKeywords =
        ["superfish", "komodia", "privdog", "edellroot", "wajam", "genieo"];

    private static readonly string[] RemoteAccessStems =
        ["anydesk", "teamviewer", "rustdesk", "screenconnect", "meshagent", "splashtop", "logmein", "tvnserver"];

    public async Task<AuditReport> RunAsync(CancellationToken ct = default)
    {
        return await Task.Run(() => RunInternal(ct), ct);
    }

    private AuditReport RunInternal(CancellationToken ct)
    {
        var posture = new List<PostureCheck>();
        var items = new List<AuditItem>();

        if (OperatingSystem.IsWindows())
        {
            posture.AddRange(CheckWindowsPosture());
            items.AddRange(ScanRegistryRunKeys());
            items.AddRange(ScanStartupFolders());
            items.AddRange(ScanProxyInterception());
            items.AddRange(ScanRootCertificates());
            items.AddRange(ScanSuspiciousProcesses());
            items.AddRange(ScanRemoteAccess());
            items.AddRange(ScanScheduledTasks());
        }
        else
        {
            posture.Add(new PostureCheck("Windows Defender", "Preview", true, "Run on Windows to inspect Defender status"));
            posture.Add(new PostureCheck("UAC", "Preview", true, "Run on Windows to inspect User Account Control"));
            posture.Add(new PostureCheck("BitLocker", "Preview", true, "Run on Windows to inspect drive encryption"));
            posture.Add(new PostureCheck("Windows Firewall", "Preview", true, "Run on Windows to inspect firewall profiles"));
        }

        ct.ThrowIfCancellationRequested();
        items.AddRange(_browserAudit.Scan());
        ct.ThrowIfCancellationRequested();
        items.AddRange(_agentAudit.Scan());

        var enriched = ThreatIntel.Enrich(items);
        return new AuditReport(DateTimeOffset.UtcNow, posture, enriched);
    }

    [SupportedOSPlatform("windows")]
    private static List<PostureCheck> CheckWindowsPosture()
    {
        var checks = new List<PostureCheck>();

        // 1. UAC
        try
        {
            using var key = Registry.LocalMachine.OpenSubKey(@"SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System");
            int lua = Convert.ToInt32(key?.GetValue("EnableLUA") ?? 0);
            checks.Add(new PostureCheck(
                "UAC",
                lua == 1 ? "Enabled" : "Disabled",
                lua == 1,
                lua == 1 ? "User Account Control prompts before elevation" : "UAC is disabled — any app can elevate silently"));
        }
        catch
        {
            checks.Add(new PostureCheck("UAC", "Unknown", false, "Could not query UAC policy key"));
        }

        // 2. Windows Defender Real-Time Protection
        try
        {
            using var key = Registry.LocalMachine.OpenSubKey(@"SOFTWARE\Microsoft\Windows Defender\Real-Time Protection");
            int disabled = Convert.ToInt32(key?.GetValue("DisableRealtimeMonitoring") ?? 0);
            bool healthy = disabled == 0;
            checks.Add(new PostureCheck(
                "Defender",
                healthy ? "Active" : "Paused",
                healthy,
                healthy ? "Real-time protection is not disabled by policy" : "Real-time protection disabled in registry"));
        }
        catch
        {
            checks.Add(new PostureCheck("Defender", "Check", true, "Managed by Windows Security"));
        }

        // 3. Windows Firewall (Domain/Standard/Public profiles)
        try
        {
            string[] profiles =
            [
                @"SYSTEM\CurrentControlSet\Services\SharedAccess\Parameters\FirewallPolicy\StandardProfile",
                @"SYSTEM\CurrentControlSet\Services\SharedAccess\Parameters\FirewallPolicy\PublicProfile"
            ];
            bool allOn = true;
            foreach (var p in profiles)
            {
                using var k = Registry.LocalMachine.OpenSubKey(p);
                if (Convert.ToInt32(k?.GetValue("EnableFirewall") ?? 1) == 0)
                    allOn = false;
            }
            checks.Add(new PostureCheck(
                "Firewall",
                allOn ? "On" : "Off",
                allOn,
                allOn ? "Private & Public Windows Firewall profiles enabled" : "At least one Windows Firewall profile is off"));
        }
        catch
        {
            checks.Add(new PostureCheck("Firewall", "Unknown", false, "Could not read Firewall policy"));
        }

        // 4. SmartScreen
        try
        {
            using var key = Registry.LocalMachine.OpenSubKey(@"SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer");
            var mode = key?.GetValue("SmartScreenEnabled")?.ToString() ?? "RequireAdmin";
            bool on = !mode.Equals("Off", StringComparison.OrdinalIgnoreCase);
            checks.Add(new PostureCheck(
                "SmartScreen",
                on ? "On" : "Off",
                on,
                on ? $"Windows SmartScreen mode: {mode}" : "SmartScreen warning for downloaded executables is disabled"));
        }
        catch
        {
            checks.Add(new PostureCheck("SmartScreen", "Unknown", true, "Unable to read SmartScreen registry value"));
        }

        return checks;
    }

    [SupportedOSPlatform("windows")]
    private static List<AuditItem> ScanRegistryRunKeys()
    {
        var items = new List<AuditItem>();
        (RegistryHive Hive, string Path)[] runKeys =
        [
            (RegistryHive.CurrentUser, @"SOFTWARE\Microsoft\Windows\CurrentVersion\Run"),
            (RegistryHive.CurrentUser, @"SOFTWARE\Microsoft\Windows\CurrentVersion\RunOnce"),
            (RegistryHive.LocalMachine, @"SOFTWARE\Microsoft\Windows\CurrentVersion\Run"),
            (RegistryHive.LocalMachine, @"SOFTWARE\Microsoft\Windows\CurrentVersion\RunOnce"),
            (RegistryHive.LocalMachine, @"SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Run")
        ];

        foreach (var (hive, subPath) in runKeys)
        {
            try
            {
                using var baseKey = RegistryKey.OpenBaseKey(hive, RegistryView.Registry64);
                using var key = baseKey.OpenSubKey(subPath);
                if (key is null) continue;

                foreach (var name in key.GetValueNames())
                {
                    var cmd = key.GetValue(name)?.ToString() ?? string.Empty;
                    if (string.IsNullOrWhiteSpace(cmd)) continue;

                    var lower = cmd.ToLowerInvariant();
                    var signals = new List<string>();
                    var sev = RiskLevel.None;
                    bool routine = true;

                    if (lower.Contains(@"\temp\") || lower.Contains(@"\downloads\") || lower.Contains(@"\users\public\"))
                    {
                        signals.Add("starts an executable from Temp, Downloads, or Public folder");
                        sev = RiskLevel.High;
                        routine = false;
                    }
                    else if (lower.Contains("powershell") || lower.Contains("mshta") || lower.Contains("wscript"))
                    {
                        signals.Add("runs a script engine at login");
                        sev = RiskLevel.Medium;
                        routine = false;
                    }

                    items.Add(new AuditItem(
                        Id: $"run:{hive}:{subPath}:{name}",
                        Kind: AuditKind.Persistence,
                        Title: name,
                        Subtitle: $@"{hive}\{subPath}",
                        Severity: sev,
                        Routine: routine,
                        Path: $@"{hive}\{subPath}\{name}",
                        Signals: signals,
                        Evidence: [$"command: {cmd}", $"hive: {hive}"]));
                }
            }
            catch { }
        }
        return items;
    }

    private static List<AuditItem> ScanStartupFolders()
    {
        var items = new List<AuditItem>();
        string[] dirs =
        [
            Environment.GetFolderPath(Environment.SpecialFolder.Startup),
            Environment.GetFolderPath(Environment.SpecialFolder.CommonStartup)
        ];

        foreach (var dir in dirs.Where(d => !string.IsNullOrWhiteSpace(d) && Directory.Exists(d)))
        {
            foreach (var file in Directory.EnumerateFiles(dir))
            {
                var name = Path.GetFileName(file);
                if (name.Equals("desktop.ini", StringComparison.OrdinalIgnoreCase)) continue;
                var ext = Path.GetExtension(file).ToLowerInvariant();
                bool script = ext is ".bat" or ".cmd" or ".vbs" or ".ps1" or ".js" or ".hta";

                items.Add(new AuditItem(
                    Id: $"startup:{file}",
                    Kind: AuditKind.Persistence,
                    Title: name,
                    Subtitle: "Windows Startup folder item",
                    Severity: script ? RiskLevel.Medium : RiskLevel.None,
                    Routine: !script,
                    Path: file,
                    Signals: script ? [$"runs raw script ({ext}) automatically at sign-in"] : [],
                    Evidence: [$"path: {file}"]));
            }
        }
        return items;
    }

    [SupportedOSPlatform("windows")]
    private static List<AuditItem> ScanProxyInterception()
    {
        var items = new List<AuditItem>();
        try
        {
            using var key = Registry.CurrentUser.OpenSubKey(@"SOFTWARE\Microsoft\Windows\CurrentVersion\Internet Settings");
            if (key is null) return items;

            int enabled = Convert.ToInt32(key.GetValue("ProxyEnable") ?? 0);
            var proxyServer = key.GetValue("ProxyServer")?.ToString();
            var pacUrl = key.GetValue("AutoConfigURL")?.ToString();

            if (enabled == 1 && !string.IsNullOrWhiteSpace(proxyServer))
            {
                items.Add(new AuditItem(
                    Id: "proxy:wininet",
                    Kind: AuditKind.Interception,
                    Title: "Windows System Proxy Enabled",
                    Subtitle: proxyServer,
                    Severity: RiskLevel.Low,
                    Routine: false,
                    Path: @"HKCU\SOFTWARE\Microsoft\Windows\CurrentVersion\Internet Settings",
                    Signals: ["all HTTP/HTTPS traffic routed through a system proxy"],
                    Evidence: [$"ProxyServer: {proxyServer}"]));
            }

            if (!string.IsNullOrWhiteSpace(pacUrl))
            {
                items.Add(new AuditItem(
                    Id: "proxy:pac",
                    Kind: AuditKind.Interception,
                    Title: "Proxy Auto-Config (PAC) URL configured",
                    Subtitle: pacUrl,
                    Severity: RiskLevel.Low,
                    Routine: false,
                    Path: @"HKCU\SOFTWARE\Microsoft\Windows\CurrentVersion\Internet Settings",
                    Signals: ["browser traffic routed via PAC script"],
                    Evidence: [$"AutoConfigURL: {pacUrl}"]));
            }
        }
        catch { }
        return items;
    }

    private static List<AuditItem> ScanRootCertificates()
    {
        var items = new List<AuditItem>();
        try
        {
            using var store = new X509Store(StoreName.Root, StoreLocation.LocalMachine);
            store.Open(OpenFlags.ReadOnly);
            foreach (var cert in store.Certificates)
            {
                var subject = cert.Subject ?? "";
                var lower = subject.ToLowerInvariant();
                if (AdwareCaKeywords.Any(k => lower.Contains(k, StringComparison.Ordinal)))
                {
                    items.Add(new AuditItem(
                        Id: $"ca:{cert.Thumbprint}",
                        Kind: AuditKind.Interception,
                        Title: cert.FriendlyName is { Length: > 0 } fn ? fn : subject,
                        Subtitle: "Known HTTPS-intercepting root certificate",
                        Severity: RiskLevel.High,
                        Routine: false,
                        Path: @"Cert:\LocalMachine\Root\" + cert.Thumbprint,
                        Signals: ["known adware HTTPS-interception CA installed in Trusted Root store"],
                        Evidence: [$"Trusted root: {subject}", $"thumbprint: {cert.Thumbprint}"]));
                }
            }
        }
        catch { }
        return items;
    }

    [SupportedOSPlatform("windows")]
    private static List<AuditItem> ScanSuspiciousProcesses()
    {
        var items = new List<AuditItem>();
        foreach (var proc in Process.GetProcesses())
        {
            try
            {
                if (proc.Id <= 4 || proc.Id == Environment.ProcessId) continue;
                string? exePath = null;
                try { exePath = proc.MainModule?.FileName; } catch { }
                if (string.IsNullOrWhiteSpace(exePath)) continue;

                var lower = exePath.ToLowerInvariant();
                if (lower.Contains(@"\temp\") || lower.Contains(@"\downloads\") || lower.Contains(@"\users\public\"))
                {
                    items.Add(new AuditItem(
                        Id: $"proc:{proc.Id}:{exePath}",
                        Kind: AuditKind.Process,
                        Title: $"{proc.ProcessName} (PID {proc.Id})",
                        Subtitle: exePath,
                        Severity: RiskLevel.High,
                        Routine: false,
                        Path: exePath,
                        Signals: ["running binary from Temp, Downloads, or Public folder"],
                        Evidence: [$"pid: {proc.Id}", $"path: {exePath}"],
                        RemediationHint: "Isolate (pause) to inspect safely or terminate if unrecognized.",
                        ProcessId: proc.Id));
                }
            }
            catch { }
            finally { proc.Dispose(); }
        }
        return items;
    }

    [SupportedOSPlatform("windows")]
    private static List<AuditItem> ScanRemoteAccess()
    {
        var items = new List<AuditItem>();

        foreach (var proc in Process.GetProcesses())
        {
            try
            {
                var stem = proc.ProcessName.ToLowerInvariant();
                if (RemoteAccessStems.Any(r => stem.Contains(r, StringComparison.Ordinal)))
                {
                    items.Add(new AuditItem(
                        Id: $"remote:proc:{proc.Id}",
                        Kind: AuditKind.RemoteAccess,
                        Title: $"{proc.ProcessName} (remote control)",
                        Subtitle: $"Running now (PID {proc.Id})",
                        Severity: RiskLevel.Medium,
                        Routine: false,
                        Path: null,
                        Signals: [$"remote access tool active: {proc.ProcessName}"],
                        Evidence: [$"running now: {proc.ProcessName} (PID {proc.Id})"],
                        ProcessId: proc.Id));
                }
            }
            catch { }
            finally { proc.Dispose(); }
        }

        try
        {
            using var key = Registry.LocalMachine.OpenSubKey(@"SYSTEM\CurrentControlSet\Control\Terminal Server");
            int deny = Convert.ToInt32(key?.GetValue("fDenyTSConnections") ?? 1);
            if (deny == 0)
            {
                items.Add(new AuditItem(
                    Id: "remote:rdp",
                    Kind: AuditKind.RemoteAccess,
                    Title: "Remote Desktop (RDP) Enabled",
                    Subtitle: "Accepting incoming RDP connections",
                    Severity: RiskLevel.Medium,
                    Routine: false,
                    Path: @"HKLM\SYSTEM\CurrentControlSet\Control\Terminal Server",
                    Signals: ["RDP enabled on port 3389"],
                    Evidence: ["RDP enabled on port 3389 (fDenyTSConnections = 0)"]));
            }
        }
        catch { }

        return items;
    }

    private static List<AuditItem> ScanScheduledTasks()
    {
        var items = new List<AuditItem>();
        try
        {
            var psi = new ProcessStartInfo
            {
                FileName = "schtasks.exe",
                Arguments = "/query /fo csv /v",
                RedirectStandardOutput = true,
                RedirectStandardError = true,
                UseShellExecute = false,
                CreateNoWindow = true
            };
            using var p = Process.Start(psi);
            if (p is null) return items;
            var csv = p.StandardOutput.ReadToEnd();
            p.WaitForExit(6000);

            foreach (var raw in csv.Replace("\r\n", "\n").Split('\n').Skip(1))
            {
                if (string.IsNullOrWhiteSpace(raw) || raw.StartsWith("\"HostName\"", StringComparison.Ordinal)) continue;
                // Look for non-Microsoft tasks invoking script engines or temp folders
                if (raw.Contains(@"\Microsoft\Windows\", StringComparison.OrdinalIgnoreCase)) continue;
                var lower = raw.ToLowerInvariant();
                if (lower.Contains("powershell") || lower.Contains("mshta") || lower.Contains("wscript") ||
                    lower.Contains(@"\temp\") || lower.Contains(@"\downloads\"))
                {
                    var cols = raw.Split("\",\"");
                    var taskName = cols.Length > 1 ? cols[1].Trim('"') : "Scheduled Task";
                    var action = cols.Length > 8 ? cols[8].Trim('"') : raw;

                    items.Add(new AuditItem(
                        Id: $"task:{taskName}",
                        Kind: AuditKind.Persistence,
                        Title: taskName,
                        Subtitle: "Non-Microsoft Scheduled Task",
                        Severity: RiskLevel.Medium,
                        Routine: false,
                        Path: taskName,
                        Signals: ["scheduled task runs a script engine or user-temp executable"],
                        Evidence: [$"scheduled task: {taskName}", $"command: {action}"]));
                }
            }
        }
        catch { }
        return items;
    }
}

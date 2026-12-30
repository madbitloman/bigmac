using System.Runtime.Versioning;
using System.Text.Json;
using System.Text.RegularExpressions;
using BigMac.Core.Models;
using Microsoft.Win32;

namespace BigMac.Core.Audit;

/// <summary>
/// Audits Chromium-family (Chrome, Edge, Brave, Opera, Vivaldi) and Firefox extensions
/// plus Windows Registry NativeMessagingHosts for session-cookie theft, DevTools debugger,
/// proxy hijacking, policy force-installs, obfuscated eval, and shell-bridging native hosts.
/// </summary>
public sealed partial class BrowserExtensionAudit
{
    private static readonly HashSet<string> HighRiskPerms = new(StringComparer.OrdinalIgnoreCase)
    {
        "debugger", "proxy", "cookies", "webRequest", "webRequestBlocking",
        "declarativeNetRequest", "nativeMessaging", "clipboardRead", "management", "privacy"
    };

    private static readonly HashSet<string> Interpreters = new(StringComparer.OrdinalIgnoreCase)
    {
        "cmd.exe", "powershell.exe", "pwsh.exe", "wscript.exe", "cscript.exe",
        "python.exe", "python3.exe", "node.exe", "bash.exe", "mshta.exe", "sh", "bash", "zsh"
    };

    [GeneratedRegex(@"eval\s*\(\s*(atob|unescape|String\.fromCharCode)|new\s+Function\s*\(\s*atob", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)]
    private static partial Regex ObfuscatedEvalRegex();

    public IReadOnlyList<AuditItem> Scan(string? localAppDataOverride = null, string? roamingAppDataOverride = null)
    {
        var items = new List<AuditItem>();
        var local = localAppDataOverride ?? Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
        var roaming = roamingAppDataOverride ?? Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData);

        (string Browser, string ExtensionsDir)[] chromiumRoots =
        [
            ("Google Chrome", Path.Combine(local, "Google", "Chrome", "User Data", "Default", "Extensions")),
            ("Microsoft Edge", Path.Combine(local, "Microsoft", "Edge", "User Data", "Default", "Extensions")),
            ("Brave", Path.Combine(local, "BraveSoftware", "Brave-Browser", "User Data", "Default", "Extensions")),
            ("Vivaldi", Path.Combine(local, "Vivaldi", "User Data", "Default", "Extensions")),
            ("Opera", Path.Combine(roaming, "Opera Software", "Opera Stable", "Extensions"))
        ];

        foreach (var (browser, extRoot) in chromiumRoots)
        {
            if (!Directory.Exists(extRoot)) continue;
            items.AddRange(ScanChromiumExtensionsDir(browser, extRoot));
        }

        // Firefox profiles
        var ffProfiles = Path.Combine(roaming, "Mozilla", "Firefox", "Profiles");
        if (Directory.Exists(ffProfiles))
        {
            items.AddRange(ScanFirefoxProfiles(ffProfiles));
        }

        // Windows Registry NativeMessagingHosts & policy force-installed extensions
        if (OperatingSystem.IsWindows() && localAppDataOverride is null)
        {
            items.AddRange(ScanWindowsRegistryNativeHosts());
            items.AddRange(ScanWindowsExtensionPolicies());
        }

        return items;
    }

    public IReadOnlyList<AuditItem> ScanChromiumExtensionsDir(string browserName, string extensionsRoot)
    {
        var items = new List<AuditItem>();
        if (!Directory.Exists(extensionsRoot)) return items;

        foreach (var extIdDir in SafeEnumerateDirectories(extensionsRoot))
        {
            var extId = Path.GetFileName(extIdDir);
            if (extId.Equals("Temp", StringComparison.OrdinalIgnoreCase)) continue;

            // Pick latest version directory
            var versionDir = SafeEnumerateDirectories(extIdDir)
                .OrderByDescending(d => d, StringComparer.OrdinalIgnoreCase)
                .FirstOrDefault();
            if (versionDir is null) continue;

            var manifestPath = Path.Combine(versionDir, "manifest.json");
            if (!File.Exists(manifestPath)) continue;

            var item = InspectChromiumManifest(browserName, extId, versionDir, manifestPath);
            if (item is not null)
                items.Add(item);
        }

        return items;
    }

    public static AuditItem? InspectChromiumManifest(string browserName, string extId, string versionDir, string manifestPath)
    {
        try
        {
            using var doc = JsonDocument.Parse(File.ReadAllText(manifestPath));
            var root = doc.RootElement;

            var name = root.TryGetProperty("name", out var nEl) && nEl.ValueKind == JsonValueKind.String
                ? nEl.GetString() ?? extId
                : extId;
            if (name.StartsWith("__MSG_", StringComparison.Ordinal))
                name = $"{extId} (localized)";

            var version = root.TryGetProperty("version", out var vEl) ? vEl.GetString() ?? "" : "";

            var permissions = new List<string>();
            CollectStringArray(root, "permissions", permissions);
            CollectStringArray(root, "host_permissions", permissions);

            bool allSites = permissions.Any(p => p is "<all_urls>" or "*://*/*" or "http://*/*" or "https://*/*");
            var powerful = permissions.Where(p => HighRiskPerms.Contains(p)).Distinct(StringComparer.OrdinalIgnoreCase).ToList();

            var signals = new List<string>();
            var evidence = new List<string>
            {
                $"browser: {browserName}",
                $"id: {extId}",
                $"version: {version}",
                allSites ? "host access: all websites" : "host access: scoped"
            };
            if (powerful.Count > 0)
                evidence.Add($"powerful permissions: {string.Join(", ", powerful)}");

            var severity = RiskLevel.None;
            bool routine = true;

            if (powerful.Contains("debugger", StringComparer.OrdinalIgnoreCase))
            {
                signals.Add("attaches browser DevTools debugger");
                severity = RiskLevel.High;
                routine = false;
            }
            if (powerful.Contains("proxy", StringComparer.OrdinalIgnoreCase))
            {
                signals.Add("modifies browser proxy routing");
                severity = RiskLevel.High;
                routine = false;
            }
            if (allSites && powerful.Contains("cookies", StringComparer.OrdinalIgnoreCase))
            {
                signals.Add("reads all browser cookies via extension API (session hijacking capability)");
                severity = RiskLevel.High;
                routine = false;
            }
            else if (allSites && powerful.Count > 0)
            {
                signals.Add($"accesses all websites with {string.Join(", ", powerful)}");
                severity = (RiskLevel)Math.Max((int)severity, (int)RiskLevel.Medium);
                routine = false;
            }

            // Quick scan of background/content JS files for obfuscated eval(atob(...))
            foreach (var js in SafeEnumerateJsFiles(versionDir, maxFiles: 12))
            {
                try
                {
                    var fi = new FileInfo(js);
                    if (fi.Length > 512 * 1024) continue;
                    var text = File.ReadAllText(js);
                    if (ObfuscatedEvalRegex().IsMatch(text))
                    {
                        signals.Add("decodes and dynamically executes obfuscated JavaScript");
                        evidence.Add($"obfuscated eval in: {Path.GetFileName(js)}");
                        severity = RiskLevel.High;
                        routine = false;
                        break;
                    }
                }
                catch { }
            }

            return new AuditItem(
                Id: $"ext:{browserName}:{extId}",
                Kind: AuditKind.Browser,
                Title: $"{name} ({browserName})",
                Subtitle: allSites ? "Extension with access to all websites" : "Browser extension",
                Severity: severity,
                Routine: routine,
                Path: manifestPath,
                Signals: signals,
                Evidence: evidence,
                RemediationHint: "Review or remove in browser extensions settings.");
        }
        catch
        {
            return null;
        }
    }

    private static IReadOnlyList<AuditItem> ScanFirefoxProfiles(string profilesRoot)
    {
        var items = new List<AuditItem>();
        foreach (var profile in SafeEnumerateDirectories(profilesRoot))
        {
            var extJson = Path.Combine(profile, "extensions.json");
            if (!File.Exists(extJson)) continue;
            try
            {
                using var doc = JsonDocument.Parse(File.ReadAllText(extJson));
                if (!doc.RootElement.TryGetProperty("addons", out var addons) || addons.ValueKind != JsonValueKind.Array)
                    continue;

                foreach (var addon in addons.EnumerateArray())
                {
                    var type = addon.TryGetProperty("type", out var tEl) ? tEl.GetString() : null;
                    if (type != "extension") continue;
                    bool active = addon.TryGetProperty("active", out var aEl) && aEl.ValueKind == JsonValueKind.True;
                    if (!active) continue;

                    var id = addon.TryGetProperty("id", out var idEl) ? idEl.GetString() ?? "unknown" : "unknown";
                    if (id.EndsWith("@mozilla.org", StringComparison.OrdinalIgnoreCase)) continue;

                    var name = id;
                    if (addon.TryGetProperty("defaultLocale", out var loc) &&
                        loc.TryGetProperty("name", out var locName) &&
                        locName.ValueKind == JsonValueKind.String)
                    {
                        name = locName.GetString() ?? id;
                    }

                    var perms = new List<string>();
                    if (addon.TryGetProperty("userPermissions", out var up))
                    {
                        CollectStringArray(up, "permissions", perms);
                        CollectStringArray(up, "origins", perms);
                    }

                    bool allSites = perms.Any(p => p is "<all_urls>" or "*://*/*");
                    var powerful = perms.Where(p => HighRiskPerms.Contains(p)).Distinct(StringComparer.OrdinalIgnoreCase).ToList();
                    var signals = new List<string>();
                    var sev = RiskLevel.None;
                    bool routine = true;

                    if (allSites && powerful.Contains("cookies", StringComparer.OrdinalIgnoreCase))
                    {
                        signals.Add("reads all browser cookies via extension API (session hijacking capability)");
                        sev = RiskLevel.High;
                        routine = false;
                    }
                    else if (allSites && powerful.Count > 0)
                    {
                        signals.Add($"accesses all websites with {string.Join(", ", powerful)}");
                        sev = RiskLevel.Medium;
                        routine = false;
                    }

                    items.Add(new AuditItem(
                        Id: $"ff:{id}",
                        Kind: AuditKind.Browser,
                        Title: $"{name} (Firefox)",
                        Subtitle: "Firefox add-on",
                        Severity: sev,
                        Routine: routine,
                        Path: extJson,
                        Signals: signals,
                        Evidence:
                        [
                            $"id: {id}",
                            allSites ? "host access: all websites" : "host access: scoped",
                            $"powerful permissions: {(powerful.Count > 0 ? string.Join(", ", powerful) : "none")}"
                        ]));
                }
            }
            catch { }
        }
        return items;
    }

    public static AuditItem? InspectNativeMessagingManifest(string browser, string hostName, string manifestPath, bool systemWide)
    {
        if (!File.Exists(manifestPath)) return null;
        try
        {
            using var doc = JsonDocument.Parse(File.ReadAllText(manifestPath));
            var target = doc.RootElement.TryGetProperty("path", out var pEl) ? pEl.GetString() : null;
            if (string.IsNullOrWhiteSpace(target)) return null;

            var exeName = target.Replace('\\', '/').Split('/').LastOrDefault() ?? target;
            var lowerTarget = target.ToLowerInvariant();
            var signals = new List<string>();
            var sev = RiskLevel.None;
            bool routine = true;

            if (Interpreters.Contains(exeName))
            {
                signals.Add($"browser native messaging host directly invokes an interpreter ({exeName})");
                sev = RiskLevel.High;
                routine = false;
            }

            if (systemWide && (lowerTarget.Contains(@"\users\") || lowerTarget.Contains(@"\temp\")))
            {
                signals.Add("system-wide native messaging host runs a user-writable target");
                sev = RiskLevel.High;
                routine = false;
            }

            return new AuditItem(
                Id: $"nmh:{browser}:{hostName}",
                Kind: AuditKind.Browser,
                Title: $"Native Messaging: {hostName} ({browser})",
                Subtitle: target,
                Severity: sev,
                Routine: routine,
                Path: manifestPath,
                Signals: signals,
                Evidence: [$"manifest: {manifestPath}", $"target: {target}", $"scope: {(systemWide ? "HKLM" : "HKCU")}"]);
        }
        catch
        {
            return null;
        }
    }

    [SupportedOSPlatform("windows")]
    private static IReadOnlyList<AuditItem> ScanWindowsRegistryNativeHosts()
    {
        var items = new List<AuditItem>();
        (string Browser, string SubKey)[] keys =
        [
            ("Chrome", @"SOFTWARE\Google\Chrome\NativeMessagingHosts"),
            ("Edge", @"SOFTWARE\Microsoft\Edge\NativeMessagingHosts"),
            ("Brave", @"SOFTWARE\BraveSoftware\Brave-Browser\NativeMessagingHosts"),
            ("Firefox", @"SOFTWARE\Mozilla\NativeMessagingHosts")
        ];

        foreach (var (hive, systemWide) in new[] { (RegistryHive.CurrentUser, false), (RegistryHive.LocalMachine, true) })
        {
            foreach (var (browser, subPath) in keys)
            {
                try
                {
                    using var baseKey = RegistryKey.OpenBaseKey(hive, RegistryView.Registry64);
                    using var nmh = baseKey.OpenSubKey(subPath);
                    if (nmh is null) continue;
                    foreach (var hostName in nmh.GetSubKeyNames())
                    {
                        using var hostKey = nmh.OpenSubKey(hostName);
                        var manifestPath = hostKey?.GetValue(null)?.ToString();
                        if (string.IsNullOrWhiteSpace(manifestPath)) continue;
                        var item = InspectNativeMessagingManifest(browser, hostName, manifestPath, systemWide);
                        if (item is not null) items.Add(item);
                    }
                }
                catch { }
            }
        }
        return items;
    }

    [SupportedOSPlatform("windows")]
    private static IReadOnlyList<AuditItem> ScanWindowsExtensionPolicies()
    {
        var items = new List<AuditItem>();
        (string Browser, string SubKey)[] policies =
        [
            ("Chrome", @"SOFTWARE\Policies\Google\Chrome\ExtensionInstallForcelist"),
            ("Edge", @"SOFTWARE\Policies\Microsoft\Edge\ExtensionInstallForcelist"),
            ("Brave", @"SOFTWARE\Policies\BraveSoftware\Brave\ExtensionInstallForcelist")
        ];

        foreach (var (browser, subPath) in policies)
        {
            foreach (var hive in new[] { RegistryHive.LocalMachine, RegistryHive.CurrentUser })
            {
                try
                {
                    using var baseKey = RegistryKey.OpenBaseKey(hive, RegistryView.Registry64);
                    using var key = baseKey.OpenSubKey(subPath);
                    if (key is null) continue;
                    var values = key.GetValueNames()
                        .Select(n => key.GetValue(n)?.ToString())
                        .Where(v => !string.IsNullOrWhiteSpace(v))
                        .ToList();
                    if (values.Count == 0) continue;

                    items.Add(new AuditItem(
                        Id: $"policy:{hive}:{browser}",
                        Kind: AuditKind.Browser,
                        Title: $"{browser} ExtensionInstallForcelist policy ({hive})",
                        Subtitle: $"{values.Count} force-installed extension(s)",
                        Severity: RiskLevel.High,
                        Routine: false,
                        Path: $@"{hive}\{subPath}",
                        Signals: ["policy force-installs extensions automatically"],
                        Evidence: values.Select(v => $"entry: {v}").ToList(),
                        RemediationHint: "Verify enterprise management; unexpected entries indicate adware/malware."));
                }
                catch { }
            }
        }
        return items;
    }

    private static void CollectStringArray(JsonElement obj, string property, List<string> sink)
    {
        if (!obj.TryGetProperty(property, out var arr) || arr.ValueKind != JsonValueKind.Array) return;
        foreach (var el in arr.EnumerateArray())
        {
            if (el.ValueKind == JsonValueKind.String && el.GetString() is { Length: > 0 } s)
                sink.Add(s);
        }
    }

    private static IEnumerable<string> SafeEnumerateDirectories(string dir)
    {
        try { return Directory.EnumerateDirectories(dir).ToList(); }
        catch { return []; }
    }

    private static IEnumerable<string> SafeEnumerateJsFiles(string dir, int maxFiles)
    {
        try { return Directory.EnumerateFiles(dir, "*.js", SearchOption.AllDirectories).Take(maxFiles).ToList(); }
        catch { return []; }
    }
}

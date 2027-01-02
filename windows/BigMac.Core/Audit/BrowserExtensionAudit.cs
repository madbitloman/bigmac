using System.Diagnostics;
using System.Runtime.Versioning;
using System.Text.Json;
using System.Text.RegularExpressions;
using BigMac.Core.Models;
using BigMac.Core.Security;
using Microsoft.Win32;

namespace BigMac.Core.Audit;

/// <summary>
/// Audits Chromium-family (Chrome, Edge, Brave, Opera, Opera GX, Vivaldi) and Firefox extensions
/// plus Windows Registry NativeMessagingHosts for session-cookie theft, DevTools debugger,
/// proxy hijacking, policy force-installs, obfuscated eval, and shell-bridging native hosts.
/// Supports top-level JSON name parsing + `_locales` `__MSG_...__` resolution, reversible removal
/// to Windows Recycle Bin, and browser extension deep links.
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

        (string Browser, string UserDataRoot)[] chromiumRoots =
        [
            ("Google Chrome", Path.Combine(local, "Google", "Chrome", "User Data")),
            ("Microsoft Edge", Path.Combine(local, "Microsoft", "Edge", "User Data")),
            ("Brave", Path.Combine(local, "BraveSoftware", "Brave-Browser", "User Data")),
            ("Vivaldi", Path.Combine(local, "Vivaldi", "User Data")),
            ("Opera", Path.Combine(roaming, "Opera Software", "Opera Stable")),
            ("Opera GX", Path.Combine(roaming, "Opera Software", "Opera GX Stable"))
        ];

        foreach (var (browser, userDataRoot) in chromiumRoots)
        {
            if (!Directory.Exists(userDataRoot)) continue;
            items.AddRange(ScanChromiumBrowserRoot(browser, userDataRoot));
        }

        // Firefox profiles
        var ffProfiles = Path.Combine(roaming, "Mozilla", "Firefox", "Profiles");
        if (Directory.Exists(ffProfiles))
        {
            items.AddRange(ScanFirefoxProfiles(ffProfiles));
        }

        // Windows Registry NativeMessagingHosts & policy force-installed extensions
        if (OperatingSystem.IsWindows() && localAppDataOverride is null && roamingAppDataOverride is null)
        {
            items.AddRange(ScanWindowsRegistryNativeHosts());
            items.AddRange(ScanWindowsExtensionPolicies());
        }

        return items;
    }

    public IReadOnlyList<AuditItem> ScanChromiumBrowserRoot(string browserName, string userDataRoot)
    {
        var items = new List<AuditItem>();
        if (!Directory.Exists(userDataRoot)) return items;

        var extRoots = new List<string>();
        var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);

        // Opera and Opera GX frequently place `Extensions/` directly under the profile root
        var directExt = Path.Combine(userDataRoot, "Extensions");
        if (Directory.Exists(directExt) && seen.Add(Path.GetFullPath(directExt)))
        {
            extRoots.Add(directExt);
        }

        // Standard Chromium profiles (`Default`, `Profile 1`, `Profile 2`, ...)
        foreach (var sub in SafeEnumerateDirectories(userDataRoot))
        {
            var folderName = Path.GetFileName(sub);
            if (!folderName.Equals("Default", StringComparison.OrdinalIgnoreCase) &&
                !folderName.StartsWith("Profile ", StringComparison.OrdinalIgnoreCase))
            {
                continue;
            }
            var profExt = Path.Combine(sub, "Extensions");
            if (Directory.Exists(profExt) && seen.Add(Path.GetFullPath(profExt)))
            {
                extRoots.Add(profExt);
            }
        }

        foreach (var extRoot in extRoots)
        {
            items.AddRange(ScanChromiumExtensionsDir(browserName, extRoot));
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

            // Pick latest version directory numerically (so 10.0_0 > 9.0_0)
            var versionDir = SafeEnumerateDirectories(extIdDir)
                .OrderByDescending(d => Path.GetFileName(d), Comparer<string>.Create(CompareVersionStrings))
                .FirstOrDefault();
            if (versionDir is null) continue;

            var manifestPath = Path.Combine(versionDir, "manifest.json");
            if (!File.Exists(manifestPath)) continue;

            var item = InspectChromiumManifest(browserName, extId, versionDir, manifestPath, extIdDir);
            if (item is not null)
                items.Add(item);
        }

        return items;
    }

    public static AuditItem? InspectChromiumManifest(
        string browserName,
        string extId,
        string versionDir,
        string manifestPath,
        string? removePath = null)
    {
        try
        {
            var manifestText = File.ReadAllText(manifestPath);
            using var doc = JsonDocument.Parse(manifestText, new JsonDocumentOptions
            {
                CommentHandling = JsonCommentHandling.Skip,
                AllowTrailingCommas = true
            });
            var root = doc.RootElement;

            // Strictly read top-level JSON `"name"` (never shadowed by nested `"developer": { "name": "Opera Software" }`)
            var rawName = root.ValueKind == JsonValueKind.Object &&
                          root.TryGetProperty("name", out var nEl) &&
                          nEl.ValueKind == JsonValueKind.String
                ? nEl.GetString() ?? extId
                : extId;

            var name = ResolveLocalizedName(versionDir, rawName);
            if (string.IsNullOrWhiteSpace(name) || name.StartsWith("__MSG_", StringComparison.Ordinal))
                name = extId;

            var version = root.TryGetProperty("version", out var vEl) && vEl.ValueKind == JsonValueKind.String
                ? vEl.GetString() ?? ""
                : "";

            var permissions = new List<string>();
            CollectStringArray(root, "permissions", permissions);
            CollectStringArray(root, "host_permissions", permissions);

            bool allSites = permissions.Any(p => p is "<all_urls>" or "*://*/*" or "http://*/*" or "https://*/*");
            var powerful = new HashSet<string>(
                permissions.Where(p => HighRiskPerms.Contains(p)),
                StringComparer.OrdinalIgnoreCase);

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

            if (powerful.Contains("debugger"))
            {
                signals.Add("attaches browser DevTools debugger");
                severity = RiskLevel.High;
                routine = false;
            }
            if (powerful.Contains("proxy"))
            {
                signals.Add("modifies browser proxy routing");
                severity = RiskLevel.High;
                routine = false;
            }
            if (allSites && powerful.Contains("cookies"))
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

            var effectiveRemovePath = removePath ?? Directory.GetParent(versionDir)?.FullName ?? versionDir;
            bool removable = IsRemovableExtensionPath(effectiveRemovePath);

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
                RemediationHint: $"Review or remove in {browserName} ({GetBrowserExtensionsUrl(browserName, extId)}).",
                ExtensionBrowser: browserName,
                ExtensionId: extId,
                ExtensionRemovePath: effectiveRemovePath,
                ExtensionRemovable: removable);
        }
        catch
        {
            return null;
        }
    }

    /// <summary>
    /// Resolves Chromium `__MSG_<key>__` localized placeholders from `_locales/en/messages.json`
    /// (with fallback to `en_US`, `en_GB`, and case-insensitive key lookup).
    /// </summary>
    public static string ResolveLocalizedName(string versionDir, string rawName)
    {
        if (string.IsNullOrWhiteSpace(rawName)) return string.Empty;
        if (!rawName.StartsWith("__MSG_", StringComparison.Ordinal) ||
            !rawName.EndsWith("__", StringComparison.Ordinal) ||
            rawName.Length <= 8)
        {
            return rawName;
        }

        var msgKey = rawName[6..^2];
        var localesDir = Path.Combine(versionDir, "_locales");
        if (!Directory.Exists(localesDir)) return rawName;

        var candidates = new List<string>
        {
            Path.Combine(localesDir, "en", "messages.json"),
            Path.Combine(localesDir, "en_US", "messages.json"),
            Path.Combine(localesDir, "en_GB", "messages.json")
        };

        // Fallback to any other available locale if English is missing
        foreach (var sub in SafeEnumerateDirectories(localesDir))
        {
            var m = Path.Combine(sub, "messages.json");
            if (!candidates.Contains(m, StringComparer.OrdinalIgnoreCase))
                candidates.Add(m);
        }

        foreach (var localePath in candidates)
        {
            if (!File.Exists(localePath)) continue;
            try
            {
                using var doc = JsonDocument.Parse(File.ReadAllText(localePath), new JsonDocumentOptions
                {
                    CommentHandling = JsonCommentHandling.Skip,
                    AllowTrailingCommas = true
                });
                if (doc.RootElement.ValueKind != JsonValueKind.Object) continue;

                foreach (var prop in doc.RootElement.EnumerateObject())
                {
                    if (!prop.Name.Equals(msgKey, StringComparison.OrdinalIgnoreCase)) continue;
                    if (prop.Value.ValueKind == JsonValueKind.Object &&
                        prop.Value.TryGetProperty("message", out var msgEl) &&
                        msgEl.ValueKind == JsonValueKind.String)
                    {
                        var val = msgEl.GetString();
                        if (!string.IsNullOrWhiteSpace(val))
                            return val.Trim();
                    }
                }
            }
            catch { }
        }

        return rawName;
    }

    /// <summary>
    /// Returns the browser's extensions management deep link URL.
    /// </summary>
    public static string GetBrowserExtensionsUrl(string browserName, string? extensionId)
    {
        var id = extensionId?.Trim() ?? string.Empty;
        var lower = (browserName ?? string.Empty).Trim().ToLowerInvariant();

        if (lower.Contains("firefox", StringComparison.Ordinal))
            return "about:addons";

        string scheme =
            lower.Contains("opera", StringComparison.Ordinal) ? "opera" :
            lower.Contains("edge", StringComparison.Ordinal) ? "edge" :
            lower.Contains("brave", StringComparison.Ordinal) ? "brave" :
            lower.Contains("vivaldi", StringComparison.Ordinal) ? "vivaldi" :
            "chrome";

        return string.IsNullOrEmpty(id)
            ? $"{scheme}://extensions"
            : $"{scheme}://extensions/?id={id}";
    }

    /// <summary>
    /// Attempts to open the browser directly to its extensions management page for the given extension.
    /// Always returns the target URL so callers can copy it to clipboard as fallback.
    /// </summary>
    public static (bool Launched, string Url, string Message) OpenExtensionInBrowser(string browserName, string? extensionId)
    {
        var url = GetBrowserExtensionsUrl(browserName, extensionId);
        if (!OperatingSystem.IsWindows())
        {
            return (false, url, $"Copied extensions URL ({url}) to clipboard — open it in {browserName}.");
        }

        var exe = FindWindowsBrowserExecutable(browserName);
        try
        {
            if (!string.IsNullOrEmpty(exe))
            {
                Process.Start(new ProcessStartInfo
                {
                    FileName = exe,
                    Arguments = url,
                    UseShellExecute = false
                });
                return (true, url, $"Opened {browserName} — {url} also copied to clipboard if the tab didn't focus.");
            }
        }
        catch { }

        return (false, url, $"Could not launch {browserName} directly — copied {url} to clipboard.");
    }

    /// <summary>
    /// Moves a non-system browser extension and its companion local/sync extension settings reversibly
    /// to the Windows Recycle Bin. Refuses system/bundled paths or paths outside a browser Extensions folder.
    /// </summary>
    public static ExtensionRemoveOutcome RemoveExtensionToRecycleBin(
        string browserName,
        string extensionId,
        string removePath,
        bool dryRun = false,
        string? userProfileOverride = null)
    {
        if (string.IsNullOrWhiteSpace(removePath) || !IsRemovableExtensionPath(removePath))
        {
            return new ExtensionRemoveOutcome(
                Ok: false,
                RemovedCount: 0,
                ReclaimedBytes: 0,
                Message: $"Refused: {browserName} extension path is bundled or outside a user Extensions directory.",
                Failures: ["path refused by safety boundary"]);
        }

        if (!PathSafety.IsSafeToTrash(removePath, out var safetyReason, userProfileOverride))
        {
            return new ExtensionRemoveOutcome(
                Ok: false,
                RemovedCount: 0,
                ReclaimedBytes: 0,
                Message: $"Refused: {safetyReason}",
                Failures: [safetyReason]);
        }

        var targets = new List<(string Path, long SizeBytes)>();
        long mainSize = ComputePathSize(removePath);
        targets.Add((removePath, mainSize));

        // Collect companion Local/Sync Extension Settings folders inside the same Chromium profile
        try
        {
            var parentDir = Directory.GetParent(removePath);
            if (parentDir is not null && parentDir.Name.Equals("Extensions", StringComparison.OrdinalIgnoreCase))
            {
                var profileDir = parentDir.Parent?.FullName;
                if (!string.IsNullOrWhiteSpace(profileDir) && !string.IsNullOrWhiteSpace(extensionId))
                {
                    string[] companions =
                    [
                        Path.Combine(profileDir, "Local Extension Settings", extensionId),
                        Path.Combine(profileDir, "Sync Extension Settings", extensionId)
                    ];
                    foreach (var comp in companions)
                    {
                        if (Directory.Exists(comp) && PathSafety.IsSafeToTrash(comp, out _, userProfileOverride))
                            targets.Add((comp, ComputePathSize(comp)));
                    }
                }
            }
        }
        catch { }

        var outcome = RecycleBin.MoveToRecycleBin(targets, dryRun);
        bool ok = outcome.SucceededCount > 0;
        var msg = ok
            ? $"Moved {extensionId} ({browserName}) to Recycle Bin ({outcome.SucceededCount} item(s), {ByteFormat.Format(outcome.ReclaimedBytes)})."
            : $"Could not remove extension: {string.Join("; ", outcome.Failures)}";

        return new ExtensionRemoveOutcome(ok, outcome.SucceededCount, outcome.ReclaimedBytes, msg, outcome.Failures);
    }

    public static bool IsRemovableExtensionPath(string path)
    {
        if (string.IsNullOrWhiteSpace(path)) return false;
        var normalized = path.Replace('\\', '/');
        var lower = normalized.ToLowerInvariant();

        // Never allow removing bundled system/app extensions
        if (lower.Contains("/program files/") ||
            lower.Contains("/program files (x86)/") ||
            lower.Contains("/windows/") ||
            lower.Contains(".app/"))
        {
            return false;
        }

        // Must reside inside a browser Extensions / extensions directory
        return lower.Contains("/extensions/");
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

                    var xpiPath = addon.TryGetProperty("path", out var pathEl) && pathEl.ValueKind == JsonValueKind.String
                        ? pathEl.GetString()
                        : null;
                    bool removable = !string.IsNullOrWhiteSpace(xpiPath) && IsRemovableExtensionPath(xpiPath);

                    var perms = new List<string>();
                    if (addon.TryGetProperty("userPermissions", out var up))
                    {
                        CollectStringArray(up, "permissions", perms);
                        CollectStringArray(up, "origins", perms);
                    }

                    bool allSites = perms.Any(p => p is "<all_urls>" or "*://*/*");
                    var powerful = new HashSet<string>(
                        perms.Where(p => HighRiskPerms.Contains(p)),
                        StringComparer.OrdinalIgnoreCase);
                    var signals = new List<string>();
                    var sev = RiskLevel.None;
                    bool routine = true;

                    if (allSites && powerful.Contains("cookies"))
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
                        Path: xpiPath ?? extJson,
                        Signals: signals,
                        Evidence:
                        [
                            $"id: {id}",
                            allSites ? "host access: all websites" : "host access: scoped",
                            $"powerful permissions: {(powerful.Count > 0 ? string.Join(", ", powerful) : "none")}"
                        ],
                        RemediationHint: "Review or remove in Firefox (about:addons).",
                        ExtensionBrowser: "Firefox",
                        ExtensionId: id,
                        ExtensionRemovePath: xpiPath,
                        ExtensionRemovable: removable));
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

    private static string? FindWindowsBrowserExecutable(string browserName)
    {
        var pf = Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles);
        var pf86 = Environment.GetFolderPath(Environment.SpecialFolder.ProgramFilesX86);
        var local = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
        var lower = browserName.ToLowerInvariant();

        string[] candidates =
            lower.Contains("opera gx", StringComparison.Ordinal)
                ? [Path.Combine(local, "Programs", "Opera GX", "opera.exe"), Path.Combine(local, "Programs", "Opera GX", "launcher.exe")]
            : lower.Contains("opera", StringComparison.Ordinal)
                ? [Path.Combine(local, "Programs", "Opera", "opera.exe"), Path.Combine(local, "Programs", "Opera", "launcher.exe")]
            : lower.Contains("edge", StringComparison.Ordinal)
                ? [Path.Combine(pf86, "Microsoft", "Edge", "Application", "msedge.exe"), Path.Combine(pf, "Microsoft", "Edge", "Application", "msedge.exe")]
            : lower.Contains("brave", StringComparison.Ordinal)
                ? [Path.Combine(pf, "BraveSoftware", "Brave-Browser", "Application", "brave.exe"), Path.Combine(local, "BraveSoftware", "Brave-Browser", "Application", "brave.exe")]
            : lower.Contains("vivaldi", StringComparison.Ordinal)
                ? [Path.Combine(local, "Vivaldi", "Application", "vivaldi.exe"), Path.Combine(pf, "Vivaldi", "Application", "vivaldi.exe")]
            : lower.Contains("firefox", StringComparison.Ordinal)
                ? [Path.Combine(pf, "Mozilla Firefox", "firefox.exe"), Path.Combine(pf86, "Mozilla Firefox", "firefox.exe")]
            : [Path.Combine(pf, "Google", "Chrome", "Application", "chrome.exe"), Path.Combine(pf86, "Google", "Chrome", "Application", "chrome.exe"), Path.Combine(local, "Google", "Chrome", "Application", "chrome.exe")];

        return candidates.FirstOrDefault(File.Exists);
    }

    private static int CompareVersionStrings(string a, string b)
    {
        var pa = a.Replace('_', '.').Split('.');
        var pb = b.Replace('_', '.').Split('.');
        int max = Math.Max(pa.Length, pb.Length);
        for (int i = 0; i < max; i++)
        {
            long va = i < pa.Length && long.TryParse(pa[i], out var x) ? x : 0;
            long vb = i < pb.Length && long.TryParse(pb[i], out var y) ? y : 0;
            if (va != vb) return va.CompareTo(vb);
        }
        return StringComparer.OrdinalIgnoreCase.Compare(a, b);
    }

    private static long ComputePathSize(string path)
    {
        try
        {
            if (File.Exists(path)) return new FileInfo(path).Length;
            if (!Directory.Exists(path)) return 0;
            long total = 0;
            foreach (var f in Directory.EnumerateFiles(path, "*", SearchOption.AllDirectories))
            {
                try { total += new FileInfo(f).Length; } catch { }
            }
            return total;
        }
        catch { return 0; }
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

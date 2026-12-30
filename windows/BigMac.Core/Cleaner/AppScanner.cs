using System.Diagnostics;
using System.Globalization;
using System.Runtime.Versioning;
using BigMac.Core.Models;
using BigMac.Core.Security;
using Microsoft.Win32;

namespace BigMac.Core.Cleaner;

/// <summary>
/// Enumerates installed Windows apps from HKLM/HKCU Uninstall registry hives (64-bit and WOW6432Node),
/// estimates app + leftover AppData sizes, and launches official uninstallers or moves leftovers to Recycle Bin.
/// </summary>
public sealed class AppScanner
{
    public async Task<IReadOnlyList<InstalledApp>> ScanAsync(CancellationToken ct = default)
    {
        return await Task.Run(() =>
        {
            if (!OperatingSystem.IsWindows())
                return (IReadOnlyList<InstalledApp>)[];

            return ScanWindowsRegistry(ct);
        }, ct);
    }

    [SupportedOSPlatform("windows")]
    private static IReadOnlyList<InstalledApp> ScanWindowsRegistry(CancellationToken ct)
    {
        var apps = new Dictionary<string, InstalledApp>(StringComparer.OrdinalIgnoreCase);
        var localAppData = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
        var roamingAppData = Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData);

        (RegistryHive Hive, RegistryView View, string SubKey)[] hives =
        [
            (RegistryHive.LocalMachine, RegistryView.Registry64, @"SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall"),
            (RegistryHive.LocalMachine, RegistryView.Registry32, @"SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall"),
            (RegistryHive.CurrentUser, RegistryView.Registry64, @"SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall")
        ];

        foreach (var (hive, view, subKeyPath) in hives)
        {
            ct.ThrowIfCancellationRequested();
            try
            {
                using var baseKey = RegistryKey.OpenBaseKey(hive, view);
                using var uninstallKey = baseKey.OpenSubKey(subKeyPath);
                if (uninstallKey is null) continue;

                foreach (var name in uninstallKey.GetSubKeyNames())
                {
                    ct.ThrowIfCancellationRequested();
                    try
                    {
                        using var sub = uninstallKey.OpenSubKey(name);
                        if (sub is null) continue;

                        var displayName = sub.GetValue("DisplayName")?.ToString()?.Trim();
                        if (string.IsNullOrWhiteSpace(displayName)) continue;

                        bool isSystem = Convert.ToInt32(sub.GetValue("SystemComponent") ?? 0) == 1;
                        if (isSystem) continue;

                        var publisher = sub.GetValue("Publisher")?.ToString()?.Trim() ?? "Unknown publisher";
                        var version = sub.GetValue("DisplayVersion")?.ToString()?.Trim() ?? "";
                        var installLoc = sub.GetValue("InstallLocation")?.ToString()?.Trim();
                        var uninstallCmd = sub.GetValue("QuietUninstallString")?.ToString()?.Trim()
                                           ?? sub.GetValue("UninstallString")?.ToString()?.Trim();

                        long estimatedBytes = 0;
                        if (sub.GetValue("EstimatedSize") is int kb && kb > 0)
                            estimatedBytes = (long)kb * 1024;
                        else if (!string.IsNullOrWhiteSpace(installLoc) && Directory.Exists(installLoc))
                            estimatedBytes = JunkScanner.ComputeDirectorySize(installLoc, ct, maxEntries: 4000);

                        DateTimeOffset? installDate = ParseInstallDate(sub.GetValue("InstallDate")?.ToString());
                        var leftovers = FindAppDataFolders(displayName, publisher, localAppData, roamingAppData);
                        long leftoverBytes = leftovers.Sum(p => JunkScanner.ComputeDirectorySize(p, ct, maxEntries: 3000));

                        var id = $"{hive}:{view}:{name}";
                        if (!apps.ContainsKey(displayName))
                        {
                            apps[displayName] = new InstalledApp(
                                Id: id,
                                Name: displayName,
                                Publisher: publisher,
                                Version: version,
                                InstallLocation: string.IsNullOrWhiteSpace(installLoc) ? null : installLoc,
                                UninstallCommand: string.IsNullOrWhiteSpace(uninstallCmd) ? null : uninstallCmd,
                                EstimatedSizeBytes: estimatedBytes,
                                InstallDate: installDate,
                                LeftoverPaths: leftovers,
                                LeftoverBytes: leftoverBytes,
                                IsSystemComponent: false);
                        }
                    }
                    catch { }
                }
            }
            catch { }
        }

        return apps.Values
            .OrderByDescending(a => a.EstimatedSizeBytes + a.LeftoverBytes)
            .ThenBy(a => a.Name, StringComparer.OrdinalIgnoreCase)
            .ToList();
    }

    public static (bool Ok, string Message) LaunchUninstaller(InstalledApp app)
    {
        if (!OperatingSystem.IsWindows())
            return (false, "Launching Windows uninstallers requires Windows.");

        if (string.IsNullOrWhiteSpace(app.UninstallCommand))
            return (false, $"No uninstall command registered for {app.Name}.");

        try
        {
            var (exe, args) = SplitCommandLine(app.UninstallCommand);
            var psi = new ProcessStartInfo
            {
                FileName = exe,
                Arguments = args,
                UseShellExecute = true
            };
            Process.Start(psi);
            return (true, $"Launched uninstaller for {app.Name}.");
        }
        catch (Exception ex)
        {
            return (false, $"Could not start uninstaller: {ex.Message}");
        }
    }

    public static TrashOutcome TrashLeftovers(InstalledApp app, bool dryRun = false)
    {
        var targets = app.LeftoverPaths
            .Where(p => PathSafety.IsSafeToTrash(p, out _))
            .Select(p => (p, Directory.Exists(p) ? JunkScanner.ComputeDirectorySize(p, CancellationToken.None, 3000) : 0L))
            .ToList();
        return RecycleBin.MoveToRecycleBin(targets, dryRun);
    }

    private static List<string> FindAppDataFolders(string appName, string publisher, string localAppData, string roamingAppData)
    {
        var found = new List<string>();
        var token = appName.Split(' ', StringSplitOptions.RemoveEmptyEntries).FirstOrDefault();
        if (string.IsNullOrWhiteSpace(token) || token.Length < 3) return found;

        string[] candidates =
        [
            Path.Combine(localAppData, appName),
            Path.Combine(roamingAppData, appName),
            Path.Combine(localAppData, token),
            Path.Combine(roamingAppData, token)
        ];

        foreach (var c in candidates.Distinct(StringComparer.OrdinalIgnoreCase))
        {
            if (Directory.Exists(c) && PathSafety.IsSafeToTrash(c, out _))
                found.Add(c);
        }
        return found;
    }

    private static DateTimeOffset? ParseInstallDate(string? raw)
    {
        if (string.IsNullOrWhiteSpace(raw) || raw.Length != 8) return null;
        return DateTimeOffset.TryParseExact(raw, "yyyyMMdd", CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal, out var dt)
            ? dt
            : null;
    }

    public static (string Executable, string Arguments) SplitCommandLine(string command)
    {
        var trimmed = command.Trim();
        if (trimmed.StartsWith('"'))
        {
            int endQuote = trimmed.IndexOf('"', 1);
            if (endQuote > 1)
                return (trimmed[1..endQuote], trimmed[(endQuote + 1)..].Trim());
        }
        int firstSpace = trimmed.IndexOf(' ');
        if (firstSpace > 0)
            return (trimmed[..firstSpace], trimmed[(firstSpace + 1)..].Trim());
        return (trimmed, string.Empty);
    }
}

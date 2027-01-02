using System.Diagnostics;
using BigMac.Core.Models;

namespace BigMac.Core.AdBlock;

/// <summary>
/// Detects installed browsers on Windows (Chrome, Edge, Brave, Opera, Vivaldi, Firefox)
/// and prepares a stable folder for loading BigMac's bundled WebExtension (when built with the blocking engine).
/// </summary>
public static class BrowserExtensionHelper
{
    public static string ExtensionInstallDir =>
        Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
            "BigMac",
            "BrowserExtension");

    public static string? BundledExtensionDir
    {
        get
        {
            string[] candidates =
            [
                Path.Combine(AppContext.BaseDirectory, "BrowserExtension"),
                Path.Combine(AppContext.BaseDirectory, "Resources", "BrowserExtension")
            ];
            return candidates.FirstOrDefault(d => File.Exists(Path.Combine(d, "manifest.json")));
        }
    }

    public static IReadOnlyList<BrowserInstallInfo> DetectBrowsers(string? localAppDataOverride = null, string? roamingAppDataOverride = null)
    {
        var local = localAppDataOverride ?? Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
        var roaming = roamingAppDataOverride ?? Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData);

        (string Id, string Name, string Family, string Url, string Profile, string Steps)[] definitions =
        [
            ("chrome", "Google Chrome", "Chromium", "chrome://extensions",
                Path.Combine(local, "Google", "Chrome", "User Data"),
                "Open chrome://extensions, enable Developer mode, click Load unpacked, and select the BrowserExtension folder."),
            ("edge", "Microsoft Edge", "Chromium", "edge://extensions",
                Path.Combine(local, "Microsoft", "Edge", "User Data"),
                "Open edge://extensions, enable Developer mode, click Load unpacked, and select the BrowserExtension folder."),
            ("brave", "Brave Browser", "Chromium", "brave://extensions",
                Path.Combine(local, "BraveSoftware", "Brave-Browser", "User Data"),
                "Open brave://extensions, enable Developer mode, click Load unpacked, and select the BrowserExtension folder."),
            ("vivaldi", "Vivaldi", "Chromium", "vivaldi://extensions",
                Path.Combine(local, "Vivaldi", "User Data"),
                "Open vivaldi://extensions, enable Developer mode, click Load unpacked, and select the BrowserExtension folder."),
            ("opera", "Opera", "Chromium", "opera://extensions",
                Path.Combine(roaming, "Opera Software", "Opera Stable"),
                "Open opera://extensions, enable Developer mode, click Load unpacked, and select the BrowserExtension folder."),
            ("opera-gx", "Opera GX", "Chromium", "opera://extensions",
                Path.Combine(roaming, "Opera Software", "Opera GX Stable"),
                "Open opera://extensions, enable Developer mode, click Load unpacked, and select the BrowserExtension folder."),
            ("firefox", "Mozilla Firefox", "Gecko", "about:debugging#/runtime/this-firefox",
                Path.Combine(roaming, "Mozilla", "Firefox", "Profiles"),
                "Open about:debugging, click This Firefox → Load Temporary Add-on, and choose manifest.json inside BrowserExtension.")
        ];

        return definitions.Select(d => new BrowserInstallInfo(
            Id: d.Id,
            Name: d.Name,
            Family: d.Family,
            Installed: Directory.Exists(d.Profile),
            ExtensionsPageUrl: d.Url,
            ProfilePath: d.Profile,
            InstallSteps: d.Steps)).ToList();
    }

    public static (bool Ok, string Message) StageAndRevealExtension()
    {
        var source = BundledExtensionDir;
        if (source is null)
        {
            return (false, "Browser extension is not included in this open-source build. Build with the blocking engine present to bundle it.");
        }

        try
        {
            Directory.CreateDirectory(ExtensionInstallDir);
            CopyDirectory(source, ExtensionInstallDir);
            if (OperatingSystem.IsWindows())
            {
                Process.Start(new ProcessStartInfo("explorer.exe", $"\"{ExtensionInstallDir}\"") { UseShellExecute = true });
            }
            return (true, $"Staged browser extension to {ExtensionInstallDir}");
        }
        catch (Exception ex)
        {
            return (false, ex.Message);
        }
    }

    private static void CopyDirectory(string sourceDir, string destDir)
    {
        Directory.CreateDirectory(destDir);
        foreach (var file in Directory.EnumerateFiles(sourceDir))
        {
            var dest = Path.Combine(destDir, Path.GetFileName(file));
            File.Copy(file, dest, overwrite: true);
        }
        foreach (var sub in Directory.EnumerateDirectories(sourceDir))
        {
            CopyDirectory(sub, Path.Combine(destDir, Path.GetFileName(sub)));
        }
    }
}

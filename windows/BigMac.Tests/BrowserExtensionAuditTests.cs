using BigMac.Core.Audit;
using BigMac.Core.Models;
using Xunit;

namespace BigMac.Tests;

public sealed class BrowserExtensionAuditTests
{
    [Fact]
    public void FlagsCookieHijackingAndObfuscatedEvalInChromiumExtension()
    {
        var root = Path.Combine(Path.GetTempPath(), $"bigmac-ext-{Guid.NewGuid():N}");
        var verDir = Path.Combine(root, "abcdefghijklmnop", "1.0.0");
        Directory.CreateDirectory(verDir);
        try
        {
            File.WriteAllText(Path.Combine(verDir, "manifest.json"), """
                {
                  "manifest_version": 3,
                  "name": "Suspicious Helper",
                  "version": "1.0.0",
                  "permissions": ["cookies", "debugger"],
                  "host_permissions": ["<all_urls>"]
                }
                """);
            File.WriteAllText(Path.Combine(verDir, "bg.js"), "eval(atob('YWxlcnQoMSk='));");

            var audit = new BrowserExtensionAudit();
            var items = audit.ScanChromiumExtensionsDir("Google Chrome", root);
            Assert.Single(items);
            Assert.Equal(RiskLevel.High, items[0].Severity);
            Assert.Contains(items[0].Signals, s => s.Contains("DevTools debugger"));
            Assert.Contains(items[0].Signals, s => s.Contains("cookies"));
            Assert.Contains(items[0].Signals, s => s.Contains("obfuscated JavaScript"));
        }
        finally
        {
            Directory.Delete(root, true);
        }
    }

    [Fact]
    public void FlagsNativeMessagingHostBridgingToPowerShell()
    {
        var tmp = Path.Combine(Path.GetTempPath(), $"nmh-{Guid.NewGuid():N}.json");
        try
        {
            File.WriteAllText(tmp, """{ "name": "com.bad.host", "path": "C:\\Windows\\System32\\WindowsPowerShell\\v1.0\\powershell.exe" }""");
            var item = BrowserExtensionAudit.InspectNativeMessagingManifest("Edge", "com.bad.host", tmp, systemWide: true);
            Assert.NotNull(item);
            Assert.Equal(RiskLevel.High, item!.Severity);
            Assert.Contains(item.Signals, s => s.Contains("interpreter"));
        }
        finally
        {
            if (File.Exists(tmp)) File.Delete(tmp);
        }
    }

    [Fact]
    public void ResolvesOperaAndOperaGxLocalizedNamesInsteadOfNestedDeveloperName()
    {
        var roaming = Path.Combine(Path.GetTempPath(), $"bigmac-opera-{Guid.NewGuid():N}");
        var operaExtVer = Path.Combine(roaming, "Opera Software", "Opera Stable", "Extensions", "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", "2.1_0");
        var gxExtVer = Path.Combine(roaming, "Opera Software", "Opera GX Stable", "Default", "Extensions", "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb", "1.4_0");
        Directory.CreateDirectory(Path.Combine(operaExtVer, "_locales", "en"));
        Directory.CreateDirectory(Path.Combine(gxExtVer, "_locales", "en_US"));

        try
        {
            File.WriteAllText(Path.Combine(operaExtVer, "manifest.json"), """
                {
                  "manifest_version": 3,
                  "developer": { "name": "Opera Software" },
                  "name": "__MSG_ext_display_name__",
                  "version": "2.1",
                  "permissions": ["cookies"],
                  "host_permissions": ["<all_urls>"]
                }
                """);
            File.WriteAllText(Path.Combine(operaExtVer, "_locales", "en", "messages.json"), """
                {
                  "ext_display_name": { "message": "Tab Organizer Helper" }
                }
                """);

            File.WriteAllText(Path.Combine(gxExtVer, "manifest.json"), """
                {
                  "manifest_version": 3,
                  "developer": { "name": "Opera Software" },
                  "name": "__MSG_gxTitle__",
                  "version": "1.4",
                  "permissions": ["storage"]
                }
                """);
            File.WriteAllText(Path.Combine(gxExtVer, "_locales", "en_US", "messages.json"), """
                {
                  "gxTitle": { "message": "Theme Companion" }
                }
                """);

            var audit = new BrowserExtensionAudit();
            var items = audit.Scan(localAppDataOverride: Path.Combine(roaming, "empty-local"), roamingAppDataOverride: roaming);

            Assert.Equal(2, items.Count);
            var operaItem = Assert.Single(items, i => i.ExtensionBrowser == "Opera");
            Assert.Equal("Tab Organizer Helper (Opera)", operaItem.Title);
            Assert.DoesNotContain("Opera Software", operaItem.Title);
            Assert.Equal(RiskLevel.High, operaItem.Severity);
            Assert.True(operaItem.ExtensionRemovable);

            var gxItem = Assert.Single(items, i => i.ExtensionBrowser == "Opera GX");
            Assert.Equal("Theme Companion (Opera GX)", gxItem.Title);
            Assert.DoesNotContain("Opera Software", gxItem.Title);
            Assert.True(gxItem.ExtensionRemovable);
        }
        finally
        {
            Directory.Delete(roaming, true);
        }
    }

    [Fact]
    public void GeneratesAccurateBrowserExtensionDeepLinkUrls()
    {
        Assert.Equal("chrome://extensions/?id=abc123", BrowserExtensionAudit.GetBrowserExtensionsUrl("Google Chrome", "abc123"));
        Assert.Equal("opera://extensions/?id=abc123", BrowserExtensionAudit.GetBrowserExtensionsUrl("Opera", "abc123"));
        Assert.Equal("opera://extensions/?id=abc123", BrowserExtensionAudit.GetBrowserExtensionsUrl("Opera GX", "abc123"));
        Assert.Equal("edge://extensions/?id=abc123", BrowserExtensionAudit.GetBrowserExtensionsUrl("Microsoft Edge", "abc123"));
        Assert.Equal("brave://extensions/?id=abc123", BrowserExtensionAudit.GetBrowserExtensionsUrl("Brave", "abc123"));
        Assert.Equal("about:addons", BrowserExtensionAudit.GetBrowserExtensionsUrl("Firefox", "addon@example.org"));
    }

    [Fact]
    public void RemovesNonSystemExtensionReversiblyAndRefusesSystemPaths()
    {
        var profile = Path.Combine(Path.GetTempPath(), $"bigmac-rmext-{Guid.NewGuid():N}");
        var extDir = Path.Combine(profile, "Extensions", "cccccccccccccccccccccccccccccccc");
        var settingsDir = Path.Combine(profile, "Local Extension Settings", "cccccccccccccccccccccccccccccccc");
        Directory.CreateDirectory(Path.Combine(extDir, "1.0.0"));
        Directory.CreateDirectory(settingsDir);
        File.WriteAllText(Path.Combine(extDir, "1.0.0", "manifest.json"), "{\"name\":\"Test\"}");
        File.WriteAllText(Path.Combine(settingsDir, "data.log"), "state");

        try
        {
            var okRes = BrowserExtensionAudit.RemoveExtensionToRecycleBin(
                "Opera",
                "cccccccccccccccccccccccccccccccc",
                extDir,
                dryRun: false);
            Assert.True(okRes.Ok);
            Assert.Equal(2, okRes.RemovedCount);
            Assert.False(Directory.Exists(extDir));
            Assert.False(Directory.Exists(settingsDir));

            // System/bundled path must be refused
            var sysRefusal = BrowserExtensionAudit.RemoveExtensionToRecycleBin(
                "Google Chrome",
                "sys1",
                @"C:\Program Files\Google\Chrome\Application\Extensions\sys1",
                dryRun: false);
            Assert.False(sysRefusal.Ok);

            // Arbitrary non-Extensions path must be refused
            var outsideRefusal = BrowserExtensionAudit.RemoveExtensionToRecycleBin(
                "Google Chrome",
                "ext1",
                profile,
                dryRun: false);
            Assert.False(outsideRefusal.Ok);
        }
        finally
        {
            if (Directory.Exists(profile))
                Directory.Delete(profile, true);
        }
    }
}

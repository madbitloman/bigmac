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
}

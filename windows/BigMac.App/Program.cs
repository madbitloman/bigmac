using Avalonia;
using BigMac.Core.AdBlock;
using BigMac.Core.Audit;
using BigMac.Core.Network;
using BigMac.Core.Security;

namespace BigMac.App;

internal static class Program
{
    [STAThread]
    public static int Main(string[] args)
    {
        for (int i = 0; i < args.Length; i++)
        {
            if (args[i] == "--selftest")
                return RunSelfTest();

            if (args[i] == "--demo")
                App.DemoMode = true;

            if (args[i] == "--snapshot" && i + 1 < args.Length)
            {
                App.SnapshotDir = args[++i];
                if (i + 1 < args.Length && args[i + 1] == "demo")
                {
                    App.DemoMode = true;
                    i++;
                }
            }
        }

        BuildAvaloniaApp().StartWithClassicDesktopLifetime(args);
        return 0;
    }

    public static AppBuilder BuildAvaloniaApp() =>
        AppBuilder.Configure<App>()
            .UsePlatformDetect()
            .WithInterFont()
            .LogToTrace();

    private static int RunSelfTest()
    {
        int passed = 0;
        void Check(bool cond, string name)
        {
            if (!cond)
            {
                Console.Error.WriteLine($"FAIL: {name}");
                Environment.Exit(1);
            }
            passed++;
        }

        Check(!PathSafety.IsSafeToTrash(@"C:\Windows\System32\cmd.exe", out _), "Refuses System32");
        Check(!PathSafety.IsSafeToTrash(@"C:\Program Files\App", out _), "Refuses Program Files");
        Check(!PathSafety.IsSafeToTrash(@"\\server\share\file.txt", out _), "Refuses UNC paths");
        Check(PathSafety.IsSafeToTrash(@"C:\Users\Alex\AppData\Local\Temp\cache.tmp", out _, @"C:\Users\Alex"), "Allows User Temp file");

        var inverted = $"127.0.0.1 localhost\n{HostsBlocker.EndMarker}\nkeep.me\n{HostsBlocker.BeginMarker}\n0.0.0.0 ad.test\n{HostsBlocker.EndMarker}\n";
        var cleaned = HostsBlocker.RemoveMarkedBlock(inverted);
        Check(cleaned.Contains("127.0.0.1 localhost") && cleaned.Contains("keep.me") && !cleaned.Contains("ad.test"), "Hosts inverted marker recovery");

        Check(HostsBlocker.BuildBlock(["ads.example.com"], ["example.com"]) == string.Empty, "Hosts empty block returns empty string");
        Check(TrafficFilter.TryValidateRuleTarget(Core.Models.TrafficRuleKind.IpOrCidr, "185.220.101.0/24", out _, out _), "Validates CIDR");
        Check(!TrafficFilter.TryValidateRuleTarget(Core.Models.TrafficRuleKind.IpOrCidr, "127.0.0.1", out _, out _), "Refuses loopback block");

        var sampleSecret = @"C:\Users\Alex\key " + "ASIA" + "IOSFODNN7EXAMPLE " + "github_pat" + "_1234567890123456789012 " + "xoxb" + "-123456789012-abc";
        var scrubbed = Redact.Scrub(sampleSecret);
        Check(!scrubbed.Contains("Alex") && !scrubbed.Contains("ASIA") && !scrubbed.Contains("github_pat_") && !scrubbed.Contains("xoxb-"), "Redact scrubs STS/GH/Slack/User");

        var toml = "[mcp_servers.\"corp.mcp\"] # inline comment\ncommand = \"cmd.exe\" # raw shell\nargs = [\"/c\", \"run#1\"]\n";
        var parsed = AgentDefenseAudit.ParseTomlMcpServers(toml, "config.toml");
        Check(parsed.Count == 1 && parsed[0].Name == "corp.mcp" && parsed[0].Command == "cmd.exe" && parsed[0].Args.Contains("run#1"), "Tear-hardened TOML parser");

        Console.WriteLine($"ALL PASSED ({passed} checks)");
        return 0;
    }
}

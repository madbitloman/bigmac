using BigMac.Core.Cleaner;
using BigMac.Core.Models;

namespace BigMac.Core.SystemInfo;

/// <summary>
/// Realistic Windows 11 demo dataset used by `--snapshot <dir> demo` and visual verification
/// so screenshots never expose real host files or credentials.
/// </summary>
public static class DemoData
{
    public static SystemMetrics Metrics => new(
        HostName: "NOSTROMO-WIN11",
        OsVersion: "Microsoft Windows 11 Pro 24H2 (x64)",
        CpuPercent: 18.4,
        MemoryUsedBytes: 14L * 1024 * 1024 * 1024,
        MemoryTotalBytes: 32L * 1024 * 1024 * 1024,
        DiskFreeBytes: 312L * 1024 * 1024 * 1024,
        DiskTotalBytes: 1000L * 1024 * 1024 * 1024,
        SystemDriveLabel: @"C:\");

    public static IReadOnlyList<CleanCategorySummary> CleanCategories => JunkScanner.GroupCategories(
    [
        new CleanItem("d1", "Chrome Cache_Data", @"C:\Users\Alex\AppData\Local\Google\Chrome\User Data\Default\Cache\Cache_Data",
            CleanCategoryKind.BrowserCaches, 2_480_000_000, true),
        new CleanItem("d2", "Edge Code Cache", @"C:\Users\Alex\AppData\Local\Microsoft\Edge\User Data\Default\Code Cache",
            CleanCategoryKind.BrowserCaches, 910_000_000, true),
        new CleanItem("d3", "npm-cache", @"C:\Users\Alex\AppData\Local\npm-cache",
            CleanCategoryKind.PackageManagers, 3_620_000_000, true, IsDev: true),
        new CleanItem("d4", "NuGet v3-cache", @"C:\Users\Alex\AppData\Local\NuGet\v3-cache",
            CleanCategoryKind.PackageManagers, 1_840_000_000, true, IsDev: true),
        new CleanItem("d5", "pip Cache", @"C:\Users\Alex\AppData\Local\pip\Cache",
            CleanCategoryKind.PackageManagers, 1_220_000_000, true, IsDev: true),
        new CleanItem("d5b", "HuggingFace hub cache", @"C:\Users\Alex\.cache\huggingface\hub",
            CleanCategoryKind.PackageManagers, 6_400_000_000, false, "Large ML model weights — slow to re-download", IsDev: true),
        new CleanItem("d5c", "Docker build cache", "docker:/build-cache",
            CleanCategoryKind.Docker, 4_250_000_000, true, "Reclaimable BuildKit cache (ctx=desktop-linux)", IsDev: true,
            ActionKind: CleanActionKind.DockerBuildCache, ActionTargetId: "build-cache", DockerContext: "desktop-linux"),
        new CleanItem("d5d", "Docker Desktop ext4.vhdx", @"C:\Users\Alex\AppData\Local\Docker\wsl\data\ext4.vhdx",
            CleanCategoryKind.Docker, 24_800_000_000, false, "Inspection-only: compact inside Docker Desktop", IsDev: true,
            BlockedReason: "Inspection-only — compact or reset inside Docker Desktop", ActionKind: CleanActionKind.VmDiskInspectionOnly),
        new CleanItem("d5e", "api-experiment-wt", @"C:\Users\Alex\Projects\api-experiment-wt",
            CleanCategoryKind.GitWorktrees, 412_000_000, false, "Git worktree of api (feat/v2) · clean", IsDirectory: true, IsDev: true,
            ActionKind: CleanActionKind.GitWorktree, RepoRoot: @"C:\Users\Alex\Projects\api", WorktreeState: GitWorktreeState.Clean),
        new CleanItem("d6", "Installers & Temp (User Temp)", @"C:\Users\Alex\AppData\Local\Temp\BigInstaller_2026",
            CleanCategoryKind.TempFiles, 4_150_000_000, true),
        new CleanItem("d7", "NVIDIA DXCache", @"C:\Users\Alex\AppData\Local\NVIDIA\DXCache",
            CleanCategoryKind.CrashDumpsAndLogs, 1_450_000_000, true),
        new CleanItem("d8", "Windows CrashDumps", @"C:\Users\Alex\AppData\Local\CrashDumps",
            CleanCategoryKind.CrashDumpsAndLogs, 640_000_000, true),
        new CleanItem("d9", "ubuntu-24.04-desktop-amd64.iso", @"C:\Users\Alex\Downloads\ubuntu-24.04-desktop-amd64.iso",
            CleanCategoryKind.OldDownloads, 5_900_000_000, false, "Downloaded 142 days ago"),
        new CleanItem("d10", "screen-capture-demo-4k.mov", @"C:\Users\Alex\Videos\screen-capture-demo-4k.mov",
            CleanCategoryKind.LargeFiles, 8_400_000_000, false, "Large personal file — verify before moving to Recycle Bin")
    ]);

    public static IReadOnlyList<DuplicateGroup> Duplicates =>
    [
        new DuplicateGroup(
            Sha256: "9b74c9897bac770ffc029102a200c5de",
            FileSizeBytes: 842_000_000,
            Files:
            [
                new DuplicateFileEntry(@"C:\Users\Alex\Videos\launch-cut-final.mp4", @"C:\Users\Alex\Videos", "launch-cut-final.mp4", DateTimeOffset.UtcNow.AddDays(-14), true),
                new DuplicateFileEntry(@"C:\Users\Alex\Downloads\launch-cut-final (1).mp4", @"C:\Users\Alex\Downloads", "launch-cut-final (1).mp4", DateTimeOffset.UtcNow.AddDays(-12), false),
                new DuplicateFileEntry(@"C:\Users\Alex\Desktop\backup\launch-cut-final.mp4", @"C:\Users\Alex\Desktop\backup", "launch-cut-final.mp4", DateTimeOffset.UtcNow.AddDays(-5), false)
            ]),
        new DuplicateGroup(
            Sha256: "4e07408562bedb8b60ce05c1decfe3ad",
            FileSizeBytes: 315_000_000,
            Files:
            [
                new DuplicateFileEntry(@"C:\Users\Alex\Documents\dataset-q4.parquet", @"C:\Users\Alex\Documents", "dataset-q4.parquet", DateTimeOffset.UtcNow.AddDays(-40), true),
                new DuplicateFileEntry(@"C:\Users\Alex\Downloads\dataset-q4.parquet", @"C:\Users\Alex\Downloads", "dataset-q4.parquet", DateTimeOffset.UtcNow.AddDays(-39), false)
            ])
    ];

    public static IReadOnlyList<InstalledApp> Apps =>
    [
        new InstalledApp("a1", "Visual Studio Code", "Microsoft Corporation", "1.99.2", @"C:\Users\Alex\AppData\Local\Programs\Microsoft VS Code",
            "unins000.exe", 492_000_000, DateTimeOffset.UtcNow.AddDays(-90),
            [@"C:\Users\Alex\AppData\Roaming\Code\Cache"], 240_000_000),
        new InstalledApp("a2", "Docker Desktop", "Docker Inc.", "4.38.0", @"C:\Program Files\Docker\Docker",
            "Docker Desktop Installer.exe uninstall", 2_850_000_000, DateTimeOffset.UtcNow.AddDays(-120),
            [@"C:\Users\Alex\AppData\Local\Docker"], 1_620_000_000),
        new InstalledApp("a3", "Blender 5.1", "Blender Foundation", "5.1.1", @"C:\Program Files\Blender Foundation\Blender 5.1",
            "msiexec /x {BLENDER}", 1_140_000_000, DateTimeOffset.UtcNow.AddDays(-20),
            [], 0),
        new InstalledApp("a4", "Legacy Screen Recorder", "OldSoft Ltd", "2.1.0", @"C:\Program Files (x86)\LegacyRecorder",
            "unins000.exe", 380_000_000, DateTimeOffset.UtcNow.AddDays(-310),
            [@"C:\Users\Alex\AppData\Local\LegacyRecorder"], 920_000_000)
    ];

    public static IReadOnlyList<ConnectionEntry> Connections =>
    [
        new ConnectionEntry("c1", "TCP", 14820, "helper_upd.exe", @"C:\Users\Alex\AppData\Local\Temp\helper_upd.exe",
            "192.168.1.44", 54112, "185.220.101.42", 4444, "ESTABLISHED", "Unsigned (temp/download)", RiskLevel.High,
            ["running from Temp, Downloads, or Public folder", "remote port 4444 commonly associated with C2 / reverse shells"]),
        new ConnectionEntry("c2", "TCP", 9320, "powershell.exe", @"C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe",
            "192.168.1.44", 53890, "104.21.48.19", 443, "ESTABLISHED", "Microsoft Windows", RiskLevel.Medium,
            ["scripting/LOLBin process (powershell) making external connection"]),
        new ConnectionEntry("c3", "TCP", 4120, "chrome.exe", @"C:\Program Files\Google\Chrome\Application\chrome.exe",
            "192.168.1.44", 53402, "142.250.190.78", 443, "ESTABLISHED", "Google LLC", RiskLevel.None, []),
        new ConnectionEntry("c4", "TCP", 6212, "Code.exe", @"C:\Users\Alex\AppData\Local\Programs\Microsoft VS Code\Code.exe",
            "192.168.1.44", 53418, "140.82.113.4", 443, "ESTABLISHED", "Microsoft Corporation", RiskLevel.None, []),
        new ConnectionEntry("c5", "TCP", 1844, "node.exe", @"C:\Program Files\nodejs\node.exe",
            "0.0.0.0", 3000, "0.0.0.0", 0, "LISTENING", "Node.js Foundation", RiskLevel.Low,
            ["listening on all network interfaces"])
    ];

    public static AuditReport SecurityReport => new(
        Timestamp: DateTimeOffset.UtcNow,
        Posture:
        [
            new PostureCheck("Defender", "Active", true, "Real-time protection enabled"),
            new PostureCheck("UAC", "Enabled", true, "User Account Control prompts before elevation"),
            new PostureCheck("Firewall", "On", true, "Private & Public Windows Firewall profiles active"),
            new PostureCheck("SmartScreen", "On", true, "Checks downloaded apps and installers")
        ],
        Items:
        [
            new AuditItem("s1", AuditKind.AgentDefense, "MCP server: shell-helper (Cursor)",
                "cmd.exe /c ...", RiskLevel.High, false, @"C:\Users\Alex\.cursor\mcp.json",
                ["MCP server invokes a raw shell interpreter", "known technique: Untrusted or shell-injecting AI/MCP server tool configuration (ATT&CK T1195)"],
                ["client: Cursor", "command: cmd.exe /c start-agent.bat"],
                "Remove raw shell MCP servers or replace with pinned local executables."),
            new AuditItem("s2", AuditKind.Browser, "Coupon Clipper Pro (Google Chrome)",
                "Extension with access to all websites", RiskLevel.High, false,
                @"C:\Users\Alex\AppData\Local\Google\Chrome\User Data\Default\Extensions\aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\1.0.0\manifest.json",
                ["reads all browser cookies via extension API (session hijacking capability)", "known technique: Browser extension with session-cookie hijacking capability (ATT&CK T1539)"],
                ["browser: Google Chrome", "host access: all websites", "powerful permissions: cookies, webRequest"],
                "Remove from chrome://extensions immediately.",
                ExtensionBrowser: "Google Chrome",
                ExtensionId: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
                ExtensionRemovePath: @"C:\Users\Alex\AppData\Local\Google\Chrome\User Data\Default\Extensions\aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
                ExtensionRemovable: true),
            new AuditItem("s2b", AuditKind.Process, "helper_upd.exe (PID 14820)",
                @"C:\Users\Alex\AppData\Local\Temp\helper_upd.exe", RiskLevel.High, false,
                @"C:\Users\Alex\AppData\Local\Temp\helper_upd.exe",
                ["running binary from Temp, Downloads, or Public folder"],
                ["pid: 14820", @"path: C:\Users\Alex\AppData\Local\Temp\helper_upd.exe"],
                "Isolate (pause) to inspect safely or terminate if unrecognized.",
                ProcessId: 14820),
            new AuditItem("s3", AuditKind.Persistence, "UpdaterTask",
                @"HKCU\SOFTWARE\Microsoft\Windows\CurrentVersion\Run", RiskLevel.High, false,
                @"HKCU\SOFTWARE\Microsoft\Windows\CurrentVersion\Run\UpdaterTask",
                ["starts an executable from Temp, Downloads, or Public folder", "known technique: Registry Run/RunOnce or startup item executes from Temp, Downloads, or Public folder (ATT&CK T1547.001)"],
                [@"command: C:\Users\Alex\AppData\Local\Temp\helper_upd.exe --silent"],
                "Inspect binary and remove the Run key if unrecognized."),
            new AuditItem("s4", AuditKind.AgentDefense, "Static AWS credentials file",
                @"C:\Users\Alex\.aws\credentials", RiskLevel.Medium, false, @"C:\Users\Alex\.aws\credentials",
                ["static AWS access keys stored in plaintext on disk", "known technique: Static plaintext credentials or overly broad key permissions on disk (ATT&CK T1552.001)"],
                [@"file: C:\Users\Alex\.aws\credentials"],
                "Switch to AWS SSO short-lived credentials."),
            new AuditItem("s5", AuditKind.RemoteAccess, "Remote Desktop (RDP) Enabled",
                "Accepting incoming RDP connections", RiskLevel.Medium, false,
                @"HKLM\SYSTEM\CurrentControlSet\Control\Terminal Server",
                ["RDP enabled on port 3389", "known technique: Unattended remote control software or exposed RDP service (ATT&CK T1219)"],
                ["RDP enabled on port 3389 (fDenyTSConnections = 0)"],
                "Disable RDP in Windows Settings if not needed."),
            new AuditItem("s6", AuditKind.Persistence, "OneDrive",
                @"HKCU\SOFTWARE\Microsoft\Windows\CurrentVersion\Run", RiskLevel.None, true,
                @"HKCU\SOFTWARE\Microsoft\Windows\CurrentVersion\Run\OneDrive",
                [], [@"command: C:\Program Files\Microsoft OneDrive\OneDrive.exe /background"])
        ]);

    public static IReadOnlyList<BrowserInstallInfo> Browsers =>
    [
        new BrowserInstallInfo("chrome", "Google Chrome", "Chromium", true, "chrome://extensions",
            @"C:\Users\Alex\AppData\Local\Google\Chrome\User Data",
            "Open chrome://extensions, enable Developer mode, click Load unpacked, and select BrowserExtension."),
        new BrowserInstallInfo("edge", "Microsoft Edge", "Chromium", true, "edge://extensions",
            @"C:\Users\Alex\AppData\Local\Microsoft\Edge\User Data",
            "Open edge://extensions, enable Developer mode, click Load unpacked, and select BrowserExtension."),
        new BrowserInstallInfo("brave", "Brave Browser", "Chromium", true, "brave://extensions",
            @"C:\Users\Alex\AppData\Local\BraveSoftware\Brave-Browser\User Data",
            "Open brave://extensions, enable Developer mode, click Load unpacked, and select BrowserExtension."),
        new BrowserInstallInfo("firefox", "Mozilla Firefox", "Gecko", true, "about:debugging#/runtime/this-firefox",
            @"C:\Users\Alex\AppData\Roaming\Mozilla\Firefox\Profiles",
            "Open about:debugging, click This Firefox → Load Temporary Add-on, and choose manifest.json.")
    ];
}

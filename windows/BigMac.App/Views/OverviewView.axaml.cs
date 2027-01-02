using Avalonia.Controls;
using Avalonia.Interactivity;
using BigMac.App.ViewModels;
using BigMac.Core.Models;

namespace BigMac.App.Views;

public partial class OverviewView : UserControl
{
    private readonly MainViewModel _vm;

    public OverviewView() : this(new MainViewModel()) { }

    public OverviewView(MainViewModel vm)
    {
        InitializeComponent();
        _vm = vm;
        _vm.PropertyChanged += (_, _) => Refresh();
        Refresh();
    }

    private void Refresh()
    {
        var m = _vm.Metrics;
        HostSubtitle.Text = $"{m.HostName} · {m.OsVersion}";
        CpuFigure.Text = $"{m.CpuPercent:0.0}%";
        CpuBar.Value = m.CpuPercent;

        MemFigure.Text = ByteFormat.Format(m.MemoryUsedBytes);
        MemBar.Value = m.MemoryPercent;
        MemDetail.Text = $"{ByteFormat.Format(m.MemoryUsedBytes)} of {ByteFormat.Format(m.MemoryTotalBytes)} ({m.MemoryPercent:0}%)";

        DiskLabel.Text = $"DISK ({m.SystemDriveLabel})";
        DiskFigure.Text = $"{ByteFormat.Format(m.DiskFreeBytes)} free";
        DiskBar.Value = m.DiskUsedPercent;
        DiskDetail.Text = $"{m.DiskUsedPercent:0}% used of {ByteFormat.Format(m.DiskTotalBytes)}";

        CleanSummary.Text = _vm.CleanItems.Count > 0
            ? $"{ByteFormat.Format(_vm.TotalReclaimableBytes)} reclaimable across {_vm.CleanItems.Count} item(s)"
            : "Temp files, browser caches, npm/pip/NuGet, crash dumps, old downloads";

        SecuritySummary.Text = _vm.AuditReport is { } r
            ? $"{r.FlaggedCount} flagged ({r.HighCount} high, {r.MediumCount} medium) · MITRE ATT&CK + ARTEX defense"
            : "Registry Run keys, Scheduled Tasks, Defender posture, extensions & ARTEX";

        DuplicatesSummary.Text = _vm.DuplicateGroups.Count > 0
            ? $"{_vm.DuplicateGroups.Count} groups · {ByteFormat.Format(_vm.DuplicateReclaimableBytes)} reclaimable"
            : "Byte-identical SHA-256 verification; always keeps one copy";

        NetworkSummary.Text = _vm.Connections.Count > 0
            ? $"{_vm.Connections.Count} sockets · {_vm.TrafficRules.Count} active firewall/hosts rule(s)"
            : "Inspect active TCP/UDP sockets and block IPs or domains via Firewall";

        AppsSummary.Text = _vm.InstalledApps.Count > 0
            ? $"{_vm.InstalledApps.Count} installed apps · {ByteFormat.Format(_vm.InstalledApps.Sum(a => a.LeftoverBytes))} leftovers"
            : "Registry apps, sizes, official uninstallers, and AppData leftovers";

        AdBlockSummary.Text = _vm.HostsStatus.Enabled
            ? $"Hosts blocker active ({_vm.HostsStatus.BlockedDomainCount:N0} domains) · {_vm.Browsers.Count(b => b.Installed)} browser(s) detected"
            : $"System-wide hosts list ready · {_vm.Browsers.Count(b => b.Installed)} browser(s) detected";
    }

    private void OnRefreshClick(object? sender, RoutedEventArgs e) => _vm.RefreshMetrics();
    private void OnGoClean(object? sender, RoutedEventArgs e) => _vm.SelectedPane = "clean";
    private void OnGoSecurity(object? sender, RoutedEventArgs e) => _vm.SelectedPane = "security";
    private void OnGoDuplicates(object? sender, RoutedEventArgs e) => _vm.SelectedPane = "duplicates";
    private void OnGoNetwork(object? sender, RoutedEventArgs e) => _vm.SelectedPane = "network";
    private void OnGoApps(object? sender, RoutedEventArgs e) => _vm.SelectedPane = "apps";
    private void OnGoAdBlock(object? sender, RoutedEventArgs e) => _vm.SelectedPane = "adblock";
}

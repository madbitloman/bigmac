using System.Collections.ObjectModel;
using Avalonia.Threading;
using BigMac.Core.AdBlock;
using BigMac.Core.Audit;
using BigMac.Core.Cleaner;
using BigMac.Core.Models;
using BigMac.Core.Network;
using BigMac.Core.Security;
using BigMac.Core.SystemInfo;

namespace BigMac.App.ViewModels;

public sealed class SelectableCleanItem : ObservableObject
{
    private bool _isSelected;
    public CleanItem Item { get; }

    public SelectableCleanItem(CleanItem item, bool selected = false)
    {
        Item = item;
        _isSelected = !item.IsBlocked && selected;
    }

    public bool IsSelectable => !Item.IsBlocked;

    public bool IsSelected
    {
        get => _isSelected;
        set
        {
            if (Item.IsBlocked && value) return;
            SetProperty(ref _isSelected, value);
        }
    }

    public string SizeFormatted => ByteFormat.Format(Item.SizeBytes);

    public string BadgeText =>
        Item.IsBlocked ? "Blocked" :
        Item.WorktreeState == GitWorktreeState.Dirty ? "Dirty" :
        Item.IsSafe ? "Safe" : "Review";
}

public sealed class MainViewModel : ObservableObject, IDisposable
{
    private readonly SystemMonitor _systemMonitor = new();
    private readonly JunkScanner _junkScanner = new();
    private readonly DuplicateFinder _duplicateFinder = new();
    private readonly AppScanner _appScanner = new();
    private readonly ConnectionMonitor _connectionMonitor = new();
    private readonly HostAudit _hostAudit = new();
    private readonly AiTriageClient _aiTriage = new();
    private readonly HoneypotServer _honeypot = new();
    private readonly HashSet<int> _suspendedPids = [];

    private string _selectedPane = "overview";
    private SystemMetrics _metrics;
    private bool _isBusy;
    private string _statusMessage = "Ready — runs locally, on demand.";
    private string _cleanFilter = "all"; // all, dev, safe, review, selected
    private string _cleanSearch = string.Empty;
    private string _networkFilter = "all"; // all, flagged
    private string _auditFilter = "flagged"; // flagged, all, browser, artex
    private bool _purgeBannerVisible;
    private string _purgeBannerHeadline = string.Empty;
    private string _purgeBannerDetail = string.Empty;
    private int _purgeBannerSequence;
    private int _purgeBannerVariant;
    private int _nextPurgeVariant;
    private HostsBlockStatus _hostsStatus;
    private AuditReport? _auditReport;
    private string? _aiTriageOutput;
    private bool _isLiveNetwork;

    public AppSettings Settings { get; }
    public bool DemoMode { get; }

    public ObservableCollection<CleanCategorySummary> CleanCategories { get; } = [];
    public ObservableCollection<SelectableCleanItem> CleanItems { get; } = [];
    public ObservableCollection<DuplicateGroup> DuplicateGroups { get; } = [];
    public ObservableCollection<InstalledApp> InstalledApps { get; } = [];
    public ObservableCollection<BrowserInstallInfo> Browsers { get; } = [];
    public ObservableCollection<string> AllowedDomains { get; } = [];
    public ObservableCollection<ConnectionEntry> Connections { get; } = [];
    public ObservableCollection<TrafficRule> TrafficRules { get; } = [];
    public ObservableCollection<HoneypotProbe> HoneypotProbes { get; } = [];

    public MainViewModel(bool demoMode = false)
    {
        DemoMode = demoMode;
        Settings = SettingsStore.Load();
        foreach (var d in Settings.AllowedDomains) AllowedDomains.Add(d);
        foreach (var r in Settings.TrafficRules) TrafficRules.Add(r);

        _honeypot.ProbeTrapped += OnHoneypotProbeTrapped;

        if (demoMode)
        {
            _metrics = DemoData.Metrics;
            LoadCleanResults(DemoData.CleanCategories);
            foreach (var d in DemoData.Duplicates) DuplicateGroups.Add(d);
            foreach (var a in DemoData.Apps) InstalledApps.Add(a);
            foreach (var b in DemoData.Browsers) Browsers.Add(b);
            foreach (var c in DemoData.Connections) Connections.Add(c);
            _auditReport = DemoData.SecurityReport;
            _hostsStatus = new HostsBlockStatus(true, 78_412, @"C:\Windows\System32\drivers\etc\hosts", AllowedDomains.Count, true);
            if (TrafficRules.Count == 0)
            {
                TrafficRules.Add(new TrafficRule("demo-r1", TrafficRuleKind.IpOrCidr, "185.220.101.42", "Inbound + Outbound", "Suspicious C2 port 4444", DateTimeOffset.UtcNow));
                TrafficRules.Add(new TrafficRule("demo-r2", TrafficRuleKind.Domain, "telemetry.bad-sdk.example", "Hosts sinkhole", "Blocked adware telemetry", DateTimeOffset.UtcNow));
            }
        }
        else
        {
            _metrics = _systemMonitor.Sample();
            foreach (var b in BrowserExtensionHelper.DetectBrowsers()) Browsers.Add(b);
            _hostsStatus = HostsBlocker.InspectStatus(allowlistCount: AllowedDomains.Count);
        }
    }

    public void Dispose()
    {
        _honeypot.ProbeTrapped -= OnHoneypotProbeTrapped;
        _honeypot.Dispose();
    }

    public string SelectedPane
    {
        get => _selectedPane;
        set => SetProperty(ref _selectedPane, value);
    }

    public SystemMetrics Metrics
    {
        get => _metrics;
        set => SetProperty(ref _metrics, value);
    }

    public bool IsBusy
    {
        get => _isBusy;
        set => SetProperty(ref _isBusy, value);
    }

    public string StatusMessage
    {
        get => _statusMessage;
        set => SetProperty(ref _statusMessage, value);
    }

    public string CleanFilter
    {
        get => _cleanFilter;
        set { if (SetProperty(ref _cleanFilter, value)) OnPropertyChanged(nameof(FilteredCleanItems)); }
    }

    public string CleanSearch
    {
        get => _cleanSearch;
        set { if (SetProperty(ref _cleanSearch, value)) OnPropertyChanged(nameof(FilteredCleanItems)); }
    }

    public string NetworkFilter
    {
        get => _networkFilter;
        set { if (SetProperty(ref _networkFilter, value)) OnPropertyChanged(nameof(FilteredConnections)); }
    }

    public string AuditFilter
    {
        get => _auditFilter;
        set { if (SetProperty(ref _auditFilter, value)) OnPropertyChanged(nameof(FilteredAuditItems)); }
    }

    public bool IsLiveNetwork
    {
        get => _isLiveNetwork;
        set => SetProperty(ref _isLiveNetwork, value);
    }

    public HostsBlockStatus HostsStatus
    {
        get => _hostsStatus;
        set => SetProperty(ref _hostsStatus, value);
    }

    public AuditReport? AuditReport
    {
        get => _auditReport;
        set
        {
            if (SetProperty(ref _auditReport, value))
            {
                OnPropertyChanged(nameof(FilteredAuditItems));
                OnPropertyChanged(nameof(SecurityBadgeText));
            }
        }
    }

    public string? AiTriageOutput
    {
        get => _aiTriageOutput;
        set => SetProperty(ref _aiTriageOutput, value);
    }

    public bool PurgeBannerVisible
    {
        get => _purgeBannerVisible;
        set => SetProperty(ref _purgeBannerVisible, value);
    }

    public string PurgeBannerHeadline
    {
        get => _purgeBannerHeadline;
        set => SetProperty(ref _purgeBannerHeadline, value);
    }

    public string PurgeBannerDetail
    {
        get => _purgeBannerDetail;
        set => SetProperty(ref _purgeBannerDetail, value);
    }

    public int PurgeBannerSequence
    {
        get => _purgeBannerSequence;
        set => SetProperty(ref _purgeBannerSequence, value);
    }

    public int PurgeBannerVariant
    {
        get => _purgeBannerVariant;
        private set => SetProperty(ref _purgeBannerVariant, value);
    }

    // Impossible-Tetris MCP Honeypot state
    public bool HoneypotRunning => _honeypot.IsRunning;
    public int HoneypotPort => _honeypot.BoundPort;
    public string HoneypotEndpointUrl => _honeypot.EndpointUrl;
    public int HoneypotProbesCount => HoneypotProbes.Count;
    public long HoneypotTokensBurned => _honeypot.TotalTokensBurned;

    // Computed summaries (excluding inspection-only blocked VM disks from Reclaimable totals)
    public long TotalReclaimableBytes => CleanItems.Where(i => !i.Item.IsBlocked).Sum(i => i.Item.SizeBytes);
    public long SelectedCleanBytes => CleanItems.Where(i => i.IsSelected && !i.Item.IsBlocked).Sum(i => i.Item.SizeBytes);
    public int SelectedCleanCount => CleanItems.Count(i => i.IsSelected && !i.Item.IsBlocked);
    public string CleanBadgeText => TotalReclaimableBytes > 0 ? ByteFormat.Format(TotalReclaimableBytes) : "";
    public string SecurityBadgeText => AuditReport is { FlaggedCount: > 0 } r ? $"{r.FlaggedCount}" : "";
    public long DuplicateReclaimableBytes => DuplicateGroups.Sum(g => g.ReclaimableBytes);

    public IReadOnlyList<SelectableCleanItem> FilteredCleanItems
    {
        get
        {
            IEnumerable<SelectableCleanItem> q = CleanItems;
            q = CleanFilter switch
            {
                "dev" => q.Where(x => x.Item.IsDevItem),
                "safe" => q.Where(x => x.Item.IsSafe && !x.Item.IsBlocked),
                "review" => q.Where(x => !x.Item.IsSafe || x.Item.IsBlocked),
                "selected" => q.Where(x => x.IsSelected),
                _ => q
            };
            if (!string.IsNullOrWhiteSpace(CleanSearch))
            {
                q = q.Where(x => x.Item.Name.Contains(CleanSearch, StringComparison.OrdinalIgnoreCase) ||
                                 x.Item.Path.Contains(CleanSearch, StringComparison.OrdinalIgnoreCase) ||
                                 (x.Item.CautionNote?.Contains(CleanSearch, StringComparison.OrdinalIgnoreCase) ?? false));
            }
            return q.ToList();
        }
    }

    public IReadOnlyList<ConnectionEntry> FilteredConnections =>
        NetworkFilter == "flagged"
            ? Connections.Where(c => c.Risk >= RiskLevel.Low).ToList()
            : Connections.ToList();

    public IReadOnlyList<AuditItem> FilteredAuditItems
    {
        get
        {
            if (AuditReport is null) return [];
            IEnumerable<AuditItem> q = AuditReport.Items;
            q = AuditFilter switch
            {
                "flagged" => q.Where(i => !i.Routine && i.Severity >= RiskLevel.Low),
                "browser" => q.Where(i => i.Kind == AuditKind.Browser),
                "artex" => q.Where(i => i.Kind == AuditKind.AgentDefense),
                _ => q
            };
            return q.ToList();
        }
    }

    public void RefreshMetrics()
    {
        if (!DemoMode)
            Metrics = _systemMonitor.Sample();
    }

    public void TriggerPurgeSweep(string headline, string detail)
    {
        PurgeBannerVariant = _nextPurgeVariant;
        _nextPurgeVariant = (_nextPurgeVariant + 1) % 3;
        PurgeBannerHeadline = headline;
        PurgeBannerDetail = detail;
        PurgeBannerVisible = true;
        PurgeBannerSequence++;
    }

    public void DismissPurgeSweep() => PurgeBannerVisible = false;

    public async Task ScanCleanAsync()
    {
        IsBusy = true;
        StatusMessage = "Scanning Windows caches, developer tools, Docker, and Git worktrees...";
        try
        {
            var progress = new Progress<string>(msg => StatusMessage = msg);
            var cats = await _junkScanner.ScanAsync(progress: progress);
            LoadCleanResults(cats);
            // Clean top area: no redundant scan-count banner on normal completion
            StatusMessage = "Ready — runs locally, on demand.";
        }
        catch (Exception ex)
        {
            StatusMessage = $"Scan failed: {ex.Message}";
        }
        finally { IsBusy = false; }
    }

    private void LoadCleanResults(IReadOnlyList<CleanCategorySummary> cats)
    {
        CleanCategories.Clear();
        CleanItems.Clear();
        foreach (var c in cats)
        {
            CleanCategories.Add(c);
            foreach (var item in c.Items)
            {
                var selectable = new SelectableCleanItem(item, selected: item.IsSafe && !item.IsBlocked);
                selectable.PropertyChanged += (_, _) => NotifyCleanTotals();
                CleanItems.Add(selectable);
            }
        }
        NotifyCleanTotals();
    }

    public void SelectSafeCleanItems()
    {
        foreach (var x in CleanItems) x.IsSelected = x.Item.IsSafe && !x.Item.IsBlocked;
        NotifyCleanTotals();
    }

    public void ClearCleanSelection()
    {
        foreach (var x in CleanItems) x.IsSelected = false;
        NotifyCleanTotals();
    }

    public void NotifyCleanTotals()
    {
        OnPropertyChanged(nameof(TotalReclaimableBytes));
        OnPropertyChanged(nameof(SelectedCleanBytes));
        OnPropertyChanged(nameof(SelectedCleanCount));
        OnPropertyChanged(nameof(CleanBadgeText));
        OnPropertyChanged(nameof(FilteredCleanItems));
    }

    public async Task TrashSelectedCleanItemsAsync()
    {
        var chosen = CleanItems.Where(x => x.IsSelected && !x.Item.IsBlocked).ToList();
        if (chosen.Count == 0) return;

        IsBusy = true;
        try
        {
            var outcome = await Task.Run(() =>
                JunkScanner.ExecuteCleanItems(chosen.Select(x => x.Item), dryRun: DemoMode));

            foreach (var x in chosen)
            {
                if (!outcome.Failures.Any(f => f.StartsWith(x.Item.Path, StringComparison.OrdinalIgnoreCase)))
                    CleanItems.Remove(x);
            }
            NotifyCleanTotals();

            if (outcome.SucceededCount > 0)
            {
                TriggerPurgeSweep(
                    $"Purged {ByteFormat.Format(outcome.ReclaimedBytes)}",
                    $"{outcome.SucceededCount} item(s) removed{(outcome.Failures.Count > 0 ? $" · {outcome.Failures.Count} skipped" : "")}");
            }

            StatusMessage = outcome.Failures.Count > 0
                ? $"Removed {outcome.SucceededCount} item(s); {outcome.Failures.Count} skipped ({outcome.Failures[0]})."
                : $"Removed {outcome.SucceededCount} item(s) ({ByteFormat.Format(outcome.ReclaimedBytes)}).";
        }
        finally { IsBusy = false; }
    }

    public async Task ScanDuplicatesAsync()
    {
        IsBusy = true;
        StatusMessage = "Scanning Downloads, Documents, Desktop, and Pictures for duplicates...";
        try
        {
            var user = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
            string[] roots =
            [
                Path.Combine(user, "Downloads"),
                Path.Combine(user, "Documents"),
                Path.Combine(user, "Desktop"),
                Path.Combine(user, "Pictures")
            ];
            var progress = new Progress<string>(msg => StatusMessage = msg);
            var groups = await _duplicateFinder.ScanAsync(roots, progress: progress);
            DuplicateGroups.Clear();
            foreach (var g in groups) DuplicateGroups.Add(g);
            OnPropertyChanged(nameof(DuplicateReclaimableBytes));
            StatusMessage = "Ready — runs locally, on demand.";
        }
        catch (Exception ex)
        {
            StatusMessage = $"Duplicate scan failed: {ex.Message}";
        }
        finally { IsBusy = false; }
    }

    public async Task TrashDuplicateCopiesAsync()
    {
        var targets = DuplicateGroups
            .SelectMany(g => g.Files.Where(f => !f.Keep).Select(f => (f.Path, g.FileSizeBytes)))
            .ToList();
        if (targets.Count == 0) return;

        IsBusy = true;
        try
        {
            var outcome = await Task.Run(() => RecycleBin.MoveToRecycleBin(targets, dryRun: DemoMode));
            DuplicateGroups.Clear();
            OnPropertyChanged(nameof(DuplicateReclaimableBytes));
            TriggerPurgeSweep(
                $"Purged {ByteFormat.Format(outcome.ReclaimedBytes)} of duplicate copies",
                $"{outcome.SucceededCount} redundant file(s) moved to Recycle Bin · original copy kept for every group");
            StatusMessage = $"Removed {outcome.SucceededCount} duplicate file(s) to Recycle Bin.";
        }
        finally { IsBusy = false; }
    }

    public async Task ScanAppsAsync()
    {
        IsBusy = true;
        StatusMessage = "Reading Windows Uninstall registry hives...";
        try
        {
            var apps = await _appScanner.ScanAsync();
            InstalledApps.Clear();
            foreach (var a in apps) InstalledApps.Add(a);
            StatusMessage = "Ready — runs locally, on demand.";
        }
        catch (Exception ex)
        {
            StatusMessage = $"App scan failed: {ex.Message}";
        }
        finally { IsBusy = false; }
    }

    public void TrashAppLeftovers(InstalledApp app)
    {
        var outcome = AppScanner.TrashLeftovers(app, dryRun: DemoMode);
        TriggerPurgeSweep(
            $"Cleaned {ByteFormat.Format(outcome.ReclaimedBytes)} of {app.Name} leftovers",
            $"{outcome.SucceededCount} folder(s) moved to Recycle Bin");
        StatusMessage = $"Moved {outcome.SucceededCount} leftover folder(s) for {app.Name} to Recycle Bin.";
    }

    public void LaunchAppUninstaller(InstalledApp app)
    {
        var res = AppScanner.LaunchUninstaller(app);
        StatusMessage = res.Message;
    }

    public async Task ToggleHostsBlockerAsync(bool enable)
    {
        if (DemoMode)
        {
            HostsStatus = HostsStatus with { Enabled = enable, BlockedDomainCount = enable ? 78_412 : 0 };
            StatusMessage = enable ? "System-wide hosts blocker enabled (demo)." : "System-wide hosts blocker disabled (demo).";
            return;
        }

        IsBusy = true;
        try
        {
            var path = HostsBlocker.DefaultHostsPath;
            var current = File.Exists(path) ? await File.ReadAllTextAsync(path) : string.Empty;
            string desired;
            if (enable)
            {
                var domains = HostsBlocker.LoadBundledDomains();
                var block = HostsBlocker.BuildBlock(domains, AllowedDomains);
                desired = HostsBlocker.ApplyBlock(current, block);
            }
            else
            {
                desired = HostsBlocker.RemoveMarkedBlock(current);
            }

            var res = await HostsBlocker.WriteHostsElevatedAsync(desired, path);
            HostsStatus = HostsBlocker.InspectStatus(path, AllowedDomains.Count);
            StatusMessage = res.Message;
        }
        finally { IsBusy = false; }
    }

    public bool AddAllowedDomain(string raw, out string message)
    {
        if (!HostsBlocker.IsValidDomain(raw, out var norm))
        {
            message = "Enter a valid domain name (e.g. example.com).";
            return false;
        }
        if (AllowedDomains.Contains(norm, StringComparer.OrdinalIgnoreCase))
        {
            message = $"{norm} is already allowed.";
            return false;
        }
        AllowedDomains.Add(norm);
        Settings.AllowedDomains = AllowedDomains.ToList();
        SettingsStore.Save(Settings);
        HostsStatus = HostsStatus with { AllowlistCount = AllowedDomains.Count };
        message = $"Allowed {norm}. Re-apply hosts block to update system-wide filtering.";
        return true;
    }

    public void RemoveAllowedDomain(string domain)
    {
        AllowedDomains.Remove(domain);
        Settings.AllowedDomains = AllowedDomains.ToList();
        SettingsStore.Save(Settings);
        HostsStatus = HostsStatus with { AllowlistCount = AllowedDomains.Count };
    }

    public async Task SnapshotNetworkAsync()
    {
        IsBusy = true;
        StatusMessage = "Inspecting active TCP/UDP sockets...";
        try
        {
            var conns = await _connectionMonitor.SnapshotAsync();
            Connections.Clear();
            foreach (var c in conns)
                Connections.Add(c with { IsSuspended = _suspendedPids.Contains(c.Pid) });
            OnPropertyChanged(nameof(FilteredConnections));
            StatusMessage = "Ready — runs locally, on demand.";
        }
        catch (Exception ex)
        {
            StatusMessage = $"Network snapshot failed: {ex.Message}";
        }
        finally { IsBusy = false; }
    }

    public async Task<(bool Ok, string Message)> AddTrafficRuleAsync(TrafficRuleKind kind, string target, string note)
    {
        if (!TrafficFilter.TryValidateRuleTarget(kind, target, out var norm, out var err))
            return (false, err);

        var rule = new TrafficRule(
            Id: Guid.NewGuid().ToString("N")[..8],
            Kind: kind,
            Target: norm,
            Direction: kind == TrafficRuleKind.Domain ? "Hosts sinkhole" : "Inbound + Outbound",
            Note: string.IsNullOrWhiteSpace(note) ? "User rule" : note.Trim(),
            CreatedAt: DateTimeOffset.UtcNow);

        TrafficRules.Add(rule);
        Settings.TrafficRules = TrafficRules.ToList();
        SettingsStore.Save(Settings);

        if (DemoMode || !OperatingSystem.IsWindows())
        {
            StatusMessage = $"Added traffic rule for {norm} (applies via UAC on Windows).";
            return (true, StatusMessage);
        }

        var res = await TrafficFilter.SyncRulesElevatedAsync(TrafficRules);
        StatusMessage = res.Message;
        return res;
    }

    public async Task RevertAllTrafficRulesAsync()
    {
        TrafficRules.Clear();
        Settings.TrafficRules = [];
        SettingsStore.Save(Settings);

        if (DemoMode || !OperatingSystem.IsWindows())
        {
            StatusMessage = "Cleared all Lockbay traffic rules.";
            return;
        }

        var res = await TrafficFilter.RevertAllElevatedAsync();
        StatusMessage = res.Message;
    }

    // MARK: - Suspicious Process Isolate / Resume / Terminate

    public bool IsProcessSuspended(int pid) => _suspendedPids.Contains(pid);

    public async Task<ProcessActionOutcome> IsolateProcessAsync(int pid, string processName, string? remoteIp, bool blockRemoteIp)
    {
        var outcome = ConnectionMonitor.SuspendProcess(pid, processName, dryRun: DemoMode);
        if (outcome.Ok)
        {
            _suspendedPids.Add(pid);
            UpdateProcessStateInLists(pid, isSuspended: true, removed: false);
        }

        var msg = outcome.Message;
        if (outcome.Ok && blockRemoteIp && ConnectionMonitor.IsBlockableRemoteAddress(remoteIp))
        {
            var fw = await AddTrafficRuleAsync(TrafficRuleKind.IpOrCidr, remoteIp!, $"Isolated {processName} (PID {pid})");
            msg = fw.Ok ? $"{msg} Blocked remote IP {remoteIp}." : $"{msg} Remote IP block note: {fw.Message}";
        }

        StatusMessage = msg;
        return outcome with { Message = msg };
    }

    public ProcessActionOutcome ResumeProcess(int pid, string processName)
    {
        var outcome = ConnectionMonitor.ResumeProcess(pid, processName, dryRun: DemoMode);
        if (outcome.Ok)
        {
            _suspendedPids.Remove(pid);
            UpdateProcessStateInLists(pid, isSuspended: false, removed: false);
        }
        StatusMessage = outcome.Message;
        return outcome;
    }

    public ProcessActionOutcome TerminateProcess(int pid, string processName)
    {
        var outcome = ConnectionMonitor.TerminateProcess(pid, processName, entireProcessTree: false, dryRun: DemoMode);
        if (outcome.Ok)
        {
            _suspendedPids.Remove(pid);
            UpdateProcessStateInLists(pid, isSuspended: false, removed: true);
        }
        StatusMessage = outcome.Message;
        return outcome;
    }

    private void UpdateProcessStateInLists(int pid, bool isSuspended, bool removed)
    {
        for (int i = Connections.Count - 1; i >= 0; i--)
        {
            if (Connections[i].Pid != pid) continue;
            if (removed)
                Connections.RemoveAt(i);
            else
                Connections[i] = Connections[i] with { IsSuspended = isSuspended };
        }
        OnPropertyChanged(nameof(FilteredConnections));

        if (AuditReport is not null)
        {
            var updated = new List<AuditItem>(AuditReport.Items.Count);
            bool changed = false;
            foreach (var item in AuditReport.Items)
            {
                if (item.ProcessId == pid)
                {
                    changed = true;
                    if (!removed)
                        updated.Add(item with { IsProcessSuspended = isSuspended });
                }
                else
                {
                    updated.Add(item);
                }
            }
            if (changed)
                AuditReport = AuditReport with { Items = updated };
        }
    }

    // MARK: - Flagged Browser Extension Removal & Deep Links

    public async Task<ExtensionRemoveOutcome> RemoveFlaggedExtensionAsync(AuditItem item)
    {
        if (string.IsNullOrWhiteSpace(item.ExtensionBrowser) ||
            string.IsNullOrWhiteSpace(item.ExtensionId) ||
            string.IsNullOrWhiteSpace(item.ExtensionRemovePath))
        {
            var fail = new ExtensionRemoveOutcome(false, 0, 0, "This browser extension cannot be removed automatically.", ["missing extension path"]);
            StatusMessage = fail.Message;
            return fail;
        }

        IsBusy = true;
        try
        {
            var outcome = await Task.Run(() =>
                BrowserExtensionAudit.RemoveExtensionToRecycleBin(
                    item.ExtensionBrowser,
                    item.ExtensionId,
                    item.ExtensionRemovePath,
                    dryRun: DemoMode));

            if (outcome.Ok && AuditReport is not null)
            {
                var remaining = AuditReport.Items.Where(i => i.Id != item.Id).ToList();
                AuditReport = AuditReport with { Items = remaining };
                TriggerPurgeSweep(
                    $"Removed {item.Title}",
                    $"{outcome.RemovedCount} extension item(s) moved reversibly to Recycle Bin");
            }

            StatusMessage = outcome.Message;
            return outcome;
        }
        finally { IsBusy = false; }
    }

    public (bool Launched, string Url, string Message) OpenExtensionInBrowser(AuditItem item)
    {
        var browser = item.ExtensionBrowser ?? "Google Chrome";
        var res = BrowserExtensionAudit.OpenExtensionInBrowser(browser, item.ExtensionId);
        StatusMessage = res.Message;
        return res;
    }

    // MARK: - Opt-In Impossible-Tetris MCP Honeypot

    public void ToggleHoneypot()
    {
        if (_honeypot.IsRunning)
        {
            _honeypot.Stop();
            StatusMessage = "Impossible-Tetris MCP Honeypot stopped.";
        }
        else
        {
            var res = _honeypot.Start(HoneypotServer.DefaultPort);
            StatusMessage = res.Message;
        }
        NotifyHoneypotChanged();
    }

    public async Task TestHoneypotTrapAsync()
    {
        if (!_honeypot.IsRunning)
        {
            StatusMessage = "Enable the Impossible-Tetris MCP Honeypot first to test the trap.";
            return;
        }

        var (ok, resp) = await HoneypotServer.SendTestProbeAsync(_honeypot.BoundPort);
        StatusMessage = ok
            ? $"Test probe trapped by Impossible-Tetris clearance gate on 127.0.0.1:{_honeypot.BoundPort}."
            : $"Honeypot probe check failed: {resp}";
        NotifyHoneypotChanged();
    }

    private void OnHoneypotProbeTrapped(HoneypotProbe probe)
    {
        void Apply()
        {
            HoneypotProbes.Add(probe);
            NotifyHoneypotChanged();
        }

        try
        {
            if (Dispatcher.UIThread.CheckAccess())
                Apply();
            else
                Dispatcher.UIThread.Post(Apply);
        }
        catch
        {
            Apply();
        }
    }

    private void NotifyHoneypotChanged()
    {
        OnPropertyChanged(nameof(HoneypotRunning));
        OnPropertyChanged(nameof(HoneypotPort));
        OnPropertyChanged(nameof(HoneypotEndpointUrl));
        OnPropertyChanged(nameof(HoneypotProbesCount));
        OnPropertyChanged(nameof(HoneypotTokensBurned));
    }

    public async Task RunSecurityAuditAsync()
    {
        IsBusy = true;
        StatusMessage = "Running Windows security, browser extension, and ARTEX agent defense audit...";
        try
        {
            var report = await _hostAudit.RunAsync();
            var adjusted = report.Items.Select(i =>
                i.ProcessId is { } pid && _suspendedPids.Contains(pid)
                    ? i with { IsProcessSuspended = true }
                    : i).ToList();
            AuditReport = report with { Items = adjusted };
            StatusMessage = "Ready — runs locally, on demand.";
        }
        catch (Exception ex)
        {
            StatusMessage = $"Security audit failed: {ex.Message}";
        }
        finally { IsBusy = false; }
    }

    public async Task RunAiTriageAsync(string apiKey)
    {
        if (AuditReport is null || AuditReport.FlaggedCount == 0)
        {
            StatusMessage = "No flagged audit items to review.";
            return;
        }
        IsBusy = true;
        StatusMessage = "Sending redacted audit summary to AI provider...";
        try
        {
            var res = await _aiTriage.RunTriageAsync(Settings, apiKey, AuditReport.Items);
            AiTriageOutput = res.ResponseText;
            StatusMessage = res.Ok ? "AI triage complete." : res.ResponseText;
        }
        finally { IsBusy = false; }
    }

    public void SaveSettings() => SettingsStore.Save(Settings);
}

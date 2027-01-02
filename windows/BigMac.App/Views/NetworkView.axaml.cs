using Avalonia;
using Avalonia.Controls;
using Avalonia.Interactivity;
using Avalonia.Layout;
using Avalonia.Media;
using BigMac.App.ViewModels;
using BigMac.Core.Models;
using BigMac.Core.Network;

namespace BigMac.App.Views;

public partial class NetworkView : UserControl
{
    private readonly MainViewModel _vm;
    private PendingProcessAction? _pendingAction;

    private sealed record PendingProcessAction(
        int Pid,
        string ProcessName,
        string Endpoint,
        string? RemoteIp,
        bool IsTerminate);

    public NetworkView() : this(new MainViewModel()) { }

    public NetworkView(MainViewModel vm)
    {
        InitializeComponent();
        _vm = vm;
        _vm.Connections.CollectionChanged += (_, _) => Refresh();
        _vm.TrafficRules.CollectionChanged += (_, _) => Refresh();
        _vm.PropertyChanged += (_, e) =>
        {
            if (e.PropertyName == nameof(MainViewModel.FilteredConnections))
                Refresh();
        };
        Refresh();
    }

    private void Refresh()
    {
        ChipAll.Classes.Set("active", _vm.NetworkFilter == "all");
        ChipFlagged.Classes.Set("active", _vm.NetworkFilter == "flagged");

        RefreshPendingConfirmation();

        RulesList.Children.Clear();
        if (_vm.TrafficRules.Count == 0)
        {
            RulesList.Children.Add(new TextBlock { Text = "No active Lockbay firewall or hosts traffic rules.", Classes = { "muted" }, FontSize = 11.5 });
        }
        else
        {
            foreach (var r in _vm.TrafficRules)
            {
                var row = new Border { Classes = { "row-surface" } };
                var g = new Grid { ColumnDefinitions = ColumnDefinitions.Parse("Auto,10,*,10,Auto") };
                var tag = new Border
                {
                    CornerRadius = new CornerRadius(4),
                    Padding = new Thickness(7, 2),
                    Background = r.Kind == TrafficRuleKind.IpOrCidr ? Brush.Parse("#24DF6B6B") : Brush.Parse("#227BA4DC"),
                    Child = new TextBlock
                    {
                        Text = r.Kind == TrafficRuleKind.IpOrCidr ? "FIREWALL" : "HOSTS",
                        FontSize = 10.5,
                        FontWeight = FontWeight.SemiBold,
                        Foreground = r.Kind == TrafficRuleKind.IpOrCidr ? Brush.Parse("#DF6B6B") : Brush.Parse("#7BA4DC")
                    }
                };
                var info = new TextBlock
                {
                    Text = $"{r.Target}  ·  {r.Note}",
                    Classes = { "mono" },
                    VerticalAlignment = VerticalAlignment.Center
                };
                var dir = new TextBlock { Text = r.Direction, Classes = { "muted" }, FontSize = 11, VerticalAlignment = VerticalAlignment.Center };
                Grid.SetColumn(tag, 0);
                Grid.SetColumn(info, 2);
                Grid.SetColumn(dir, 4);
                g.Children.Add(tag);
                g.Children.Add(info);
                g.Children.Add(dir);
                row.Child = g;
                RulesList.Children.Add(row);
            }
        }

        var items = _vm.FilteredConnections;
        EmptyState.IsVisible = _vm.Connections.Count == 0;
        ConnectionsList.Children.Clear();

        foreach (var c in items.Take(80))
        {
            var row = new Border { Classes = { "row-surface" } };
            var g = new Grid { ColumnDefinitions = ColumnDefinitions.Parse("*,12,Auto,12,Auto") };

            var sp = new StackPanel { Spacing = 2 };
            sp.Children.Add(new TextBlock
            {
                Text = $"{c.ProcessName} (PID {c.Pid})  ·  {c.Protocol} {c.State}",
                FontWeight = FontWeight.SemiBold,
                FontSize = 13
            });
            sp.Children.Add(new TextBlock
            {
                Text = $"{c.LocalAddress}:{c.LocalPort}  →  {c.RemoteAddress}:{c.RemotePort}  ·  {c.Signer}",
                Classes = { "mono" },
                FontSize = 11
            });
            if (c.Signals.Count > 0)
            {
                sp.Children.Add(new TextBlock
                {
                    Text = string.Join(" · ", c.Signals),
                    FontSize = 11.5,
                    Foreground = RiskBrush(c.Risk),
                    TextWrapping = TextWrapping.Wrap
                });
            }
            Grid.SetColumn(sp, 0);

            var pill = new Border
            {
                CornerRadius = new CornerRadius(5),
                Padding = new Thickness(8, 3),
                VerticalAlignment = VerticalAlignment.Center,
                Background = c.IsSuspended ? Brush.Parse("#26D49B54") : RiskBg(c.Risk),
                Child = new TextBlock
                {
                    Text = c.IsSuspended ? "Isolated (Paused)" : (c.Risk == RiskLevel.None ? "Clean" : c.Risk.ToString()),
                    FontSize = 11,
                    FontWeight = FontWeight.SemiBold,
                    Foreground = c.IsSuspended ? Brush.Parse("#D49B54") : RiskBrush(c.Risk)
                }
            };
            Grid.SetColumn(pill, 2);

            var actions = new StackPanel
            {
                Orientation = Orientation.Horizontal,
                Spacing = 6,
                VerticalAlignment = VerticalAlignment.Center
            };

            bool isFlagged = c.Risk >= RiskLevel.Low;
            bool blockableRemote = ConnectionMonitor.IsBlockableRemoteAddress(c.RemoteAddress);
            var endpointText = $"{c.LocalAddress}:{c.LocalPort} -> {c.RemoteAddress}:{c.RemotePort}";

            if (c.IsSuspended)
            {
                var resumeBtn = new Button { Content = "Resume", Classes = { "ghost" } };
                resumeBtn.Click += (_, _) => _vm.ResumeProcess(c.Pid, c.ProcessName);
                actions.Children.Add(resumeBtn);

                var termBtn = new Button { Content = "Terminate", Classes = { "danger" } };
                termBtn.Click += (_, _) => RequestProcessAction(c.Pid, c.ProcessName, endpointText, blockableRemote ? c.RemoteAddress : null, isTerminate: true);
                actions.Children.Add(termBtn);
            }
            else if (isFlagged && c.Pid > 4)
            {
                var isolateBtn = new Button { Content = "Isolate", Classes = { "ghost" } };
                isolateBtn.Click += (_, _) => RequestProcessAction(c.Pid, c.ProcessName, endpointText, blockableRemote ? c.RemoteAddress : null, isTerminate: false);
                actions.Children.Add(isolateBtn);

                var termBtn = new Button { Content = "Terminate", Classes = { "danger" } };
                termBtn.Click += (_, _) => RequestProcessAction(c.Pid, c.ProcessName, endpointText, blockableRemote ? c.RemoteAddress : null, isTerminate: true);
                actions.Children.Add(termBtn);
            }

            if (blockableRemote)
            {
                var blockBtn = new Button { Content = "Block IP", Classes = { "ghost" } };
                blockBtn.Click += async (_, _) =>
                    await _vm.AddTrafficRuleAsync(TrafficRuleKind.IpOrCidr, c.RemoteAddress, $"Blocked from {c.ProcessName}");
                actions.Children.Add(blockBtn);
            }

            Grid.SetColumn(actions, 4);

            g.Children.Add(sp);
            g.Children.Add(pill);
            g.Children.Add(actions);
            row.Child = g;
            ConnectionsList.Children.Add(row);
        }
    }

    private void RequestProcessAction(int pid, string processName, string endpoint, string? remoteIp, bool isTerminate)
    {
        _pendingAction = new PendingProcessAction(pid, processName, endpoint, remoteIp, isTerminate);
        RefreshPendingConfirmation();
    }

    private void RefreshPendingConfirmation()
    {
        if (_pendingAction is null)
        {
            ProcConfirmCard.IsVisible = false;
            return;
        }

        ProcConfirmCard.IsVisible = true;
        if (_pendingAction.IsTerminate)
        {
            ProcConfirmTitle.Text = $"Terminate {_pendingAction.ProcessName} (PID {_pendingAction.Pid})?";
            ProcConfirmDetail.Text = _pendingAction.Endpoint;
            ProcConfirmNote.Text = "Immediately terminates the process via Process.Kill. Unsaved work in that process will be lost.";
            ProcConfirmPrimaryBtn.Content = "Terminate Process";
            ProcConfirmBlockIpBtn.IsVisible = false;
        }
        else
        {
            ProcConfirmTitle.Text = $"Isolate {_pendingAction.ProcessName} (PID {_pendingAction.Pid})?";
            ProcConfirmDetail.Text = _pendingAction.Endpoint;
            ProcConfirmNote.Text = "Suspends the process via Windows NtSuspendProcess so it stops executing while remaining inspectable. You can Resume it at any time.";
            ProcConfirmPrimaryBtn.Content = "Pause Process Only";
            bool hasIp = ConnectionMonitor.IsBlockableRemoteAddress(_pendingAction.RemoteIp);
            ProcConfirmBlockIpBtn.IsVisible = hasIp;
            if (hasIp)
                ProcConfirmBlockIpBtn.Content = $"Pause & Block IP ({_pendingAction.RemoteIp})";
        }
    }

    private void OnCancelProcConfirmClick(object? sender, RoutedEventArgs e)
    {
        _pendingAction = null;
        RefreshPendingConfirmation();
    }

    private async void OnConfirmProcPrimaryClick(object? sender, RoutedEventArgs e)
    {
        if (_pendingAction is null) return;
        var act = _pendingAction;
        _pendingAction = null;
        RefreshPendingConfirmation();

        if (act.IsTerminate)
            _vm.TerminateProcess(act.Pid, act.ProcessName);
        else
            await _vm.IsolateProcessAsync(act.Pid, act.ProcessName, act.RemoteIp, blockRemoteIp: false);
    }

    private async void OnConfirmProcIsolateAndBlockClick(object? sender, RoutedEventArgs e)
    {
        if (_pendingAction is null) return;
        var act = _pendingAction;
        _pendingAction = null;
        RefreshPendingConfirmation();

        await _vm.IsolateProcessAsync(act.Pid, act.ProcessName, act.RemoteIp, blockRemoteIp: true);
    }

    private static IBrush RiskBrush(RiskLevel r) => r switch
    {
        RiskLevel.High => Brush.Parse("#DF6B6B"),
        RiskLevel.Medium => Brush.Parse("#D49B54"),
        RiskLevel.Low => Brush.Parse("#C7B062"),
        _ => Brush.Parse("#5CB585")
    };

    private static IBrush RiskBg(RiskLevel r) => r switch
    {
        RiskLevel.High => Brush.Parse("#24DF6B6B"),
        RiskLevel.Medium => Brush.Parse("#24D49B54"),
        RiskLevel.Low => Brush.Parse("#24C7B062"),
        _ => Brush.Parse("#205CB585")
    };

    private async void OnSnapshotClick(object? sender, RoutedEventArgs e) => await _vm.SnapshotNetworkAsync();

    private void OnFilterClick(object? sender, RoutedEventArgs e)
    {
        if (sender is Button { Tag: string tag })
            _vm.NetworkFilter = tag;
    }

    private async void OnAddRuleClick(object? sender, RoutedEventArgs e)
    {
        var kind = RuleKindBox.SelectedIndex == 1 ? TrafficRuleKind.Domain : TrafficRuleKind.IpOrCidr;
        var res = await _vm.AddTrafficRuleAsync(kind, RuleTargetBox.Text ?? "", RuleNoteBox.Text ?? "");
        if (res.Ok)
        {
            RuleTargetBox.Text = string.Empty;
            RuleNoteBox.Text = string.Empty;
        }
    }

    private async void OnRevertAllClick(object? sender, RoutedEventArgs e) => await _vm.RevertAllTrafficRulesAsync();
}

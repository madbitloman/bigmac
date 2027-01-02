using Avalonia;
using Avalonia.Controls;
using Avalonia.Interactivity;
using Avalonia.Layout;
using Avalonia.Media;
using BigMac.App.ViewModels;
using BigMac.Core.Models;

namespace BigMac.App.Views;

public partial class AuditView : UserControl
{
    private readonly MainViewModel _vm;
    private AuditItem? _pendingRemoveExt;
    private PendingProcAction? _pendingProc;

    private sealed record PendingProcAction(int Pid, string Title, string Detail, bool IsTerminate);

    public AuditView() : this(new MainViewModel()) { }

    public AuditView(MainViewModel vm)
    {
        InitializeComponent();
        _vm = vm;
        _vm.HoneypotProbes.CollectionChanged += (_, _) => RefreshHoneypot();
        _vm.PropertyChanged += (_, e) =>
        {
            if (e.PropertyName is nameof(MainViewModel.AuditReport)
                or nameof(MainViewModel.FilteredAuditItems)
                or nameof(MainViewModel.AiTriageOutput))
            {
                Refresh();
            }
            else if (e.PropertyName is nameof(MainViewModel.HoneypotRunning)
                     or nameof(MainViewModel.HoneypotPort)
                     or nameof(MainViewModel.HoneypotProbesCount)
                     or nameof(MainViewModel.HoneypotTokensBurned))
            {
                RefreshHoneypot();
            }
        };
        Refresh();
        RefreshHoneypot();
    }

    private void RefreshHoneypot()
    {
        bool running = _vm.HoneypotRunning;
        HoneypotStatusText.Text = running ? $"Armed · 127.0.0.1:{_vm.HoneypotPort}" : "Off";
        HoneypotStatusText.Foreground = running ? Brush.Parse("#5CB585") : Brush.Parse("#A3A7B0");
        HoneypotStatusPill.Background = running ? Brush.Parse("#225CB585") : Brush.Parse("#20A3A7B0");

        HoneypotCopyUrlBtn.IsVisible = running;
        HoneypotTestBtn.IsVisible = running;
        HoneypotToggleBtn.Content = running ? "Stop" : "Enable Honeypot";
        HoneypotToggleBtn.Classes.Set("danger", running);
        HoneypotToggleBtn.Classes.Set("ghost", !running);

        bool showStats = running || _vm.HoneypotProbes.Count > 0;
        HoneypotStatsPanel.IsVisible = showStats;
        if (!showStats) return;

        HoneypotEndpointText.Text = _vm.HoneypotEndpointUrl;
        HoneypotProbesText.Text = _vm.HoneypotProbesCount.ToString();
        HoneypotTokensText.Text = $"~{_vm.HoneypotTokensBurned:N0}";

        HoneypotProbesList.Children.Clear();
        foreach (var pr in _vm.HoneypotProbes.TakeLast(5))
        {
            HoneypotProbesList.Children.Add(new TextBlock
            {
                Text = $"Trap #{pr.Id} · {pr.Method} {pr.Path} ({pr.RpcMethod} -> {pr.ToolName}) · {pr.UserAgent} · Round {pr.Round} (~{pr.EstTokensBurned} tok)",
                Classes = { "mono" },
                FontSize = 11,
                TextTrimming = TextTrimming.CharacterEllipsis
            });
        }
    }

    private void Refresh()
    {
        RefreshConfirmations();

        var report = _vm.AuditReport;
        bool hasReport = report is not null;
        EmptyState.IsVisible = !hasReport;
        PostureCard.IsVisible = hasReport;
        AskAiButton.IsVisible = hasReport && _vm.Settings.AiTriageEnabled;

        AiOutputCard.IsVisible = !string.IsNullOrWhiteSpace(_vm.AiTriageOutput);
        AiOutputText.Text = _vm.AiTriageOutput ?? string.Empty;

        ChipFlagged.Classes.Set("active", _vm.AuditFilter == "flagged");
        ChipArtex.Classes.Set("active", _vm.AuditFilter == "artex");
        ChipBrowser.Classes.Set("active", _vm.AuditFilter == "browser");
        ChipAll.Classes.Set("active", _vm.AuditFilter == "all");

        PosturePanel.Children.Clear();
        FindingsList.Children.Clear();
        if (report is null) return;

        foreach (var p in report.Posture)
        {
            var pill = new Border
            {
                Classes = { "row-surface" },
                Margin = new Thickness(0, 4, 10, 4),
                Padding = new Thickness(12, 7)
            };
            var sp = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
            sp.Children.Add(new Border
            {
                Width = 8,
                Height = 8,
                CornerRadius = new CornerRadius(4),
                VerticalAlignment = VerticalAlignment.Center,
                Background = p.Healthy ? Brush.Parse("#5CB585") : Brush.Parse("#DF6B6B")
            });
            sp.Children.Add(new TextBlock { Text = $"{p.Name}: {p.StatusText}", FontSize = 12, FontWeight = FontWeight.SemiBold });
            pill.Child = sp;
            ToolTip.SetTip(pill, p.Detail);
            PosturePanel.Children.Add(pill);
        }

        foreach (var item in _vm.FilteredAuditItems)
        {
            FindingsList.Children.Add(BuildFindingCard(item));
        }
    }

    private void RefreshConfirmations()
    {
        if (_pendingRemoveExt is null)
        {
            ExtConfirmCard.IsVisible = false;
        }
        else
        {
            ExtConfirmCard.IsVisible = true;
            ExtConfirmTitle.Text = $"Remove {_pendingRemoveExt.Title}?";
            ExtConfirmPath.Text = _pendingRemoveExt.ExtensionRemovePath ?? _pendingRemoveExt.Path ?? "";
            ExtConfirmOpenBrowserBtn.Content = $"Open in {_pendingRemoveExt.ExtensionBrowser ?? "Browser"}";
        }

        if (_pendingProc is null)
        {
            ProcConfirmCard.IsVisible = false;
        }
        else
        {
            ProcConfirmCard.IsVisible = true;
            if (_pendingProc.IsTerminate)
            {
                ProcConfirmTitle.Text = $"Terminate {_pendingProc.Title}?";
                ProcConfirmDetail.Text = _pendingProc.Detail;
                ProcConfirmNote.Text = "Immediately terminates this process via Process.Kill. Unsaved work in that process will be lost.";
                ProcConfirmPrimaryBtn.Content = "Terminate Process";
            }
            else
            {
                ProcConfirmTitle.Text = $"Isolate {_pendingProc.Title}?";
                ProcConfirmDetail.Text = _pendingProc.Detail;
                ProcConfirmNote.Text = "Suspends the process via Windows NtSuspendProcess so it stops executing while remaining inspectable. You can Resume it at any time.";
                ProcConfirmPrimaryBtn.Content = "Pause Process";
            }
        }
    }

    private Control BuildFindingCard(AuditItem item)
    {
        var card = new Border { Classes = { "card" }, Padding = new Thickness(16, 14) };
        var stack = new StackPanel { Spacing = 6 };

        var top = new Grid { ColumnDefinitions = ColumnDefinitions.Parse("*,8,Auto,8,Auto") };
        top.Children.Add(new TextBlock
        {
            Text = item.Title,
            FontWeight = FontWeight.SemiBold,
            FontSize = 13.5,
            VerticalAlignment = VerticalAlignment.Center
        });

        var kindTag = new Border
        {
            CornerRadius = new CornerRadius(4),
            Padding = new Thickness(7, 2),
            Background = Brush.Parse("#18FFFFFF"),
            Child = new TextBlock
            {
                Text = item.Kind == AuditKind.AgentDefense ? "ARTEX DEFENSE" : item.Kind.ToString().ToUpperInvariant(),
                FontSize = 10,
                FontFamily = new FontFamily("Cascadia Mono, Consolas, Menlo, monospace"),
                Foreground = Brush.Parse("#A3A7B0")
            }
        };
        Grid.SetColumn(kindTag, 2);

        var sevTag = new Border
        {
            CornerRadius = new CornerRadius(4),
            Padding = new Thickness(8, 2),
            Background = item.IsProcessSuspended ? Brush.Parse("#26D49B54") : SevBg(item.Severity),
            Child = new TextBlock
            {
                Text = item.IsProcessSuspended
                    ? "ISOLATED"
                    : (item.Severity == RiskLevel.None ? "Routine" : item.Severity.ToString().ToUpperInvariant()),
                FontSize = 10.5,
                FontWeight = FontWeight.SemiBold,
                Foreground = item.IsProcessSuspended ? Brush.Parse("#D49B54") : SevBrush(item.Severity)
            }
        };
        Grid.SetColumn(sevTag, 4);

        top.Children.Add(kindTag);
        top.Children.Add(sevTag);
        stack.Children.Add(top);

        stack.Children.Add(new TextBlock { Text = item.Subtitle, Classes = { "mono" }, FontSize = 11 });

        foreach (var sig in item.Signals)
        {
            bool isMitre = sig.StartsWith("known technique:", StringComparison.OrdinalIgnoreCase);
            stack.Children.Add(new TextBlock
            {
                Text = isMitre ? $"⚑ {sig}" : $"• {sig}",
                FontSize = 12,
                FontWeight = isMitre ? FontWeight.SemiBold : FontWeight.Normal,
                Foreground = isMitre ? SevBrush(item.Severity) : Brush.Parse("#D4D7DE"),
                TextWrapping = TextWrapping.Wrap
            });
        }

        if (!string.IsNullOrWhiteSpace(item.RemediationHint))
        {
            stack.Children.Add(new TextBlock
            {
                Text = $"Next step: {item.RemediationHint}",
                Classes = { "muted" },
                FontSize = 11.5,
                TextWrapping = TextWrapping.Wrap
            });
        }

        // Direct action row for flagged browser extensions and flagged running processes
        var actionBar = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 8,
            Margin = new Thickness(0, 4, 0, 0)
        };

        if (item.Kind == AuditKind.Browser && !string.IsNullOrWhiteSpace(item.ExtensionBrowser))
        {
            var openBtn = new Button
            {
                Content = $"Open in {item.ExtensionBrowser}",
                Classes = { "ghost" }
            };
            openBtn.Click += async (_, _) => await OpenExtensionAndCopyFallbackAsync(item);
            actionBar.Children.Add(openBtn);

            if (item.ExtensionRemovable)
            {
                var removeBtn = new Button
                {
                    Content = "Remove",
                    Classes = { "danger" }
                };
                removeBtn.Click += (_, _) =>
                {
                    _pendingProc = null;
                    _pendingRemoveExt = item;
                    RefreshConfirmations();
                };
                actionBar.Children.Add(removeBtn);
            }
        }
        else if (item.ProcessId is { } pid && pid > 4 && item.Severity >= RiskLevel.Low)
        {
            if (item.IsProcessSuspended)
            {
                var resumeBtn = new Button { Content = "Resume", Classes = { "ghost" } };
                resumeBtn.Click += (_, _) => _vm.ResumeProcess(pid, item.Title);
                actionBar.Children.Add(resumeBtn);
            }
            else
            {
                var isolateBtn = new Button { Content = "Isolate", Classes = { "ghost" } };
                isolateBtn.Click += (_, _) =>
                {
                    _pendingRemoveExt = null;
                    _pendingProc = new PendingProcAction(pid, item.Title, item.Path ?? item.Subtitle, IsTerminate: false);
                    RefreshConfirmations();
                };
                actionBar.Children.Add(isolateBtn);
            }

            var termBtn = new Button { Content = "Terminate", Classes = { "danger" } };
            termBtn.Click += (_, _) =>
            {
                _pendingRemoveExt = null;
                _pendingProc = new PendingProcAction(pid, item.Title, item.Path ?? item.Subtitle, IsTerminate: true);
                RefreshConfirmations();
            };
            actionBar.Children.Add(termBtn);
        }

        if (actionBar.Children.Count > 0)
            stack.Children.Add(actionBar);

        card.Child = stack;
        return card;
    }

    private async Task OpenExtensionAndCopyFallbackAsync(AuditItem item)
    {
        var res = _vm.OpenExtensionInBrowser(item);
        await CopyTextToClipboardAsync(res.Url);
    }

    private async Task CopyTextToClipboardAsync(string text)
    {
        try
        {
            var clipboard = TopLevel.GetTopLevel(this)?.Clipboard;
            if (clipboard is not null)
                await clipboard.SetTextAsync(text);
        }
        catch { }
    }

    private static IBrush SevBrush(RiskLevel r) => r switch
    {
        RiskLevel.High => Brush.Parse("#DF6B6B"),
        RiskLevel.Medium => Brush.Parse("#D49B54"),
        RiskLevel.Low => Brush.Parse("#C7B062"),
        _ => Brush.Parse("#5CB585")
    };

    private static IBrush SevBg(RiskLevel r) => r switch
    {
        RiskLevel.High => Brush.Parse("#26DF6B6B"),
        RiskLevel.Medium => Brush.Parse("#26D49B54"),
        RiskLevel.Low => Brush.Parse("#26C7B062"),
        _ => Brush.Parse("#205CB585")
    };

    private async void OnRunAuditClick(object? sender, RoutedEventArgs e) => await _vm.RunSecurityAuditAsync();

    private void OnFilterClick(object? sender, RoutedEventArgs e)
    {
        if (sender is Button { Tag: string tag })
            _vm.AuditFilter = tag;
    }

    private async void OnAskAiClick(object? sender, RoutedEventArgs e)
    {
        var key = Environment.GetEnvironmentVariable("ANTHROPIC_API_KEY")
                  ?? Environment.GetEnvironmentVariable("OPENAI_API_KEY")
                  ?? string.Empty;
        await _vm.RunAiTriageAsync(key);
    }

    private void OnToggleHoneypotClick(object? sender, RoutedEventArgs e) => _vm.ToggleHoneypot();

    private async void OnTestHoneypotClick(object? sender, RoutedEventArgs e) => await _vm.TestHoneypotTrapAsync();

    private async void OnCopyHoneypotUrlClick(object? sender, RoutedEventArgs e)
    {
        var url = _vm.HoneypotEndpointUrl;
        await CopyTextToClipboardAsync(url);
        _vm.StatusMessage = $"Copied decoy MCP honeypot URL ({url}) to clipboard.";
    }

    private async void OnExtConfirmOpenBrowserClick(object? sender, RoutedEventArgs e)
    {
        if (_pendingRemoveExt is not null)
            await OpenExtensionAndCopyFallbackAsync(_pendingRemoveExt);
    }

    private void OnCancelExtConfirmClick(object? sender, RoutedEventArgs e)
    {
        _pendingRemoveExt = null;
        RefreshConfirmations();
    }

    private async void OnConfirmRemoveExtClick(object? sender, RoutedEventArgs e)
    {
        if (_pendingRemoveExt is null) return;
        var target = _pendingRemoveExt;
        _pendingRemoveExt = null;
        RefreshConfirmations();
        await _vm.RemoveFlaggedExtensionAsync(target);
    }

    private void OnCancelProcConfirmClick(object? sender, RoutedEventArgs e)
    {
        _pendingProc = null;
        RefreshConfirmations();
    }

    private async void OnConfirmProcActionClick(object? sender, RoutedEventArgs e)
    {
        if (_pendingProc is null) return;
        var act = _pendingProc;
        _pendingProc = null;
        RefreshConfirmations();

        if (act.IsTerminate)
            _vm.TerminateProcess(act.Pid, act.Title);
        else
            await _vm.IsolateProcessAsync(act.Pid, act.Title, remoteIp: null, blockRemoteIp: false);
    }
}

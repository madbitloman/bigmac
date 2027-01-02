using Avalonia;
using Avalonia.Controls;
using Avalonia.Interactivity;
using Avalonia.Layout;
using Avalonia.Media;
using BigMac.App.ViewModels;
using BigMac.Core.AdBlock;

namespace BigMac.App.Views;

public partial class AdBlockView : UserControl
{
    private readonly MainViewModel _vm;

    public AdBlockView() : this(new MainViewModel()) { }

    public AdBlockView(MainViewModel vm)
    {
        InitializeComponent();
        _vm = vm;
        _vm.AllowedDomains.CollectionChanged += (_, _) => Refresh();
        _vm.PropertyChanged += (_, e) =>
        {
            if (e.PropertyName == nameof(MainViewModel.HostsStatus))
                Refresh();
        };
        Refresh();
    }

    private void Refresh()
    {
        var st = _vm.HostsStatus;
        HostsSubtitle.Text = st.Enabled
            ? $"Active — blocking {st.BlockedDomainCount:N0} ad & tracker domains in {st.HostsFilePath} ({st.AllowlistCount} allowed)."
            : $"Inactive — bundled list ready ({(st.BlocklistBundled ? "present" : "missing")}). Click Enable to apply via UAC.";

        EnableHostsBtn.Content = st.Enabled ? "Re-apply Blocklist" : "Enable (~78k domains)";
        DisableHostsBtn.IsEnabled = st.Enabled;

        AllowListPanel.Children.Clear();
        if (_vm.AllowedDomains.Count == 0)
        {
            AllowListPanel.Children.Add(new TextBlock
            {
                Text = "No allowed domains added yet.",
                Classes = { "muted" },
                FontSize = 11.5
            });
        }
        else
        {
            foreach (var d in _vm.AllowedDomains)
            {
                var chip = new Border
                {
                    Classes = { "row-surface" },
                    Margin = new Thickness(0, 4, 8, 4),
                    Padding = new Thickness(10, 4)
                };
                var sp = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
                sp.Children.Add(new TextBlock { Text = d, Classes = { "mono" }, VerticalAlignment = VerticalAlignment.Center });
                var rm = new Button { Content = "×", Classes = { "ghost" }, Padding = new Thickness(5, 1) };
                rm.Click += (_, _) => _vm.RemoveAllowedDomain(d);
                sp.Children.Add(rm);
                chip.Child = sp;
                AllowListPanel.Children.Add(chip);
            }
        }

        BrowsersList.Children.Clear();
        foreach (var b in _vm.Browsers)
        {
            var row = new Border { Classes = { "row-surface" } };
            var grid = new Grid { ColumnDefinitions = ColumnDefinitions.Parse("*,12,Auto") };
            var sp = new StackPanel { Spacing = 2 };
            sp.Children.Add(new TextBlock { Text = $"{b.Name}  ({b.Family})", FontWeight = FontWeight.SemiBold, FontSize = 13 });
            sp.Children.Add(new TextBlock { Text = b.InstallSteps, Classes = { "muted" }, FontSize = 11.5, TextWrapping = TextWrapping.Wrap });
            Grid.SetColumn(sp, 0);

            var pill = new Border
            {
                CornerRadius = new CornerRadius(5),
                Padding = new Thickness(8, 3),
                VerticalAlignment = VerticalAlignment.Center,
                Background = b.Installed ? Brush.Parse("#225CB585") : Brush.Parse("#18FFFFFF"),
                Child = new TextBlock
                {
                    Text = b.Installed ? "Detected" : "Not installed",
                    FontSize = 11,
                    FontWeight = FontWeight.SemiBold,
                    Foreground = b.Installed ? Brush.Parse("#5CB585") : Brush.Parse("#8A9099")
                }
            };
            Grid.SetColumn(pill, 2);
            grid.Children.Add(sp);
            grid.Children.Add(pill);
            row.Child = grid;
            BrowsersList.Children.Add(row);
        }
    }

    private async void OnEnableHostsClick(object? sender, RoutedEventArgs e) => await _vm.ToggleHostsBlockerAsync(true);
    private async void OnDisableHostsClick(object? sender, RoutedEventArgs e) => await _vm.ToggleHostsBlockerAsync(false);

    private void OnAddAllowedClick(object? sender, RoutedEventArgs e)
    {
        var raw = AllowDomainBox.Text ?? string.Empty;
        if (_vm.AddAllowedDomain(raw, out var msg))
            AllowDomainBox.Text = string.Empty;
        _vm.StatusMessage = msg;
    }

    private void OnRevealExtensionClick(object? sender, RoutedEventArgs e)
    {
        var res = BrowserExtensionHelper.StageAndRevealExtension();
        _vm.StatusMessage = res.Message;
    }
}

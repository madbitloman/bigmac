using Avalonia;
using Avalonia.Controls;
using Avalonia.Interactivity;
using Avalonia.Styling;
using BigMac.App.ViewModels;

namespace BigMac.App.Views;

public partial class MainWindow : Window
{
    private readonly MainViewModel _vm;
    private readonly Dictionary<string, UserControl> _panes;
    private readonly Dictionary<string, Button> _navButtons;
    private int _lastSweepSeq;

    public MainWindow() : this(new MainViewModel()) { }

    public MainWindow(MainViewModel vm)
    {
        InitializeComponent();
        _vm = vm;
        PurgeOverlay.Dismissed += (_, _) => _vm.DismissPurgeSweep();
        Closed += (_, _) => _vm.Dispose();

        _panes = new Dictionary<string, UserControl>
        {
            ["overview"] = new OverviewView(_vm),
            ["clean"] = new CleanView(_vm),
            ["duplicates"] = new DuplicatesView(_vm),
            ["apps"] = new AppsView(_vm),
            ["adblock"] = new AdBlockView(_vm),
            ["network"] = new NetworkView(_vm),
            ["security"] = new AuditView(_vm)
        };

        _navButtons = new Dictionary<string, Button>
        {
            ["overview"] = NavOverview,
            ["clean"] = NavClean,
            ["duplicates"] = NavDuplicates,
            ["apps"] = NavApps,
            ["adblock"] = NavAdBlock,
            ["network"] = NavNetwork,
            ["security"] = NavSecurity
        };

        _vm.PropertyChanged += (_, e) =>
        {
            if (e.PropertyName is nameof(MainViewModel.SelectedPane))
                SwitchPane(_vm.SelectedPane);
            else if (e.PropertyName is nameof(MainViewModel.PurgeBannerSequence) &&
                     _vm.PurgeBannerVisible &&
                     _vm.PurgeBannerSequence != _lastSweepSeq)
            {
                _lastSweepSeq = _vm.PurgeBannerSequence;
                PurgeOverlay.Play(_vm.PurgeBannerHeadline, _vm.PurgeBannerDetail, _vm.PurgeBannerVariant, _vm.Settings.ReducedMotion);
            }
            else if (e.PropertyName is nameof(MainViewModel.StatusMessage) or nameof(MainViewModel.IsBusy)
                     or nameof(MainViewModel.CleanBadgeText) or nameof(MainViewModel.SecurityBadgeText))
                RefreshChrome();
        };

        SwitchPane(_vm.SelectedPane);
        RefreshChrome();
    }

    private void SwitchPane(string key)
    {
        if (!_panes.TryGetValue(key, out var control))
            control = _panes["overview"];

        PaneHost.Content = control;

        foreach (var (k, btn) in _navButtons)
        {
            btn.Classes.Set("selected", k == key);
        }
    }

    private void RefreshChrome()
    {
        StatusText.Text = _vm.StatusMessage;
        BusyIndicator.IsVisible = _vm.IsBusy;

        var cleanBadge = _vm.CleanBadgeText;
        CleanBadgeBorder.IsVisible = !string.IsNullOrEmpty(cleanBadge);
        CleanBadgeText.Text = cleanBadge;

        var secBadge = _vm.SecurityBadgeText;
        SecurityBadgeBorder.IsVisible = !string.IsNullOrEmpty(secBadge);
        SecurityBadgeText.Text = secBadge;

        var isLight = Application.Current?.RequestedThemeVariant == ThemeVariant.Light;
        ThemeToggleIcon.Text = isLight ? "☀" : "☾";
    }

    private void OnNavClick(object? sender, RoutedEventArgs e)
    {
        if (sender is Button { Tag: string key })
            _vm.SelectedPane = key;
    }

    private void OnToggleThemeClick(object? sender, RoutedEventArgs e)
    {
        if (Application.Current is App app)
        {
            bool currentlyLight = app.RequestedThemeVariant == ThemeVariant.Light;
            _vm.Settings.ThemeMode = currentlyLight ? "Dark" : "Light";
            _vm.SaveSettings();
            app.ApplyTheme(_vm.Settings.ThemeMode);
            RefreshChrome();
        }
    }

    private async void OnOpenSettingsClick(object? sender, RoutedEventArgs e)
    {
        var dialog = new SettingsWindow(_vm);
        await dialog.ShowDialog(this);
        RefreshChrome();
    }
}

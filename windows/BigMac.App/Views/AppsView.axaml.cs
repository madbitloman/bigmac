using Avalonia;
using Avalonia.Controls;
using Avalonia.Interactivity;
using Avalonia.Layout;
using Avalonia.Media;
using BigMac.App.ViewModels;
using BigMac.Core.Models;

namespace BigMac.App.Views;

public partial class AppsView : UserControl
{
    private readonly MainViewModel _vm;

    public AppsView() : this(new MainViewModel()) { }

    public AppsView(MainViewModel vm)
    {
        InitializeComponent();
        _vm = vm;
        _vm.InstalledApps.CollectionChanged += (_, _) => Refresh();
        Refresh();
    }

    private void Refresh()
    {
        bool hasApps = _vm.InstalledApps.Count > 0;
        EmptyState.IsVisible = !hasApps;
        AppsList.Children.Clear();

        foreach (var app in _vm.InstalledApps.Take(80))
        {
            var card = new Border { Classes = { "row-surface" } };
            var grid = new Grid { ColumnDefinitions = ColumnDefinitions.Parse("*,12,Auto,12,Auto,12,Auto") };

            var info = new StackPanel { Spacing = 2, VerticalAlignment = VerticalAlignment.Center };
            info.Children.Add(new TextBlock
            {
                Text = string.IsNullOrEmpty(app.Version) ? app.Name : $"{app.Name}  {app.Version}",
                FontWeight = FontWeight.SemiBold,
                FontSize = 13
            });
            info.Children.Add(new TextBlock
            {
                Text = app.LeftoverPaths.Count > 0
                    ? $"{app.Publisher} · {app.LeftoverPaths.Count} AppData folder(s) ({ByteFormat.Format(app.LeftoverBytes)})"
                    : app.Publisher,
                Classes = { "muted" },
                FontSize = 11.5
            });
            Grid.SetColumn(info, 0);

            var size = new TextBlock
            {
                Text = ByteFormat.Format(app.EstimatedSizeBytes),
                Classes = { "mono" },
                FontWeight = FontWeight.SemiBold,
                VerticalAlignment = VerticalAlignment.Center
            };
            Grid.SetColumn(size, 2);

            var leftoverBtn = new Button
            {
                Content = "Recycle leftovers",
                Classes = { "ghost" },
                IsVisible = app.LeftoverPaths.Count > 0,
                VerticalAlignment = VerticalAlignment.Center
            };
            leftoverBtn.Click += (_, _) => _vm.TrashAppLeftovers(app);
            Grid.SetColumn(leftoverBtn, 4);

            var uninstallBtn = new Button
            {
                Content = "Uninstall",
                Classes = { "danger" },
                IsEnabled = !string.IsNullOrWhiteSpace(app.UninstallCommand),
                VerticalAlignment = VerticalAlignment.Center
            };
            uninstallBtn.Click += (_, _) => _vm.LaunchAppUninstaller(app);
            Grid.SetColumn(uninstallBtn, 6);

            grid.Children.Add(info);
            grid.Children.Add(size);
            grid.Children.Add(leftoverBtn);
            grid.Children.Add(uninstallBtn);
            card.Child = grid;
            AppsList.Children.Add(card);
        }
    }

    private async void OnScanClick(object? sender, RoutedEventArgs e) => await _vm.ScanAppsAsync();
}

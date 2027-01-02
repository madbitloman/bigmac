using Avalonia;
using Avalonia.Controls;
using Avalonia.Interactivity;
using Avalonia.Layout;
using Avalonia.Media;
using BigMac.App.ViewModels;
using BigMac.Core.Models;

namespace BigMac.App.Views;

public partial class CleanView : UserControl
{
    private readonly MainViewModel _vm;

    public CleanView() : this(new MainViewModel()) { }

    public CleanView(MainViewModel vm)
    {
        InitializeComponent();
        _vm = vm;

        _vm.PropertyChanged += (_, e) =>
        {
            if (e.PropertyName is nameof(MainViewModel.FilteredCleanItems)
                or nameof(MainViewModel.SelectedCleanBytes)
                or nameof(MainViewModel.TotalReclaimableBytes)
                or nameof(MainViewModel.IsBusy))
            {
                Refresh();
            }
        };

        Refresh();
    }

    private void Refresh()
    {
        bool hasItems = _vm.CleanItems.Count > 0;
        EmptyState.IsVisible = !hasItems;
        SummaryCard.IsVisible = hasItems;

        ReclaimableFigure.Text = ByteFormat.Format(_vm.TotalReclaimableBytes);
        SelectedFigure.Text = _vm.SelectedCleanCount > 0 ? ByteFormat.Format(_vm.SelectedCleanBytes) : "—";
        ItemCountFigure.Text = _vm.CleanItems.Count.ToString();
        PurgeButton.IsEnabled = _vm.SelectedCleanCount > 0 && !_vm.IsBusy;
        PurgeButton.Content = _vm.SelectedCleanCount > 0
            ? $"Recycle {_vm.SelectedCleanCount} ({ByteFormat.Format(_vm.SelectedCleanBytes)})"
            : "Move to Recycle Bin";

        ChipAll.Classes.Set("active", _vm.CleanFilter == "all");
        ChipDev.Classes.Set("active", _vm.CleanFilter == "dev");
        ChipSafe.Classes.Set("active", _vm.CleanFilter == "safe");
        ChipReview.Classes.Set("active", _vm.CleanFilter == "review");
        ChipSelected.Classes.Set("active", _vm.CleanFilter == "selected");

        ItemsList.Children.Clear();
        foreach (var row in _vm.FilteredCleanItems.Take(80))
        {
            ItemsList.Children.Add(BuildRow(row));
        }
    }

    private Control BuildRow(SelectableCleanItem entry)
    {
        var border = new Border { Classes = { "row-surface" }, ClipToBounds = true };
        var grid = new Grid { ColumnDefinitions = ColumnDefinitions.Parse("28,10,*,10,Auto,10,88") };

        var cb = new CheckBox
        {
            IsChecked = entry.IsSelected,
            IsEnabled = entry.IsSelectable,
            MinWidth = 0,
            Width = 24,
            Padding = new Thickness(0),
            VerticalAlignment = VerticalAlignment.Center
        };
        cb.IsCheckedChanged += (_, _) => entry.IsSelected = cb.IsChecked == true;
        Grid.SetColumn(cb, 0);

        var info = new StackPanel { Spacing = 2, VerticalAlignment = VerticalAlignment.Center, ClipToBounds = true };
        info.Children.Add(new TextBlock
        {
            Text = entry.Item.Name,
            FontWeight = FontWeight.Medium,
            FontSize = 13,
            Opacity = entry.Item.IsBlocked ? 0.65 : 1.0,
            TextTrimming = TextTrimming.CharacterEllipsis
        });

        var subLine = entry.Item.IsBlocked
            ? $"{entry.Item.Path} · {entry.Item.BlockedReason}"
            : entry.Item.CautionNote is not null
                ? $"{entry.Item.Path} · {entry.Item.CautionNote}"
                : entry.Item.Path;

        info.Children.Add(new TextBlock
        {
            Text = subLine,
            Classes = { "mono" },
            FontSize = 11,
            TextTrimming = TextTrimming.CharacterEllipsis
        });
        Grid.SetColumn(info, 2);

        var badges = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
        if (entry.Item.IsDevItem)
        {
            badges.Children.Add(new Border
            {
                CornerRadius = new CornerRadius(5),
                Padding = new Thickness(7, 2),
                Background = Brush.Parse("#227BA4DC"),
                Child = new TextBlock
                {
                    Text = "Dev",
                    FontSize = 10.5,
                    FontWeight = FontWeight.SemiBold,
                    Foreground = Brush.Parse("#7BA4DC")
                }
            });
        }

        var (bgHex, fgHex) = entry.Item.IsBlocked
            ? ("#26DF6B6B", "#DF6B6B")
            : entry.Item.WorktreeState == GitWorktreeState.Dirty
                ? ("#26D49B54", "#D49B54")
                : entry.Item.IsSafe
                    ? ("#225CB585", "#5CB585")
                    : ("#24D49B54", "#D49B54");

        badges.Children.Add(new Border
        {
            CornerRadius = new CornerRadius(5),
            Padding = new Thickness(8, 2),
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Center,
            Background = Brush.Parse(bgHex),
            Child = new TextBlock
            {
                Text = entry.BadgeText,
                FontSize = 11,
                FontWeight = FontWeight.SemiBold,
                Foreground = Brush.Parse(fgHex)
            }
        });
        Grid.SetColumn(badges, 4);

        var size = new TextBlock
        {
            Text = entry.SizeFormatted,
            Classes = { "mono" },
            FontWeight = FontWeight.SemiBold,
            VerticalAlignment = VerticalAlignment.Center,
            HorizontalAlignment = HorizontalAlignment.Right,
            TextAlignment = TextAlignment.Right
        };
        Grid.SetColumn(size, 6);

        grid.Children.Add(cb);
        grid.Children.Add(info);
        grid.Children.Add(badges);
        grid.Children.Add(size);
        border.Child = grid;
        return border;
    }

    private async void OnScanClick(object? sender, RoutedEventArgs e) => await _vm.ScanCleanAsync();
    private void OnSelectSafeClick(object? sender, RoutedEventArgs e) => _vm.SelectSafeCleanItems();
    private async void OnPurgeClick(object? sender, RoutedEventArgs e) => await _vm.TrashSelectedCleanItemsAsync();
    private void OnSearchChanged(object? sender, TextChangedEventArgs e) => _vm.CleanSearch = SearchBox.Text ?? string.Empty;
    private void OnFilterClick(object? sender, RoutedEventArgs e)
    {
        if (sender is Button { Tag: string tag })
            _vm.CleanFilter = tag;
    }
}

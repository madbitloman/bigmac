using Avalonia;
using Avalonia.Controls;
using Avalonia.Interactivity;
using Avalonia.Layout;
using Avalonia.Media;
using BigMac.App.ViewModels;
using BigMac.Core.Models;

namespace BigMac.App.Views;

public partial class DuplicatesView : UserControl
{
    private readonly MainViewModel _vm;

    public DuplicatesView() : this(new MainViewModel()) { }

    public DuplicatesView(MainViewModel vm)
    {
        InitializeComponent();
        _vm = vm;
        _vm.DuplicateGroups.CollectionChanged += (_, _) => Refresh();
        _vm.PropertyChanged += (_, e) =>
        {
            if (e.PropertyName == nameof(MainViewModel.DuplicateReclaimableBytes))
            {
                Refresh();
            }
        };
        Refresh();
    }

    private void Refresh()
    {
        bool hasGroups = _vm.DuplicateGroups.Count > 0;
        EmptyState.IsVisible = !hasGroups;
        SummaryCard.IsVisible = hasGroups;
        PurgeButton.IsEnabled = hasGroups && !_vm.IsBusy;

        ReclaimableFigure.Text = ByteFormat.Format(_vm.DuplicateReclaimableBytes);
        GroupCountFigure.Text = _vm.DuplicateGroups.Count.ToString();

        GroupsList.Children.Clear();
        foreach (var group in _vm.DuplicateGroups)
        {
            var card = new Border { Classes = { "card" } };
            var stack = new StackPanel { Spacing = 8 };

            var header = new Grid { ColumnDefinitions = ColumnDefinitions.Parse("*,Auto") };
            header.Children.Add(new TextBlock
            {
                Text = $"{group.Files.FirstOrDefault()?.FileName ?? "Group"} · {group.Files.Count} identical copies",
                Classes = { "card-title" }
            });
            var reclaim = new TextBlock
            {
                Text = $"Saves {ByteFormat.Format(group.ReclaimableBytes)}",
                Classes = { "mono" },
                Foreground = Brush.Parse("#5CB585"),
                FontWeight = FontWeight.SemiBold
            };
            Grid.SetColumn(reclaim, 1);
            header.Children.Add(reclaim);
            stack.Children.Add(header);

            foreach (var f in group.Files)
            {
                var row = new Border { Classes = { "row-surface" } };
                var rg = new Grid { ColumnDefinitions = ColumnDefinitions.Parse("Auto,10,*,10,Auto") };
                var pill = new Border
                {
                    CornerRadius = new CornerRadius(4),
                    Padding = new Thickness(7, 2),
                    Background = f.Keep ? Brush.Parse("#225CB585") : Brush.Parse("#24DF6B6B"),
                    Child = new TextBlock
                    {
                        Text = f.Keep ? "KEEP" : "RECYCLE",
                        FontSize = 10.5,
                        FontWeight = FontWeight.SemiBold,
                        Foreground = f.Keep ? Brush.Parse("#5CB585") : Brush.Parse("#DF6B6B")
                    }
                };
                var pathText = new TextBlock
                {
                    Text = f.Path,
                    Classes = { "mono" },
                    VerticalAlignment = VerticalAlignment.Center,
                    TextTrimming = TextTrimming.CharacterEllipsis
                };
                var sizeText = new TextBlock
                {
                    Text = ByteFormat.Format(group.FileSizeBytes),
                    Classes = { "mono" },
                    VerticalAlignment = VerticalAlignment.Center
                };
                Grid.SetColumn(pill, 0);
                Grid.SetColumn(pathText, 2);
                Grid.SetColumn(sizeText, 4);
                rg.Children.Add(pill);
                rg.Children.Add(pathText);
                rg.Children.Add(sizeText);
                row.Child = rg;
                stack.Children.Add(row);
            }

            card.Child = stack;
            GroupsList.Children.Add(card);
        }
    }

    private async void OnScanClick(object? sender, RoutedEventArgs e) => await _vm.ScanDuplicatesAsync();
    private async void OnPurgeClick(object? sender, RoutedEventArgs e) => await _vm.TrashDuplicateCopiesAsync();
}

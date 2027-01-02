using Avalonia;
using Avalonia.Controls.ApplicationLifetimes;
using Avalonia.Markup.Xaml;
using Avalonia.Media.Imaging;
using Avalonia.Styling;
using Avalonia.Threading;
using BigMac.App.ViewModels;
using BigMac.App.Views;

namespace BigMac.App;

public partial class App : Application
{
    public static string? SnapshotDir { get; set; }
    public static bool DemoMode { get; set; }

    public override void Initialize()
    {
        AvaloniaXamlLoader.Load(this);
    }

    public override void OnFrameworkInitializationCompleted()
    {
        var vm = new MainViewModel(demoMode: DemoMode);
        ApplyTheme(vm.Settings.ThemeMode);

        if (ApplicationLifetime is IClassicDesktopStyleApplicationLifetime desktop)
        {
            var win = new MainWindow(vm);
            desktop.MainWindow = win;

            if (!string.IsNullOrWhiteSpace(SnapshotDir))
            {
                win.Opened += async (_, _) =>
                {
                    await Task.Delay(350);
                    await CaptureSnapshotsAsync(win, vm, SnapshotDir!);
                    desktop.Shutdown(0);
                };
            }
        }

        base.OnFrameworkInitializationCompleted();
    }

    public void ApplyTheme(string mode)
    {
        RequestedThemeVariant = mode switch
        {
            "Light" => ThemeVariant.Light,
            "Dark" => ThemeVariant.Dark,
            _ => ThemeVariant.Default
        };
    }

    private static async Task CaptureSnapshotsAsync(MainWindow win, MainViewModel vm, string outDir)
    {
        Directory.CreateDirectory(outDir);
        string[] panes = ["overview", "clean", "duplicates", "apps", "adblock", "network", "security"];

        foreach (var pane in panes)
        {
            await Dispatcher.UIThread.InvokeAsync(() =>
            {
                vm.SelectedPane = pane;
                win.UpdateLayout();
            });
            await Task.Delay(180);

            await Dispatcher.UIThread.InvokeAsync(() =>
            {
                win.UpdateLayout();
                var pixelSize = new PixelSize((int)Math.Ceiling(win.Bounds.Width * 2), (int)Math.Ceiling(win.Bounds.Height * 2));
                if (pixelSize.Width <= 0 || pixelSize.Height <= 0)
                    pixelSize = new PixelSize(2320, 1480);

                using var rtb = new RenderTargetBitmap(pixelSize, new Vector(192, 192));
                rtb.Render(win);
                var file = Path.Combine(outDir, $"{pane}.png");
                rtb.Save(file);
                Console.WriteLine($"Snapshot saved: {file}");
            });
        }
    }
}

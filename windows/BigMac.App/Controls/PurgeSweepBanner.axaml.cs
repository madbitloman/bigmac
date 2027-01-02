using System.Diagnostics;
using Avalonia.Controls;
using Avalonia.Input;
using Avalonia.Interactivity;
using Avalonia.Media.Imaging;
using Avalonia.Platform;
using Avalonia.Threading;

namespace BigMac.App.Controls;

public partial class PurgeSweepBanner : UserControl
{
    public const int VariantCount = 3;
    private static readonly string[] VariantFolders = ["purge_sweep", "purge_airlock", "purge_shred"];
    private static readonly Bitmap?[][] VariantFrames = LoadAllVariants();

    private DispatcherTimer? _frameTimer;
    private DispatcherTimer? _dismissTimer;
    private int _frameIndex;
    private int _activeVariant;

    public event EventHandler? Dismissed;

    public PurgeSweepBanner()
    {
        InitializeComponent();
        var initFrames = VariantFrames[0];
        if (initFrames[11] is { } mid)
            SweepImage.Source = mid;
    }

    public void Play(string headline, string detail, int variantIndex, bool reducedMotion)
    {
        HeadlineText.Text = headline;
        DetailText.Text = detail;
        IsVisible = true;

        _frameTimer?.Stop();
        _dismissTimer?.Stop();

        _activeVariant = ((variantIndex % VariantCount) + VariantCount) % VariantCount;
        var frames = VariantFrames[_activeVariant];
        if (frames[0] is null)
            frames = VariantFrames[0];

        if (reducedMotion)
        {
            SweepImage.Source = frames[11] ?? frames[0];
            StartAutoDismissTimer();
            return;
        }

        _frameIndex = 0;
        SweepImage.Source = frames[0];
        _frameTimer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(42) }; // ~24 fps
        _frameTimer.Tick += (_, _) =>
        {
            _frameIndex++;
            if (_frameIndex >= frames.Length)
            {
                _frameTimer.Stop();
                SweepImage.Source = frames[^1] ?? frames[0];
                StartAutoDismissTimer();
                return;
            }
            SweepImage.Source = frames[_frameIndex] ?? frames[0];
        };
        _frameTimer.Start();
    }

    public void Hide()
    {
        _frameTimer?.Stop();
        _dismissTimer?.Stop();
        IsVisible = false;
    }

    private void StartAutoDismissTimer()
    {
        _dismissTimer?.Stop();
        _dismissTimer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(3400) }; // ~3.4s after playback
        _dismissTimer.Tick += (_, _) =>
        {
            _dismissTimer.Stop();
            Hide();
            Dismissed?.Invoke(this, EventArgs.Empty);
        };
        _dismissTimer.Start();
    }

    private void OnDismissClick(object? sender, RoutedEventArgs e)
    {
        Hide();
        Dismissed?.Invoke(this, EventArgs.Empty);
    }

    private void OnOpenRecycleBinClick(object? sender, RoutedEventArgs e)
    {
        try
        {
            if (OperatingSystem.IsWindows())
            {
                Process.Start(new ProcessStartInfo("explorer.exe", "shell:RecycleBinFolder") { UseShellExecute = true });
            }
        }
        catch { }
    }

    private void OnScrimPointerPressed(object? sender, PointerPressedEventArgs e)
    {
        Hide();
        Dismissed?.Invoke(this, EventArgs.Empty);
    }

    private void OnCardPointerPressed(object? sender, PointerPressedEventArgs e)
    {
        e.Handled = true;
    }

    private static Bitmap?[][] LoadAllVariants()
    {
        var packs = new Bitmap?[VariantFolders.Length][];
        for (int v = 0; v < VariantFolders.Length; v++)
        {
            var folder = VariantFolders[v];
            var arr = new Bitmap?[24];
            for (int i = 0; i < 24; i++)
            {
                try
                {
                    var uri = new Uri($"avares://BigMac/Assets/{folder}/frame_{i:D2}.png");
                    if (AssetLoader.Exists(uri))
                    {
                        using var stream = AssetLoader.Open(uri);
                        arr[i] = new Bitmap(stream);
                    }
                }
                catch { }
            }
            packs[v] = arr;
        }
        return packs;
    }
}

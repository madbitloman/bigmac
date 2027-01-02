using Avalonia;
using Avalonia.Controls;
using Avalonia.Interactivity;
using BigMac.App.ViewModels;

namespace BigMac.App.Views;

public partial class SettingsWindow : Window
{
    private readonly MainViewModel _vm;

    public SettingsWindow() : this(new MainViewModel()) { }

    public SettingsWindow(MainViewModel vm)
    {
        InitializeComponent();
        _vm = vm;

        ThemeBox.SelectedIndex = _vm.Settings.ThemeMode switch
        {
            "Light" => 1,
            "System" => 2,
            _ => 0
        };
        ReducedMotionCheck.IsChecked = _vm.Settings.ReducedMotion;
        AiEnabledCheck.IsChecked = _vm.Settings.AiTriageEnabled;
        AiProviderBox.SelectedIndex = _vm.Settings.AiProvider == "OpenAICompatible" ? 1 : 0;
        AiModelBox.Text = _vm.Settings.AiModel;
        AiBaseUrlBox.Text = _vm.Settings.AiBaseUrl;
    }

    private void OnCancelClick(object? sender, RoutedEventArgs e) => Close();

    private void OnSaveClick(object? sender, RoutedEventArgs e)
    {
        _vm.Settings.ThemeMode = ThemeBox.SelectedIndex switch
        {
            1 => "Light",
            2 => "System",
            _ => "Dark"
        };
        _vm.Settings.ReducedMotion = ReducedMotionCheck.IsChecked == true;
        _vm.Settings.AiTriageEnabled = AiEnabledCheck.IsChecked == true;
        _vm.Settings.AiProvider = AiProviderBox.SelectedIndex == 1 ? "OpenAICompatible" : "Anthropic";
        _vm.Settings.AiModel = AiModelBox.Text?.Trim() ?? "claude-haiku-4-5-20251001";
        _vm.Settings.AiBaseUrl = AiBaseUrlBox.Text?.Trim() ?? "https://api.openai.com/v1";
        _vm.SaveSettings();

        if (Application.Current is App app)
            app.ApplyTheme(_vm.Settings.ThemeMode);

        Close();
    }
}

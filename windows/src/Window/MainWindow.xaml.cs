using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Interop;

namespace FileOrganizer;

public sealed record Section(string Name, string Icon, UserControl Page);

public partial class MainWindow : Window
{
    [DllImport("dwmapi.dll")]
    private static extern int DwmSetWindowAttribute(nint window, int what, in int value, int size);

    public MainWindow()
    {
        InitializeComponent();
        // small screens: never open bigger than the screen
        Height = Math.Min(Height, SystemParameters.WorkArea.Height);
        Width = Math.Min(Width, SystemParameters.WorkArea.Width);
        Section[] all = [new("Clean Up", "sparkles", new CleanUpPage()), new("Browse", "browse", new BrowsePage()),
            new("History", "history", new HistoryPage()), new("Settings", "gear", new SettingsPage())];
        foreach (var s in all)
        {
            s.Page.Visibility = Visibility.Collapsed;
            Pages.Children.Add(s.Page);
        }
        Sections.ItemsSource = all;
        Go("Clean Up");
        SourceInitialized += (_, _) => MatchBorder();
        Theme.Switched += MatchBorder;
        StateChanged += (_, _) =>
        {
            // a maximized window reaches a little past the screen
            Root.Margin = WindowState == WindowState.Maximized ? new Thickness(7) : default;
            MaxButton.Content = WindowState == WindowState.Maximized ? "\uE923" : "\uE922";
        };
    }

    private void MatchBorder() => DwmSetWindowAttribute(new WindowInteropHelper(this).Handle, 20 /* dark border */, Theme.Dark ? 1 : 0, sizeof(int));

    public static MainWindow Current => (MainWindow)Application.Current.MainWindow;
    public T Page<T>() => Pages.Children.OfType<T>().First();

    public void Go(string section) => Sections.SelectedItem = Sections.Items.Cast<Section>().First(s => s.Name == section);

    private void SectionPicked(object sender, SelectionChangedEventArgs e)
    {
        if (Sections.SelectedItem is not Section picked) return;
        foreach (UserControl p in Pages.Children) p.Visibility = p == picked.Page ? Visibility.Visible : Visibility.Collapsed;
        PageTitle.Text = picked.Name;
    }

    public void ComeToFront()
    {
        if (WindowState == WindowState.Minimized) WindowState = WindowState.Normal;
        Activate();
    }

    private void ToggleSidebar(object sender, RoutedEventArgs e)
    {
        var hide = Side.Visibility == Visibility.Visible;
        Side.Visibility = hide ? Visibility.Collapsed : Visibility.Visible;
        ShowSide.Visibility = hide ? Visibility.Visible : Visibility.Collapsed;
    }

    private void Minimize(object sender, RoutedEventArgs e) => WindowState = WindowState.Minimized;
    private void Maximize(object sender, RoutedEventArgs e) => WindowState = WindowState == WindowState.Maximized ? WindowState.Normal : WindowState.Maximized;
    private void CloseWindow(object sender, RoutedEventArgs e) => Close();

    /// Moving files takes a moment, and closing halfway would leave the job half done.
    protected override void OnClosing(CancelEventArgs e)
    {
        base.OnClosing(e);
        if (App.Org.Phase == Phase.Applying) e.Cancel = true;
        else App.Org.Cancel();
    }
}

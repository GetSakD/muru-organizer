using System.Windows;
using System.Windows.Threading;

namespace FileOrganizer;

public partial class App : Application
{
    public static Organizer Org { get; private set; } = null!;
    public static Updater Updater { get; } = new();
    private readonly string[] _args;
    private readonly OnlyOne _one;

    public App(string[] args, OnlyOne one) => (_args, _one) = (args, one);

    protected override void OnStartup(StartupEventArgs e)
    {
        base.OnStartup(e);
        Org = new Organizer();
        Theme.Follow();
        var window = new MainWindow();
        MainWindow = window;
        _one.WhenAsked(() => Dispatcher.BeginInvoke(window.ComeToFront));
        window.ContentRendered += (_, _) =>
        {
            // tells the installer that this version opens fine
            if (_args is ["--started", var sign]) File.WriteAllText(sign, "");
            if (_args is ["--message", var text]) MessageBox.Show(window, text, "File Organizer");
        };
        window.Show();
        _ = Org.AI.Prepare();
        var minute = new DispatcherTimer { Interval = TimeSpan.FromMinutes(1) };
        minute.Tick += async (_, _) => await Updater.Tick(Org.IsBusy);
        minute.Start();
        _ = Updater.Tick(false);
    }
}

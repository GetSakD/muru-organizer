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
        // an update that can't open must close, so the installer can put the old version back
        if (_args is not ["--started", _]) DispatcherUnhandledException += (_, problem) =>
        {
            problem.Handled = true;
            try { File.AppendAllText(Path.Combine(Store.Dir, "errors.txt"), $"{DateTime.Now:s} {Installer.Version}\n{problem.Exception}\n\n"); }
            catch (Exception x) when (x is IOException or UnauthorizedAccessException) { }
            MessageBox.Show($"Something went wrong: {problem.Exception.Message}\n\nYour files are safe, and every move is in History.", "File Organizer");
            if (MainWindow is not { IsVisible: true }) Shutdown(1);
        };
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

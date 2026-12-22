using System.Runtime.InteropServices;
using System.Text;

namespace FileOrganizer;

/// Opens the window, or runs one cleanup in the terminal:
///   FileOrganizer --preview FOLDER
///   FileOrganizer --clean FOLDER [--rule "leave zip files alone"] [--redo] [--ollama MODEL]
///   FileOrganizer --undo
///   FileOrganizer --update
public static class Program
{
    [DllImport("kernel32.dll")] private static extern bool AttachConsole(int process);
    [DllImport("kernel32.dll")] private static extern nint GetStdHandle(int which);

    [STAThread]
    public static int Main(string[] args)
    {
        var command = args.FirstOrDefault() ?? "";
        if (command is "" or "--started" or "--message") return OpenWindow(args);

        // a window app has no terminal of its own, so borrow the one it was started from
        if (GetStdHandle(-11) is 0 or -1) AttachConsole(-1);
        Console.OutputEncoding = new UTF8Encoding(false);
        return command switch
        {
            "--install" => Installer.Install(args is [_, "--after", var id, ..] && int.TryParse(id, out var pid) ? pid : 0, open: !args.Contains("--quiet")),
            "--uninstall" => Installer.Uninstall(quiet: args.Contains("--quiet")),
            "--preview" or "--clean" or "--undo" or "--update" => Task.Run(() => Terminal(args)).GetAwaiter().GetResult(),
            _ => Fail($"I don't know {command}"),
        };
    }

    private static int OpenWindow(string[] args)
    {
        using var one = OnlyOne.Claim();
        if (one == null) { OnlyOne.ShowOther(); return 0; }
        var app = new App(args, one);
        app.InitializeComponent();
        return app.Run();
    }

    private static int Fail(string why)
    {
        Console.Error.WriteLine(why);
        return 2;
    }

    private static async Task<int> Terminal(string[] args)
    {
        using var one = OnlyOne.Claim();
        if (one == null) return Fail("File Organizer is open. Close it first.");
        if (args[0] == "--update")
        {
            var updater = new Updater();
            await updater.Check();
            Console.WriteLine(updater.Message);
            if (updater.State == UpdateState.Available)
            {
                var installing = await updater.Install();
                Console.WriteLine(updater.Message);
                if (!installing) return 1;
            }
            return updater.State == UpdateState.Failed ? 1 : 0;
        }
        var org = new Organizer();
        if (args[0] == "--undo")
        {
            Console.WriteLine(org.History.FirstOrDefault(r => !r.Undone) is { } last ? await org.Undo(last) : "Nothing to undo.");
            return 0;
        }
        if (args.Length < 2 || args[1].StartsWith("--")) return Fail("Which folder?");
        var extra = new List<string>();
        for (var i = 2; i < args.Length; i++)
            switch (args[i])
            {
                case "--rule" when i + 1 < args.Length: extra.Add(args[++i]); break;
                case "--ollama" when i + 1 < args.Length: org.AI.OnlyModel = args[++i]; break;
                case "--redo": org.Redo = true; break;
                default: return Fail($"I don't know {args[i]}");
            }
        var folder = Path.GetFullPath(args[1].StartsWith('~') ? KnownFolders.Home + args[1][1..] : args[1]);
        await org.Scan(folder, extra);
        foreach (var p in org.Plan)
            Console.WriteLine($"{Path.GetRelativePath(folder, p.Source)}  ->  {Path.Combine(Path.GetRelativePath(folder, p.DestDir), p.NewName)}{(p.Unsure ? "  (not sure)" : "")}");
        if (args[0] == "--clean" && org.Phase == Phase.Review) await org.Apply();
        if (org.Phase == Phase.Done) Console.WriteLine(org.Message);
        return org.Failed ? 1 : 0;
    }
}

/// Keeps two copies from moving files at the same time.
public sealed class OnlyOne : IDisposable
{
    private static readonly string Name = @"Local\FileOrganizer-" + Convert.ToHexString(
        System.Security.Cryptography.SHA256.HashData(Encoding.UTF8.GetBytes(Store.Dir.ToLowerInvariant())))[..12];

    private readonly EventWaitHandle _mine;
    private OnlyOne(EventWaitHandle mine) => _mine = mine;

    /// Null when another copy is running.
    public static OnlyOne? Claim()
    {
        var e = new EventWaitHandle(false, EventResetMode.AutoReset, Name, out var first);
        if (first) return new(e);
        e.Dispose();
        return null;
    }

    /// Asks the copy that is already open to come to the front.
    public static void ShowOther()
    {
        if (!EventWaitHandle.TryOpenExisting(Name, out var e)) return;
        using (e) e.Set();
    }

    public void WhenAsked(Action show) => ThreadPool.RegisterWaitForSingleObject(_mine, (_, _) => show(), null, Timeout.Infinite, false);

    public void Dispose() => _mine.Dispose();
}

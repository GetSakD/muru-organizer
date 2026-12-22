using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;
using System.Windows;
using Microsoft.Win32;

namespace FileOrganizer;

/// Puts the app in place, replaces it with a newer one, and takes it away again. Nothing here needs admin rights.
/// The new version does its own installing. If Windows refuses to run it, nothing has been changed yet.
public static class Installer
{
    private const string UninstallKey = @"Software\Microsoft\Windows\CurrentVersion\Uninstall\";
    private const string Exe = "FileOrganizer.exe";
    private const string AppName = "File Organizer";
    private const string OtherName = "File Organizer (muru-organizer)";

    private static string Here => Path.TrimEndingDirectorySeparator(AppContext.BaseDirectory);
    public static string Version => FileVersionInfo.GetVersionInfo(Environment.ProcessPath!).ProductVersion ?? "0";

    /// A different program can have the same name. Only a folder that is empty or has our app in it is ours to use.
    private static bool IsOurs(string dir)
    {
        var exe = Path.Combine(dir, Exe);
        return File.Exists(exe) && FileVersionInfo.GetVersionInfo(exe) is { CompanyName: "muru-organizer", ProductName: AppName };
    }

    private static string Programs => Path.Combine(KnownFolders.LocalAppData, "Programs");

    private static string Home()
    {
        var dir = Path.Combine(Programs, AppName);
        return IsOurs(dir) || !Directory.Exists(dir) || !Directory.EnumerateFileSystemEntries(dir).Any() ? dir : Path.Combine(Programs, OtherName);
    }

    /// Runs from the unpacked download. Copies itself into place and opens the installed app.
    /// `waitFor` is the old version that is closing right now, or 0.
    public static int Install(int waitFor, bool open)
    {
        var home = Home();
        string fresh = home + ".new", old = home + ".old";
        try
        {
            if (waitFor != 0) WaitForExit(waitFor);
            // a leftover from an update that was cut off: the old version is still good
            if (!Directory.Exists(home) && Directory.Exists(old)) Directory.Move(old, home);
            if (Running(home)) throw new IOException("File Organizer is open. Close it and try again");
            foreach (var dir in new[] { fresh, old }) if (Directory.Exists(dir)) Directory.Delete(dir, true);
            CopyFolder(Here, fresh);
            if (Directory.Exists(home)) Move(home, old);
            try { Move(fresh, home); }
            catch { if (Directory.Exists(old)) Move(old, home); throw; }
            Register(home);
            if (open && !OpensFine(home))
            {
                // set the new version aside first: Windows can hold on to files of a program that just closed
                Move(home, fresh);
                if (Directory.Exists(old)) Move(old, home);
                try { Directory.Delete(fresh, true); }
                catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }   // the next update tries again
                if (!Directory.Exists(home)) throw new IOException("the new version didn't open");
                Start(home, "--message", "The update didn't open, so the version you had is back.");
                return 1;
            }
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or InvalidOperationException or System.ComponentModel.Win32Exception)
        {
            var why = $"File Organizer couldn't be installed: {e.Message.TrimEnd('.')}.";
            Console.Error.WriteLine(why);
            if (open && waitFor != 0 && IsOurs(home)) Start(home, "--message", why);
            return 1;
        }
        try { if (Directory.Exists(old)) Directory.Delete(old, true); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }   // the next update tries again
        Console.WriteLine($"File Organizer {Version} is installed in {home}");
        return 0;
    }

    private static void WaitForExit(int id)
    {
        try
        {
            using var p = Process.GetProcessById(id);
            if (!p.WaitForExit(30_000)) throw new IOException("the old version is still open");
        }
        catch (ArgumentException) { }   // already gone
    }

    private static bool Running(string dir) => Process.GetProcessesByName("FileOrganizer").Any(p =>
    {
        using (p)
            try { return p.Id != Environment.ProcessId && Disk.Contains(dir, p.MainModule!.FileName); }
            catch (Exception e) when (e is System.ComponentModel.Win32Exception or InvalidOperationException) { return false; }
    });

    /// Virus scanners hold on to new files for a moment, so a move gets a few tries.
    private static void Move(string from, string to)
    {
        for (var i = 0; ; i++)
            try { Directory.Move(from, to); return; }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException && i < 20) { Thread.Sleep(500); }
    }

    private static void CopyFolder(string from, string to)
    {
        Directory.CreateDirectory(to);
        foreach (var f in Directory.GetFiles(from)) File.Copy(f, Path.Combine(to, Path.GetFileName(f)));
        foreach (var d in Directory.GetDirectories(from)) CopyFolder(d, Path.Combine(to, Path.GetFileName(d)));
    }

    /// Opened through Windows, so it doesn't hold on to the terminal that ran the installer.
    private static Process? Start(string dir, params string[] args) =>
        Process.Start(new ProcessStartInfo(Path.Combine(dir, Exe), args) { UseShellExecute = true, WorkingDirectory = dir });

    /// Opens the installed app and waits until its window is up.
    private static bool OpensFine(string dir)
    {
        var sign = Path.Combine(Path.GetTempPath(), $"file-organizer-{Guid.NewGuid():N}");
        try
        {
            using var p = Start(dir, "--started", sign);
            for (var i = 0; i < 120; i++)
            {
                if (File.Exists(sign)) return true;
                if (p!.HasExited) return false;
                Thread.Sleep(500);
            }
            p!.Kill();
            p.WaitForExit();
            return false;
        }
        catch (System.ComponentModel.Win32Exception) { return false; }
        finally { File.Delete(sign); }
    }

    // MARK: Start menu and Installed apps

    private static string ShortcutPath(string home) =>
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Programs), Path.GetFileName(home) + ".lnk");

    private static void Register(string home)
    {
        var exe = Path.Combine(home, Exe);
        Shortcut.Write(ShortcutPath(home), exe, home);
        using var key = Registry.CurrentUser.CreateSubKey(UninstallKey + Path.GetFileName(home));
        key.SetValue("DisplayName", AppName);
        key.SetValue("DisplayVersion", Version);
        key.SetValue("Publisher", "muru-organizer");
        key.SetValue("DisplayIcon", exe);
        key.SetValue("InstallLocation", home);
        key.SetValue("UninstallString", $"\"{exe}\" --uninstall");
        key.SetValue("QuietUninstallString", $"\"{exe}\" --uninstall --quiet");
        key.SetValue("URLInfoAbout", "https://github.com/GetSakD/muru-organizer");
        key.SetValue("NoModify", 1);
        key.SetValue("NoRepair", 1);
        key.SetValue("EstimatedSize", (int)(new DirectoryInfo(home).EnumerateFiles("*", SearchOption.AllDirectories).Sum(f => f.Length) / 1024));
    }

    /// Removes the app. The files it organized are never touched, and the undo history only goes when the person says so.
    public static int Uninstall(bool quiet)
    {
        var name = Path.GetFileName(Here);
        using (var key = Registry.CurrentUser.OpenSubKey(UninstallKey + name))
            if (key?.GetValue("InstallLocation") is not string where || !Disk.Same(where, Here))
            {
                // running from an unpacked download: there is nothing to uninstall, and this folder may hold other things
                if (!quiet) MessageBox.Show("This copy of File Organizer isn't installed. You can just delete its folder.", AppName);
                return 1;
            }
        if (Running(Here))
        {
            if (!quiet) MessageBox.Show("File Organizer is open. Close it first, then uninstall it.", AppName);
            return 1;
        }
        var forget = false;
        if (!quiet)
        {
            if (MessageBox.Show("Remove File Organizer from this PC?\n\nYour organized files stay exactly where they are.", AppName,
                    MessageBoxButton.OKCancel, MessageBoxImage.Question) != MessageBoxResult.OK) return 1;
            forget = MessageBox.Show("Also delete your settings and undo history?\n\nWithout the history, earlier cleanups can't be undone anymore, even if you install the app again.",
                AppName, MessageBoxButton.YesNo, MessageBoxImage.Warning, MessageBoxResult.No) == MessageBoxResult.Yes;
        }
        File.Delete(ShortcutPath(Here));
        Registry.CurrentUser.DeleteSubKeyTree(UninstallKey + name, false);
        if (forget)
            foreach (var part in new[] { "History", "Data", "settings.json" })
            {
                var path = Path.Combine(Store.Dir, part);
                if (Directory.Exists(path)) Directory.Delete(path, true); else File.Delete(path);
            }
        // a running app can't delete itself, so a small command does it a moment later
        Process.Start(new ProcessStartInfo("cmd.exe", $"/d /c \"for /l %i in (1,1,20) do @if exist \"{Here}\" (ping -n 2 127.0.0.1 >nul & rmdir /s /q \"{Here}\" 2>nul)\"")
        {
            CreateNoWindow = true, UseShellExecute = false, WorkingDirectory = Path.GetTempPath(),
        })?.Dispose();
        return 0;
    }
}

/// Makes a Start menu shortcut.
internal static class Shortcut
{
    [ComImport, Guid("00021401-0000-0000-C000-000000000046")]
    private class ShellLink;

    [ComImport, Guid("000214F9-0000-0000-C000-000000000046"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IShellLinkW
    {
        void GetPath(nint file, int size, nint find, uint flags);
        void GetIDList(out nint list);
        void SetIDList(nint list);
        void GetDescription(nint text, int size);
        void SetDescription([MarshalAs(UnmanagedType.LPWStr)] string text);
        void GetWorkingDirectory(nint dir, int size);
        void SetWorkingDirectory([MarshalAs(UnmanagedType.LPWStr)] string dir);
        void GetArguments(nint args, int size);
        void SetArguments([MarshalAs(UnmanagedType.LPWStr)] string args);
        void GetHotkey(out short key);
        void SetHotkey(short key);
        void GetShowCmd(out int show);
        void SetShowCmd(int show);
        void GetIconLocation(nint path, int size, out int index);
        void SetIconLocation([MarshalAs(UnmanagedType.LPWStr)] string path, int index);
        void SetRelativePath([MarshalAs(UnmanagedType.LPWStr)] string path, uint reserved);
        void Resolve(nint window, uint flags);
        void SetPath([MarshalAs(UnmanagedType.LPWStr)] string file);
    }

    public static void Write(string path, string exe, string dir)
    {
        var link = (IShellLinkW)new ShellLink();
        link.SetPath(exe);
        link.SetWorkingDirectory(dir);
        link.SetDescription("Sorts messy folders with AI that runs on this PC");
        ((System.Runtime.InteropServices.ComTypes.IPersistFile)link).Save(path, true);
    }
}

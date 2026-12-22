using System.Runtime.InteropServices;

namespace FileOrganizer;

/// Looking at files and folders the way Windows needs it.
public static class Disk
{
    // OFFLINE, RECALL_ON_OPEN and RECALL_ON_DATA_ACCESS: OneDrive and others put these on files that are not on this PC yet
    private const FileAttributes CloudOnly = (FileAttributes)(0x1000 | 0x40000 | 0x400000);

    [DllImport("shlwapi.dll", CharSet = CharSet.Unicode)]
    private static extern int StrCmpLogicalW(string a, string b);

    /// The order File Explorer uses: "Lab 2" before "Lab 10".
    public static readonly IComparer<string> NaturalOrder = Comparer<string>.Create(StrCmpLogicalW);

    public static bool Same(string a, string b) => Trim(a).Equals(Trim(b), StringComparison.OrdinalIgnoreCase);

    /// True when `path` is `folder` or something inside it.
    public static bool Contains(string folder, string path) => (Trim(path) + "\\").StartsWith(Trim(folder) + "\\", StringComparison.OrdinalIgnoreCase);

    private static string Trim(string p) => p.TrimEnd('\\', '/');

    /// Where a folder really is, when the path goes through a shortcut folder (a junction).
    public static string RealPath(string path)
    {
        try { return Directory.ResolveLinkTarget(path, true)?.FullName ?? Path.GetFullPath(path); }
        catch (IOException) { return Path.GetFullPath(path); }
    }

    public static bool Exists(string path) => File.Exists(path) || Directory.Exists(path);

    public static bool IsHidden(FileSystemInfo f) =>
        (f.Attributes & (FileAttributes.Hidden | FileAttributes.System)) != 0 || f.Name.StartsWith('.') || f.Name.StartsWith("~$");

    /// A symbolic link or a junction. A OneDrive file is a reparse point too, but it has no link target.
    public static bool IsLink(FileSystemInfo f) => (f.Attributes & FileAttributes.ReparsePoint) != 0 && f.LinkTarget != null;

    public static bool IsCloudOnly(FileSystemInfo f) => (f.Attributes & CloudOnly) != 0;

    /// Everything in a folder except hidden things and links, in File Explorer's order. Empty when the folder can't be read.
    public static List<FileSystemInfo> Visible(string dir)
    {
        try
        {
            return [.. new DirectoryInfo(dir).EnumerateFileSystemInfos("*", new EnumerationOptions { AttributesToSkip = 0, IgnoreInaccessible = true })
                .Where(f => !IsHidden(f) && !IsLink(f)).OrderBy(f => f.Name, NaturalOrder)];
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return []; }
    }

    /// Every visible file inside a folder, at any depth. Never follows links.
    public static IEnumerable<FileInfo> FilesInside(string dir) => Inside(dir).OfType<FileInfo>();

    public static IEnumerable<FileSystemInfo> Inside(string dir)
    {
        var todo = new Queue<string>([dir]);
        while (todo.TryDequeue(out var d))
            foreach (var f in Visible(d))
            {
                if (f is DirectoryInfo) todo.Enqueue(f.FullName);
                yield return f;
            }
    }

    /// Writes a file so that it is either all there or not there at all.
    public static void WriteWhole(string path, byte[] data)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        var tmp = path + ".new";
        using (var f = new FileStream(tmp, FileMode.Create))
        {
            f.Write(data);
            f.Flush(true);
        }
        File.Move(tmp, path, true);
    }
}

/// The real places of Desktop, Downloads and the rest. OneDrive and people move them, so they are never guessed.
public static class KnownFolders
{
    [DllImport("shell32.dll", CharSet = CharSet.Unicode, PreserveSig = true)]
    private static extern int SHGetKnownFolderPath(in Guid id, uint flags, nint token, out nint path);

    private static string Get(string id)
    {
        var ok = SHGetKnownFolderPath(new Guid(id), 0x4000 /* don't check that it exists */, 0, out var p) == 0;
        try { return ok ? Marshal.PtrToStringUni(p) ?? "" : ""; }
        finally { Marshal.FreeCoTaskMem(p); }
    }

    public static readonly string Desktop = Get("B4BFCC3A-DB2C-424C-B029-7FE99A87C641");
    public static readonly string Downloads = Get("374DE290-123F-4565-9164-39C4925E467B");
    public static readonly string Documents = Get("FDD39AD0-238F-46AF-ADB4-6C85480369C7");
    public static readonly string Pictures = Get("33E28130-4E1E-4676-835A-98395C3BC3BB");
    public static readonly string Videos = Get("18989B1D-99B5-455B-841C-AB7C74E4DDFC");
    public static readonly string Music = Get("4BD8D571-6D19-48D3-BE97-422220080E43");
    public static readonly string Screenshots = Get("B7BEDE81-DF94-4682-A7D8-57A52620B86F");
    public static readonly string Home = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
    public static readonly string LocalAppData = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);

    public static readonly string[] Main = [.. new[] { Desktop, Downloads, Documents, Pictures, Videos, Music }.Where(p => p != "")];

    public static readonly string[] System =
    [
        .. new[]
        {
            Environment.GetFolderPath(Environment.SpecialFolder.Windows),
            Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles),
            Environment.GetFolderPath(Environment.SpecialFolder.ProgramFilesX86),
            Environment.GetEnvironmentVariable("ProgramW6432") ?? "",
            Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData),
            Path.Combine(Home, "AppData"),
        }.Where(p => p != ""),
    ];

    public static bool IsMain(string path) => Main.Any(p => Disk.Same(p, path));
}

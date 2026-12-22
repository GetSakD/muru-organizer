using System.Runtime.InteropServices;
using System.Text;
using System.Windows;
using System.Windows.Media;
using System.Windows.Media.Imaging;

namespace FileOrganizer;

/// The marker and the colored icon on the top folders this app made or filled. Later cleanups leave marked folders alone.
public static class FolderLook
{
    private const string Marker = ".file-organizer";
    private const string Section = "[FileOrganizer]";

    [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
    private static extern void SHChangeNotify(int what, uint flags, string item, nint other);

    public static bool IsOurs(string dir) => File.Exists(Path.Combine(dir, Marker));

    /// Our own hidden files don't count as something inside a folder. A desktop.ini that Windows or the person made does.
    public static bool IsOurFile(string path) => Path.GetFileName(path) == Marker || IsOurIni(path);

    private static bool IsOurIni(string path)
    {
        try { return Path.GetFileName(path).Equals("desktop.ini", StringComparison.OrdinalIgnoreCase) && File.ReadAllText(path).Contains(Section); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return false; }
    }

    /// Icons people set themselves are never replaced. Only how a folder looks is at stake, so problems are ignored.
    public static void Decorate(string dir, string type)
    {
        try
        {
            WriteHidden(Path.Combine(dir, Marker), "File Organizer made this folder, so it leaves the files in it alone.\r\n", FileAttributes.Hidden);
            var ini = Path.Combine(dir, "desktop.ini");
            if (File.Exists(ini) && !IsOurIni(ini)) return;
            WriteHidden(ini, $"[.ShellClassInfo]\r\nIconResource={IconFile(type)},0\r\n{Section}\r\nType={type}\r\n", FileAttributes.Hidden | FileAttributes.System);
            File.SetAttributes(dir, File.GetAttributes(dir) | FileAttributes.ReadOnly);   // on a folder this only means "read desktop.ini"
            SHChangeNotify(0x1000 /* the folder changed */, 0x5 /* it's a path */, dir, 0);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }

    private static void WriteHidden(string path, string text, FileAttributes look)
    {
        if (File.Exists(path)) File.SetAttributes(path, FileAttributes.Normal);
        File.WriteAllText(path, text, Encoding.Unicode);
        File.SetAttributes(path, look);
    }

    /// Takes away the marker and the icon, and nothing else.
    public static void Remove(string dir)
    {
        try
        {
            if (!Directory.Exists(dir)) return;
            foreach (var name in new[] { Marker, "desktop.ini" })
            {
                var path = Path.Combine(dir, name);
                if (!File.Exists(path) || !IsOurFile(path)) continue;
                File.SetAttributes(path, FileAttributes.Normal);
                File.Delete(path);
                if (name != Marker) File.SetAttributes(dir, File.GetAttributes(dir) & ~FileAttributes.ReadOnly);
            }
            SHChangeNotify(0x1000, 0x5, dir, 0);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }

    // MARK: the icon

    private static string IconFile(string type)
    {
        var t = Taxonomy.Type(type) ?? Taxonomy.Type(Taxonomy.Other)!;
        var path = Path.Combine(Store.Dir, "Icons", t.Name + ".ico");
        if (File.Exists(path)) return path;
        byte[] icon = [];
        // drawing needs its own kind of thread
        var draw = new Thread(() => icon = MakeIcon(t));
        draw.SetApartmentState(ApartmentState.STA);
        draw.Start();
        draw.Join();
        Disk.WriteWhole(path, icon);
        return path;
    }

    private static byte[] MakeIcon(TypeFolder t)
    {
        int[] sizes = [16, 24, 32, 48, 64, 256];
        var pictures = sizes.Select(s => Draw(t, s)).ToList();
        using var ms = new MemoryStream();
        using var w = new BinaryWriter(ms);
        w.Write((short)0); w.Write((short)1); w.Write((short)sizes.Length);
        var at = 6 + 16 * sizes.Length;
        foreach (var (size, png) in sizes.Zip(pictures))
        {
            w.Write((byte)size); w.Write((byte)size); w.Write((short)0); w.Write((short)1); w.Write((short)32);
            w.Write(png.Length); w.Write(at);
            at += png.Length;
        }
        foreach (var png in pictures) w.Write(png);
        return ms.ToArray();
    }

    private static byte[] Draw(TypeFolder t, int size)
    {
        var color = (Color)ColorConverter.ConvertFromString(t.Light);
        var front = new LinearGradientBrush(Mix(color, Colors.White, 0.12f), color, 90);
        var visual = new DrawingVisual();
        using (var dc = visual.RenderOpen())
        {
            dc.PushTransform(new ScaleTransform(size / 256.0, size / 256.0));
            dc.DrawGeometry(new SolidColorBrush(Mix(color, Colors.Black, 0.18f)), null,
                Geometry.Parse("M12,62 a18,18 0 0 1 18,-18 h62 a18,18 0 0 1 13,6 l14,14 h107 a18,18 0 0 1 18,18 v60 h-232 z"));
            dc.DrawRoundedRectangle(front, null, new Rect(12, 82, 232, 136), 18, 18);
            if (size >= 32)
            {
                dc.PushTransform(new MatrixTransform(0.36, 0, 0, 0.36, 128 - 46, 150 - 46));
                dc.DrawGeometry(new SolidColorBrush(Color.FromArgb(235, 255, 255, 255)), null, Geometry.Parse(SymbolPaths.All[t.Symbol]));
                dc.Pop();
            }
            dc.Pop();
        }
        var bitmap = new RenderTargetBitmap(size, size, 96, 96, PixelFormats.Pbgra32);
        bitmap.Render(visual);
        var png = new PngBitmapEncoder { Frames = { BitmapFrame.Create(bitmap) } };
        using var ms = new MemoryStream();
        png.Save(ms);
        return ms.ToArray();
    }

    private static Color Mix(Color a, Color b, float part) => a * (1 - part) + b * part;
}

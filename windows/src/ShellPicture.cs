using System.Runtime.InteropServices;
using System.Windows.Media;
using System.Windows.Media.Imaging;

namespace FileOrganizer;

/// Icons and previews from File Explorer itself.
public static class ShellPicture
{
    [ComImport, Guid("bcc18b79-ba16-442f-80c4-8a59c30c463b"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IShellItemImageFactory
    {
        [PreserveSig] int GetImage(long size, int flags, out nint bitmap);
    }

    [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
    private static extern int SHCreateItemFromParsingName(string path, nint context, in Guid id, [MarshalAs(UnmanagedType.Interface)] out IShellItemImageFactory? item);

    [StructLayout(LayoutKind.Sequential)]
    private struct Bitmap { public int Type, Width, Height, WidthBytes; public short Planes, BitsPixel; public nint Bits; }

    [StructLayout(LayoutKind.Sequential)]
    private struct BitmapInfo { public int Size, Width, Height; public short Planes, BitCount; public int Compression, SizeImage, X, Y, Used, Important, Color; }

    [DllImport("gdi32.dll")] private static extern int GetObject(nint h, int size, out Bitmap b);
    [DllImport("gdi32.dll")] private static extern int GetDIBits(nint dc, nint bitmap, int start, int lines, byte[] bits, ref BitmapInfo info, int usage);
    [DllImport("gdi32.dll")] private static extern bool DeleteObject(nint h);
    [DllImport("user32.dll")] private static extern nint GetDC(nint window);
    [DllImport("user32.dll")] private static extern int ReleaseDC(nint window, nint dc);

    /// The file's own icon, like File Explorer shows it.
    public static BitmapSource? Icon(string path, int size) => Get(path, size, 0x4 /* icon only */);

    /// A preview of what's inside, or null when Windows can't make one.
    public static BitmapSource? Thumbnail(string path, int size) => Get(path, size, 0x8 /* thumbnail only */);

    private static BitmapSource? Get(string path, int size, int flags)
    {
        nint h = 0;
        try
        {
            if (SHCreateItemFromParsingName(path, 0, typeof(IShellItemImageFactory).GUID, out var item) != 0 || item == null) return null;
            if (item.GetImage((long)size << 32 | (uint)size, flags, out h) != 0 || h == 0) return null;
            GetObject(h, Marshal.SizeOf<Bitmap>(), out var b);
            var info = new BitmapInfo { Size = 40, Width = b.Width, Height = -b.Height, Planes = 1, BitCount = 32 };   // negative: top row first
            var bits = new byte[b.Width * b.Height * 4];
            var dc = GetDC(0);
            var lines = GetDIBits(dc, h, 0, b.Height, bits, ref info, 0);
            ReleaseDC(0, dc);
            if (lines == 0) return null;
            var alpha = false;
            for (var i = 3; i < bits.Length && !alpha; i += 4) alpha = bits[i] != 0;
            var picture = BitmapSource.Create(b.Width, b.Height, 96, 96, alpha ? PixelFormats.Pbgra32 : PixelFormats.Bgr32, null, bits, b.Width * 4);
            picture.Freeze();
            return picture;
        }
        catch (Exception e) when (e is COMException or InvalidCastException or ArgumentException) { return null; }
        finally { if (h != 0) DeleteObject(h); }
    }

    public static byte[] ToPng(BitmapSource picture)
    {
        var png = new PngBitmapEncoder { Frames = { BitmapFrame.Create(picture) } };
        using var ms = new MemoryStream();
        png.Save(ms);
        return ms.ToArray();
    }
}

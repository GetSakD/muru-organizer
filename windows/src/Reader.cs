using System.Globalization;
using System.IO.Compression;
using System.Numerics;
using System.Runtime.InteropServices.WindowsRuntime;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using ImageMagick;
using ImageMagick.Formats;
using UglyToad.PdfPig;
using Windows.Graphics.Imaging;
using Windows.Media.Ocr;
using Windows.Storage.Streams;

namespace FileOrganizer;

/// What the app could find out about a file, in words the AI can read.
public sealed record FileContent(string Text = "", string Visual = "", byte[]? Picture = null);

/// Reads files: PdfPig for PDFs, Magick.NET for pictures, and Windows for text in pictures, scanned pages and previews.
/// Everything is opened so that other programs can keep using the file.
public static class Reader
{
    private const int TextLimit = 2500;
    private const int PictureSize = 1024;      // what gets read for words
    private const int PictureForAI = 512;      // what the AI looks at

    private static readonly TimeSpan Patience = TimeSpan.FromSeconds(30);

    /// Never fails: a file that can't be read gives empty content, and one that takes too long is given up on.
    public static async Task<FileContent> Read(string path)
    {
        try
        {
            var c = await Task.Run(() => ReadNow(path)).WaitAsync(Patience);
            return c with { Text = Cut(c.Text, TextLimit) };
        }
        catch (Exception) { return new(); }
    }

    private static async Task<FileContent> ReadNow(string path)
    {
        var ext = Rules.Ext(path);
        if (Rules.TextExt.Contains(ext) || Rules.CodeExt.Contains(ext)) return new(ReadPlain(path));
        if (ext == "pdf")
        {
            var text = ReadPdf(path);
            // a scanned PDF has no text, so read it like a picture
            return text.Trim().Length < 80 && await PdfPage(path) is { } page ? (await Look(page)) with { Text = text } : new(text);
        }
        if (Rules.OfficeExt.Contains(ext)) return new(ReadOffice(path, ext));
        if (ext == "rtf") return new(ReadRtf(path));
        if (ext == "zip") return new("Archive contains: " + string.Join(", ", ZipNames(path)));
        if (Rules.ImageExt.Contains(ext)) return Thumbnail(path, PictureSize) is { } img ? await Look(img) : new();
        if (Rules.AudioExt.Contains(ext) || Rules.InstallerExt.Contains(ext) || Rules.ArchiveExt.Contains(ext)) return new();
        // videos, old Office files, 3D files and the rest: whatever preview File Explorer has
        return ShellPicture.Thumbnail(path, PictureSize) is { } shell ? await Look(ShellPicture.ToPng(shell)) : new();
    }

    private static string Cut(string s, int max) => s.Length > max ? s[..max] : s;

    private static FileStream Open(string path) => new(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);

    // MARK: text

    public static string ReadPlain(string path, int limit = TextLimit)
    {
        using var file = Open(path);
        if (Rules.Ext(path) == "ipynb" && file.Length < 20_000_000)
        {
            using var json = JsonDocument.Parse(file);
            return string.Join("\n", json.RootElement.GetProperty("cells").EnumerateArray().Select(c => c.GetProperty("source"))
                .Select(s => s.ValueKind == JsonValueKind.Array ? string.Concat(s.EnumerateArray().Select(l => l.GetString())) : s.GetString()));
        }
        using var r = new StreamReader(file, Encoding.UTF8);
        var buffer = new char[limit];
        return new string(buffer, 0, r.ReadBlock(buffer, 0, limit));
    }

    private static string ReadPdf(string path)
    {
        try
        {
            using var file = Open(path);
            using var doc = PdfDocument.Open(file);
            var b = new StringBuilder();
            for (var i = 1; i <= Math.Min(doc.NumberOfPages, 4) && b.Length < TextLimit; i++)
                b.AppendJoin(' ', doc.GetPage(i).GetWords().Select(w => w.Text)).AppendLine();
            return b.ToString();
        }
        catch (Exception) { return ""; }   // locked with a password, or damaged: its picture may still work
    }

    private static string ReadOffice(string path, string ext)
    {
        using var file = Open(path);
        using var zip = new ZipArchive(file);
        var wanted = ext switch
        {
            "docx" => "^word/document\\.xml$",
            "pptx" => "^ppt/slides/slide\\d+\\.xml$",
            "xlsx" => "^xl/sharedStrings\\.xml$",
            _ => "^content\\.xml$",
        };
        var b = new StringBuilder();
        foreach (var part in zip.Entries.Where(e => Regex.IsMatch(e.FullName, wanted)).OrderBy(e => e.FullName, Disk.NaturalOrder).Take(20))
        {
            using var r = new StreamReader(part.Open());
            var buffer = new char[200_000];
            var xml = new string(buffer, 0, r.ReadBlock(buffer, 0, buffer.Length));
            xml = Regex.Replace(xml, "</(w:p|a:p|si|text:p)>", " ");
            b.Append(System.Net.WebUtility.HtmlDecode(Regex.Replace(xml, "<[^>]*>?", ""))).Append(' ');
            if (b.Length > TextLimit) break;
        }
        return Regex.Replace(b.ToString(), @"\s+", " ");
    }

    private static string ReadRtf(string path)
    {
        var s = Regex.Replace(ReadPlain(path, 100_000), @"\{\\\*[^{}]*\}|\{\\(fonttbl|colortbl|stylesheet)(\{[^{}]*\}|[^{}])*\}", "");
        s = Regex.Replace(s, @"\\'([0-9a-fA-F]{2})", m => ((char)int.Parse(m.Groups[1].Value, NumberStyles.HexNumber)).ToString());
        s = Regex.Replace(s, @"\\u(-?\d+)\??", m => ((char)(ushort)int.Parse(m.Groups[1].Value)).ToString());
        s = Regex.Replace(s, @"\\(par|line|tab)\b ?", " ");
        return Regex.Replace(Regex.Replace(s, @"\\[a-z]+-?\d* ?|[{}]", ""), @"\s+", " ");
    }

    private static List<string> ZipNames(string path)
    {
        using var file = Open(path);
        using var zip = new ZipArchive(file);
        return [.. zip.Entries.Select(e => e.FullName).Where(n => !n.EndsWith('/')).Take(60)];
    }

    // MARK: pictures

    /// A small picture (PNG) of an image file, turned the right way up. Null when it can't be opened.
    public static byte[]? Thumbnail(string path, int max)
    {
        try
        {
            using var img = OpenImage(path, max);
            img.AutoOrient();
            if (img.Width > max || img.Height > max) img.Resize((uint)max, (uint)max);
            img.ColorSpace = ColorSpace.sRGB;
            return img.ToByteArray(MagickFormat.Png32);
        }
        catch (Exception e) when (e is MagickException or IOException or UnauthorizedAccessException) { return null; }
    }

    private static MagickImage OpenImage(string path, int max)
    {
        var ext = Rules.Ext(path);
        using var file = Open(path);
        if (Rules.RawExt.Contains(ext))
        {
            // cameras put a finished JPEG inside the RAW file, which is much faster than developing it
            var raw = new MagickReadSettings { Format = Enum.Parse<MagickFormat>(ext, true) };
            raw.SetDefines(new DngReadDefines { ReadThumbnail = true });
            using var ping = new MagickImage();
            ping.Ping(file, raw);
            if (ping.GetProfile("dng:thumbnail") is { } inside) return new MagickImage(inside.ToByteArray());
            file.Position = 0;
            return new MagickImage(file, raw);
        }
        var settings = new MagickReadSettings { FrameIndex = 0, FrameCount = 1 };
        settings.SetDefines(new JpegReadDefines { Size = new MagickGeometry((uint)max, (uint)max) });
        return new MagickImage(file, settings);
    }

    public static DateTime? DateTaken(string path)
    {
        try
        {
            using var file = Open(path);
            using var img = new MagickImage();
            img.Ping(file);
            var s = img.GetExifProfile()?.GetValue(ExifTag.DateTimeOriginal)?.Value;
            return DateTime.TryParseExact(s?.Trim('\0', ' '), "yyyy:MM:dd HH:mm:ss", CultureInfo.InvariantCulture, DateTimeStyles.None, out var d)
                && d.Year > 1990 && d < DateTime.Now ? d : null;
        }
        catch (Exception e) when (e is MagickException or IOException or UnauthorizedAccessException) { return null; }
    }

    /// The first page of a PDF as a picture.
    public static async Task<byte[]?> PdfPage(string path)
    {
        try
        {
            using var file = Open(path);
            var doc = await Windows.Data.Pdf.PdfDocument.LoadFromStreamAsync(file.AsRandomAccessStream());
            if (doc.PageCount == 0) return null;
            using var page = doc.GetPage(0);
            using var picture = new InMemoryRandomAccessStream();
            await page.RenderToStreamAsync(picture, new() { DestinationWidth = PictureSize });
            using var ms = new MemoryStream();
            picture.Seek(0);
            await picture.AsStreamForRead().CopyToAsync(ms);
            return ms.ToArray();
        }
        catch (Exception) { return null; }   // locked with a password, or damaged
    }

    /// The words in a picture, and a smaller copy for the AI.
    private static async Task<FileContent> Look(byte[] png)
    {
        using var img = new MagickImage(png);
        var visual = $"Picture size: {img.Width}x{img.Height}.";
        var words = await WordsIn(png);
        if (words != "") visual += "\nText visible in it: " + Cut(words, 1500);
        img.BackgroundColor = MagickColors.White;
        img.Alpha(AlphaAction.Remove);
        if (img.Width > PictureForAI || img.Height > PictureForAI) img.Resize(PictureForAI, PictureForAI);
        img.Quality = 85;
        return new("", visual, img.ToByteArray(MagickFormat.Jpeg));
    }

    /// Windows reads the text. Empty when no text language is installed.
    private static async Task<string> WordsIn(byte[] png)
    {
        try
        {
            if (OcrEngine.TryCreateFromUserProfileLanguages() is not { } ocr) return "";
            using var ms = new MemoryStream(png);
            var decoder = await BitmapDecoder.CreateAsync(ms.AsRandomAccessStream());
            using var bitmap = await decoder.GetSoftwareBitmapAsync(BitmapPixelFormat.Bgra8, BitmapAlphaMode.Premultiplied);
            return string.Join(" | ", (await ocr.RecognizeAsync(bitmap)).Lines.Select(l => l.Text));
        }
        catch (Exception) { return ""; }
    }

    // MARK: look-alikes

    /// A 64-bit fingerprint: whether each spot is brighter than the one to its right. Similar pictures differ in only a few bits.
    public static ulong? Fingerprint(string path)
    {
        try
        {
            using var img = OpenImage(path, 128);
            img.AutoOrient();
            img.ColorSpace = ColorSpace.Gray;
            img.Resize(new MagickGeometry(9, 8) { IgnoreAspectRatio = true });
            using var pixels = img.GetPixels();
            ulong bits = 0;
            for (var y = 0; y < 8; y++)
                for (var x = 0; x < 8; x++)
                    bits = bits << 1 | (pixels.GetPixel(x, y).GetChannel(0) > pixels.GetPixel(x + 1, y).GetChannel(0) ? 1UL : 0);
            return bits;
        }
        catch (Exception e) when (e is MagickException or IOException or UnauthorizedAccessException) { return null; }
    }

    public static bool Alike(ulong a, ulong b) => BitOperations.PopCount(a ^ b) <= 14;
}

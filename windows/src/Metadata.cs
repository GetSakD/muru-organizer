using System.Globalization;
using Windows.Storage;

namespace FileOrganizer;

/// What Windows already knows about a file: camera, date taken, length, author.
public static class Metadata
{
    private static readonly TimeSpan Patience = TimeSpan.FromSeconds(10);

    private static IDictionary<string, object> Read(string path, params string[] names)
    {
        try
        {
            return Task.Run(async () =>
            {
                var file = await StorageFile.GetFileFromPathAsync(path);
                return await file.Properties.RetrievePropertiesAsync(names);
            }).WaitAsync(Patience).GetAwaiter().GetResult();
        }
        catch (Exception) { return new Dictionary<string, object>(); }   // a broken file or a missing codec: the name still helps
    }

    /// When a picture or video was taken, if it says so.
    public static DateTime? Taken(string path)
    {
        var ext = Rules.Ext(path);
        if (Rules.ImageExt.Contains(ext))
            return Reader.DateTaken(path) ?? (Read(path, "System.Photo.DateTaken").TryGetValue("System.Photo.DateTaken", out var d) ? Local(d) : null);
        if (Rules.VideoExt.Contains(ext))
            return Read(path, "System.Media.DateEncoded").TryGetValue("System.Media.DateEncoded", out var d) ? Local(d) : null;
        return null;

        // cameras with an empty clock write years like 1904 and 1970
        static DateTime? Local(object? o) => o is DateTimeOffset t && t.Year > 1990 && t < DateTimeOffset.Now ? t.LocalDateTime : null;
    }

    public static string Describe(string path)
    {
        var p = Read(path, "System.ItemTypeText", "System.Photo.CameraManufacturer", "System.Photo.CameraModel", "System.Media.Duration",
            "System.Document.PageCount", "System.Title", "System.Author", "System.ApplicationName");
        string Text(string name) => p.TryGetValue(name, out var v) ? v switch
        {
            string[] many => string.Join(", ", many.Take(2)),
            null => "",
            _ => Convert.ToString(v, CultureInfo.InvariantCulture)?.Trim() ?? "",
        } : "";
        var parts = new List<string>();
        void Add(string label, string value) { if (value != "") parts.Add(label + value); }
        Add("kind: ", Text("System.ItemTypeText"));
        Add("taken with camera: ", $"{Text("System.Photo.CameraManufacturer")} {Text("System.Photo.CameraModel")}".Trim());
        if (ulong.TryParse(Text("System.Media.Duration"), out var ticks) && ticks > 0) parts.Add($"{ticks / 10_000_000} seconds long");
        Add("pages: ", Text("System.Document.PageCount"));
        var title = Text("System.Title");
        Add("document title: ", title.Length > 120 ? title[..120] : title);
        Add("author: ", Text("System.Author"));
        Add("made with: ", Text("System.ApplicationName"));
        return string.Join("; ", parts);
    }

    /// Browsers write down where a download came from.
    public static string DownloadedFrom(string path)
    {
        try
        {
            var lines = File.ReadAllLines(path + ":Zone.Identifier");
            var from = lines.Where(l => l.StartsWith("HostUrl=") || l.StartsWith("ReferrerUrl=")).Select(l => l[(l.IndexOf('=') + 1)..])
                .Where(u => u.StartsWith("http"));
            var s = string.Join(", ", from);
            return s.Length > 150 ? s[..150] : s;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or NotSupportedException) { return ""; }
    }
}

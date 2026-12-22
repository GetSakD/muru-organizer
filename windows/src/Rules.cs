using System.Globalization;
using System.Text;
using System.Text.RegularExpressions;

namespace FileOrganizer;

/// File types, names and dates: the rules everything else shares. A port of the Mac app's Rules.swift.
public static class Rules
{
    private static HashSet<string> Set(params string[] s) => new(s, StringComparer.OrdinalIgnoreCase);

    public static readonly HashSet<string> TextExt = Set("txt", "md", "csv", "tsv", "json", "xml", "html", "htm", "log", "yaml", "yml", "tex", "ini");
    public static readonly HashSet<string> CodeExt = Set("py", "java", "cpp", "cc", "c", "h", "hpp", "js", "ts", "tsx", "jsx", "swift", "kt", "dart",
        "rb", "go", "rs", "sh", "sql", "ipynb", "m", "css", "php", "cs", "r", "ps1", "bat", "cmd", "vb");
    public static readonly HashSet<string> OfficeExt = Set("docx", "pptx", "xlsx", "odt");
    public static readonly HashSet<string> RawExt = Set("cr2", "cr3", "nef", "arw", "dng", "raf", "orf", "rw2", "srw", "pef");
    public static readonly HashSet<string> ImageExt = [.. Set("png", "jpg", "jpeg", "heic", "heif", "gif", "webp", "tif", "tiff", "bmp"), .. RawExt];
    public static readonly HashSet<string> VideoExt = Set("mov", "mp4", "m4v", "avi", "mkv", "webm", "wmv");
    public static readonly HashSet<string> AudioExt = Set("mp3", "m4a", "wav", "aac", "flac", "aiff", "ogg", "caf", "wma");
    public static readonly HashSet<string> InstallerExt = Set("dmg", "pkg", "mpkg", "iso", "ipa", "apk", "exe", "msi", "msix", "msixbundle", "appx");
    public static readonly HashSet<string> ArchiveExt = Set("zip", "rar", "7z", "tar", "gz", "tgz", "bz2", "xz");
    public static readonly HashSet<string> DesignExt = Set("blend", "stl", "obj", "fbx", "3mf", "step", "stp", "dwg", "dxf", "psd", "ai", "fig",
        "sketch", "xd", "svg", "indd", "aep", "prproj", "f3d", "usdz", "gcode");
    public static readonly HashSet<string> DocumentExt = Set("doc", "docx", "rtf", "odt", "wordml", "webarchive", "pages", "txt", "md", "tex", "epub",
        "xls", "xlsx", "csv", "tsv", "numbers", "ppt", "pptx", "key", "one", "pub", "vsdx");
    /// Unfinished downloads, shortcuts and files that belong to Windows.
    public static readonly HashSet<string> SkipExt = Set("crdownload", "download", "part", "partial", "tmp", "temp", "icloud", "opdownload",
        "webloc", "inetloc", "alias", "lnk", "url", "localized", "plist", "library-ms", "website", "pst", "ost");
    private static readonly string[] CompoundExt = ["gcode.3mf", "tar.gz", "tar.bz2", "tar.xz"];

    /// Folders other programs keep in Documents. Moving them would break the program.
    private static readonly HashSet<string> ProgramFolders = Set("My Games", "WindowsPowerShell", "PowerShell", "Custom Office Templates",
        "OneNote Notebooks", "Outlook Files", "IISExpress", "My Web Sites", "Zoom", "Adobe", "Autodesk", "Arduino", "Processing", "Rockstar Games",
        "Electronic Arts", "EA Games", "Paradox Interactive", "Euro Truck Simulator 2", "American Truck Simulator", "Rainmeter", "Unity", "Unreal Projects",
        "Blender", "MATLAB", "CapCut", "Lightroom", "Steam", "SteamLibrary", "Roblox", "Minecraft", "GitHub", "node_modules", "AndroidStudioProjects",
        "IdeaProjects", "File Organizer", "FeedbackHub", "Sound recordings", "Audacity", "REAPER Media", "Image-Line", "Ableton", "Native Instruments",
        "Virtual Machines", "Power BI Desktop", "My Data Sources", "My Tableau Repository", "Dell", "HP", "Lenovo");
    private static readonly string[] ProgramFolderStarts = ["visual studio ", "sql server management studio", "battlefield", "call of duty"];

    public static readonly HashSet<string> ProjectMarkers = Set(
        ".git", ".hg", ".svn", "package.json", "pyproject.toml", "setup.py", "requirements.txt", "Cargo.toml", "go.mod",
        "pom.xml", "build.gradle", "build.gradle.kts", "settings.gradle", "Gemfile", "Podfile", "Package.swift",
        "pubspec.yaml", "CMakeLists.txt", "Makefile", "composer.json", ".vscode", ".idea", ".vs", "venv", ".venv",
        "node_modules", "index.html", "manifest.json", "Dockerfile", "docker-compose.yml", ".project", "ProjectSettings",
        "wrangler.toml", "vite.config.js", "tsconfig.json", "angular.json", "next.config.js");
    public static readonly HashSet<string> ProjectMarkerExt = Set("xcodeproj", "xcworkspace", "sln", "slnx", "csproj", "vcxproj", "ino", "uproject",
        "unity", "logicx", "aep", "prproj", "lrcat", "rproj", "pde", "fcpbundle", "drp", "flp", "als");

    private static readonly HashSet<string> JunkWords = Set(
        "img", "imgp", "image", "images", "dsc", "dscn", "dscf", "pxl", "mvimg", "photo", "photos", "pic", "pics", "picture",
        "vid", "video", "mov", "movie", "clip", "screenshot", "screenshots", "screen", "shot", "recording", "capture", "snap",
        "scan", "scanned", "document", "doc", "docs", "file", "files", "download", "downloads", "attachment", "export",
        "untitled", "unnamed", "new", "copy", "temp", "tmp", "output", "final", "draft", "audio", "voice", "memo",
        "whatsapp", "cleanshot", "signal", "telegram", "camera", "cam", "edited", "edit", "version", "page", "at", "am",
        "pm", "pdf", "jpg", "jpeg", "png", "heic", "mp4", "the", "and", "of", "jan", "feb", "mar", "apr", "may", "jun",
        "jul", "aug", "sep", "sept", "oct", "nov", "dec", "full", "size", "resized", "original", "scaled", "wa",
        "fullsizerender", "fullsizeoutput", "unknown", "rpreplay", "replay", "trim", "trimmed", "exported", "share",
        "shared", "received", "sent", "yes", "test", "fixed", "misc", "stuff", "folder", "folders", "text", "bitmap", "microsoft",
        "word", "worksheet", "presentation");

    // MARK: names

    /// "pdf" for "a.PDF". A dot inside a sentence ("Dr. Smith notes") is not an extension.
    public static string Ext(string path)
    {
        var e = Path.GetExtension(path);
        return e.Length > 1 && Regex.IsMatch(e, @"^\.[\p{L}\p{N}_+~#$!-]{1,16}$") ? e[1..].ToLowerInvariant() : "";
    }

    public static string FullExt(string path)
    {
        var low = Path.GetFileName(path).ToLowerInvariant();
        foreach (var c in CompoundExt)
            if (low.EndsWith("." + c) && low.Length > c.Length + 1) return c;
        return Ext(path);
    }

    public static string BaseStem(string path)
    {
        var name = Path.GetFileName(path);
        var ext = FullExt(path);
        return ext == "" ? name : name[..^(ext.Length + 1)];
    }

    private static IEnumerable<string> Words(string s) => Regex.Matches(s, @"\p{L}[\p{L}\p{M}]*").Select(m => m.Value.ToLowerInvariant());

    /// Words that say something. Chinese and Japanese words are often two letters long, English ones that short are not worth keeping.
    private static bool Meaningful(string word) => !JunkWords.Contains(word) && (word.Length >= 3 || word.Length == 2 && word.Any(c => c > 0x2E7F));

    /// True when a name says nothing: IMG_4821, Screenshot 2026-12-14 151500, document (3), untitled, 8f3a9c21d0b4.
    public static bool IsJunk(string stem)
    {
        var s = stem.Trim();
        if (s == "") return true;
        if (Regex.IsMatch(s, "^[A-Za-z0-9_-]{8,}$") && s.Count(char.IsAsciiDigit) >= 3 && !Regex.IsMatch(s, "[A-Za-z]{4,}")) return true;
        return !Words(s).Any(Meaningful);
    }

    /// True when the new title still has every word and small number of a good old name: "Riverside-3" -> [riverside], [3]
    public static bool KeepsIdentity(string original, string title)
    {
        var s = Regex.Replace(original, @"\s*\(\d+\)\s*$", "");
        s = Regex.Replace(s, @"(19|20)\d{2}[-_. ]?\d{2}[-_. ]?\d{2}", " ");
        s = Regex.Replace(s, @"\b\d{1,2}[.:]\d{2}([.:]\d{2})?\b", " ");
        var flat = string.Concat(title.ToLowerInvariant().Where(c => char.IsLetterOrDigit(c) || char.GetUnicodeCategory(c) == UnicodeCategory.NonSpacingMark));
        var titleNumbers = Regex.Matches(title, @"\d+").Select(m => m.Value).ToHashSet();
        return Words(s).Where(Meaningful).All(flat.Contains)
            && Regex.Matches(s, @"(?<!\d)\d{1,3}(?!\d)").All(n => titleNumbers.Contains(n.Value) || titleNumbers.Contains(n.Value.TrimStart('0')));
    }

    /// Only letters (any language), digits, spaces and . - survive, so the name always works on Windows.
    /// A name that is too long loses words from its end, but not the date there when `keepDate` is set.
    public static string CleanName(string text, int maxLength = 90, bool keepDate = false)
    {
        var b = new StringBuilder();
        foreach (var r in text.Replace("&", " and ").EnumerateRunes())
        {
            var keep = Rune.IsLetter(r) || Rune.GetUnicodeCategory(r) == UnicodeCategory.DecimalDigitNumber || r.Value is '.' or '-'
                || Rune.GetUnicodeCategory(r) is UnicodeCategory.NonSpacingMark or UnicodeCategory.SpacingCombiningMark && r.Value is < 0xFE00 or > 0xFE0F;
            b.Append(keep ? r.ToString() : " ");
        }
        var t = Regex.Replace(b.ToString(), @"\s+", " ").Trim(' ', '.', '-');
        if (t.Length > maxLength)
        {
            if (keepDate && maxLength > 20 && Regex.Match(t, @" \d{4}-\d{2}-\d{2}$") is { Success: true } date)
                return CleanName(t[..date.Index], maxLength - date.Length) + date.Value;
            var cut = t[..(char.IsHighSurrogate(t[maxLength - 1]) ? maxLength - 1 : maxLength)];
            var space = cut.LastIndexOf(' ');
            t = (space > 0 ? cut[..space] : cut).Trim(' ', '.', '-');
        }
        return NotReserved(t);
    }

    /// Windows keeps names like CON and LPT1 for itself, even with something after a dot.
    private static string NotReserved(string name)
    {
        var dot = name.IndexOf('.');
        var first = (dot < 0 ? name : name[..dot]).TrimEnd();
        return Regex.IsMatch(first, "^(con|prn|aux|nul|com[0-9]|lpt[0-9])$", RegexOptions.IgnoreCase) ? first + " File" + (dot < 0 ? "" : name[dot..]) : name;
    }

    private static readonly HashSet<string> SmallWords = Set("a", "an", "and", "as", "at", "but", "by", "for", "in", "of", "on", "or", "the", "to", "vs", "with");

    public static string TitleCase(string s) => string.Join(" ", s.Split(' ', StringSplitOptions.RemoveEmptyEntries).Select((w, i) =>
    {
        if (w.Skip(1).Any(char.IsUpper) || w.Any(char.IsDigit) || w == w.ToUpperInvariant()) return w;
        if (i > 0 && SmallWords.Contains(w)) return w.ToLowerInvariant();
        return char.ToUpperInvariant(w[0]) + w[1..];
    }));

    /// The best name without the AI.
    public static string SimpleTitle(string path)
    {
        var stem = BaseStem(path);
        if (IsJunk(stem))
        {
            var low = stem.ToLowerInvariant();
            return low.StartsWith("screen rec") ? "Screen Recording" : low.StartsWith("screen") ? "Screenshot" : Kind(path) switch
            {
                "image" or "RAW camera photo" => "Photo",
                "video" => "Video",
                "audio" => "Audio Recording",
                _ => "File",
            };
        }
        var t = CleanName(stem);
        var noDate = Regex.Replace(t, @"\b(19|20)\d{2}[-. ]?\d{2}[-. ]?\d{2}\b.*$", "").Trim(' ', '-');
        return TitleCase(noDate == "" ? t : noDate);
    }

    public static string FinalFilename(string title, DateTime date, string ext)
    {
        var t = Regex.Replace(title, @"\s*\b(19|20)\d{2}-\d{2}-\d{2}\b\s*", " ").Trim();
        return $"{(t == "" ? "File" : t)} {DayString(date)}" + (ext == "" ? "" : "." + ext);
    }

    public static string DayString(DateTime d) => d.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture);

    // MARK: kinds

    public static string Kind(string path)
    {
        var ext = Ext(path);
        if (RawExt.Contains(ext)) return "RAW camera photo";
        if (ImageExt.Contains(ext)) return "image";
        if (VideoExt.Contains(ext)) return "video";
        if (AudioExt.Contains(ext)) return "audio";
        if (ext == "pdf") return "PDF";
        if (CodeExt.Contains(ext)) return "code";
        if (DesignExt.Contains(ext)) return "design / 3D file";
        if (ArchiveExt.Contains(ext)) return "archive";
        if (InstallerExt.Contains(ext)) return "installer";
        return "document";
    }

    /// Snipping Tool, Win+PrtScn and Game Bar pictures and recordings, and ones copied from a phone or a Mac.
    public static bool IsScreenshot(string path)
    {
        var name = BaseStem(path).ToLowerInvariant();
        string[] starts = ["screenshot", "screen shot", "screen recording", "cleanshot", "rpreplay", "snip"];
        if (starts.Any(name.StartsWith)) return true;
        // Game Bar: "Halo Infinite 2026-12-14 15-15-00.mp4", older ones "Halo Infinite 12_14_2026 3_15_00 PM.png"
        if (Regex.IsMatch(name, @". \d{4}-\d{2}-\d{2} \d{2}-\d{2}-\d{2}$|. \d{1,2}_\d{1,2}_\d{4} \d{1,2}_\d{2}_\d{2} [ap]m$")) return true;
        var folder = Path.GetFileName(Path.GetDirectoryName(path) ?? "").ToLowerInvariant();
        return folder is "screenshots" or "captures" or "screen recordings" || Disk.Same(Path.GetDirectoryName(path) ?? "", KnownFolders.Screenshots);
    }

    // MARK: dates

    /// The day a file is about: the date in its name, when the picture or video was taken, or when the file was made.
    public static DateTime FileDate(string path)
    {
        var m = Regex.Match(BaseStem(path), @"(?<!\d)(20\d{2})[-_.]?(0[1-9]|1[0-2])[-_.]?(0[1-9]|[12]\d|3[01])(?!\d)");
        if (m.Success && DateTime.TryParseExact(m.Groups[1].Value + m.Groups[2].Value + m.Groups[3].Value, "yyyyMMdd",
                CultureInfo.InvariantCulture, DateTimeStyles.None, out var named) && named <= DateTime.Now) return named;
        return Metadata.Taken(path) ?? MadeOn(path);
    }

    /// Copying a file gives it a new creation date, so the older of the two dates is the better one.
    public static DateTime MadeOn(string path)
    {
        try
        {
            DateTime c = File.GetCreationTime(path), m = File.GetLastWriteTime(path);
            return c < m ? c : m;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return DateTime.Now; }
    }

    // MARK: what to skip

    /// Why a file must stay where it is, or null when it can be sorted. Never opens the file.
    public static string? SkipReason(FileInfo f)
    {
        try
        {
            var name = f.Name.ToLowerInvariant();
            if (Disk.IsHidden(f) || name is "desktop.ini" or "thumbs.db" || name.StartsWith("ntuser")) return "hidden or belongs to Windows";
            if (SkipExt.Contains(Ext(f.Name))) return "still downloading, or a shortcut";
            if (Disk.IsLink(f)) return "shortcut";
            if (Disk.IsCloudOnly(f)) return "only in the cloud (not downloaded)";
            if (f.Length == 0) return "empty";
            var recent = DateTime.UtcNow - TimeSpan.FromMinutes(5);
            if (f.LastWriteTimeUtc > recent || f.CreationTimeUtc > recent) return "changed in the last 5 minutes";
            return null;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return "can't read"; }
    }

    public static bool IsProgramFolder(string name) =>
        ProgramFolders.Contains(name) || ProgramFolderStarts.Any(s => name.StartsWith(s, StringComparison.OrdinalIgnoreCase));

    /// Why a whole folder can't be cleaned, or null when it can.
    public static string? RefuseReason(string folder)
    {
        if (!Directory.Exists(folder)) return "That folder isn't there.";
        var real = Disk.RealPath(folder);
        if (Path.GetPathRoot(real) is { } root && Disk.Same(root, real)) return "That's a whole drive. Pick a folder inside it.";
        if (Disk.Contains(real, KnownFolders.Home) || KnownFolders.Main.Count(m => Disk.Contains(real, m) && !Disk.Same(real, m)) >= 2)
            return "That folder holds your Desktop, Documents and other main folders. Pick one of those instead.";
        foreach (var system in KnownFolders.System)
            if (Disk.Contains(system, real)) return "That folder belongs to Windows or your apps, so File Organizer leaves it alone.";
        return null;
    }
}

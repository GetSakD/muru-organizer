namespace FileOrganizer;

public enum UnitKind { File, Project, Shoot, Model, App, Recording, Backup, PlainFolder }

/// Something that moves as one piece: a single file (plus its companion files), or a whole folder
/// that must never be split up (a code project, a photo shoot, a 3D model, an app, a backup).
public sealed class OrgUnit(string path, UnitKind kind)
{
    public string Path { get; } = path;
    public UnitKind Kind { get; } = kind;
    public List<string> Companions { get; init; } = [];   // .xmp / .aae / .srt that travel with a file
    public string Summary { get; init; } = "";            // what's inside (folders)
    public bool MostlyVideo { get; init; }
    public bool IsFolder => Kind != UnitKind.File;
    public string Name => System.IO.Path.GetFileName(Path);
    public string Folder => System.IO.Path.GetDirectoryName(Path)!;

    public string KindName => Kind switch
    {
        UnitKind.Project => "code project",
        UnitKind.Shoot => "photo or video set",
        UnitKind.Model => "3D model with its files",
        UnitKind.App => "app or installer folder",
        UnitKind.Recording => "meeting recording",
        UnitKind.Backup => "backup",
        UnitKind.PlainFolder => "folder",
        _ => "file",
    };
}

/// Walks a folder and splits it into units. Never goes into folders that must stay whole,
/// and leaves the folders this app already made alone, so later cleanups only handle new files.
public static class Inventory
{
    private static readonly HashSet<string> CompanionExt = new(["xmp", "aae", "lrf", "srt", "thm", "lrv", "dop", "pp3"], StringComparer.OrdinalIgnoreCase);
    private static readonly HashSet<string> ModelMainExt = new(["gltf", "glb", "obj", "fbx", "blend", "usdz", "dae", "3ds"], StringComparer.OrdinalIgnoreCase);

    public static List<OrgUnit> Scan(string root, bool openFolders, bool redo, CancellationToken stop)
    {
        var units = new List<OrgUnit>();
        Walk(root, 0);
        return units;

        void Walk(string dir, int depth)
        {
            stop.ThrowIfCancellationRequested();
            var items = Disk.Visible(dir);
            var files = items.OfType<FileInfo>().ToList();
            var byStem = files.ToLookup(f => Rules.BaseStem(f.Name).ToLowerInvariant());
            foreach (var f in files)
            {
                if (Rules.SkipReason(f) != null) continue;
                var siblings = byStem[Rules.BaseStem(f.Name).ToLowerInvariant()].ToList();
                // a companion moves with its main file, and only stands alone if there is none
                if (CompanionExt.Contains(Rules.Ext(f.Name)) && siblings.Any(s => !CompanionExt.Contains(Rules.Ext(s.Name)))) continue;
                units.Add(new OrgUnit(f.FullName, UnitKind.File)
                {
                    Companions = [.. siblings.Where(s => s.FullName != f.FullName && CompanionExt.Contains(Rules.Ext(s.Name))
                        && !Disk.IsCloudOnly(s)).Select(s => s.FullName)],
                });
            }
            foreach (var d in items.OfType<DirectoryInfo>())
            {
                stop.ThrowIfCancellationRequested();
                var ours = depth == 0 && FolderLook.IsOurs(d.FullName);
                if (ours && !redo) continue;
                if (KnownFolders.IsMain(d.FullName) || !ours && Rules.IsProgramFolder(d.Name)) continue;
                if (ours) { Walk(d.FullName, depth + 1); continue; }
                var kind = WholeKind(d.FullName) ?? (openFolders ? null : UnitKind.PlainFolder);
                if (kind is { } k)
                    units.Add(new OrgUnit(d.FullName, k) { Summary = Describe(d.FullName), MostlyVideo = k == UnitKind.Shoot && IsMostlyVideo(d.FullName) });
                else Walk(d.FullName, depth + 1);
            }
        }
    }

    /// If a folder must stay in one piece, says what kind it is.
    private static UnitKind? WholeKind(string dir)
    {
        List<string> all;
        try { all = [.. Directory.EnumerateFileSystemEntries(dir).Select(p => Path.GetFileName(p))]; }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return null; }
        var low = Path.GetFileName(dir).ToLowerInvariant();
        if (low.EndsWith(".app") || File.Exists(Path.Combine(dir, "Contents", "Info.plist"))) return UnitKind.App;
        if (low.Contains("zoom meeting")) return UnitKind.Recording;
        if (low.Contains("backup") || low.Contains("takeout")) return UnitKind.Backup;
        if (all.Any(Rules.ProjectMarkers.Contains) || all.Any(n => Rules.ProjectMarkerExt.Contains(Rules.Ext(n)))) return UnitKind.Project;
        var items = all.Where(n => !n.StartsWith('.')).ToList();
        var exts = items.Select(Rules.Ext).ToList();
        // a program that runs from its own folder: the .exe needs the files next to it
        if (exts.Contains("exe") && exts.Contains("dll") || items.Any(n => n.EndsWith(".app"))) return UnitKind.App;
        if (exts.Any(ModelMainExt.Contains) && exts.Count > 1) return UnitKind.Model;
        // a set of photos or videos (shoot, frame sequence, camera dump): keep the set and its order
        var media = exts.Count(e => Rules.ImageExt.Contains(e) || Rules.VideoExt.Contains(e) || CompanionExt.Contains(e));
        if (media >= 12 && media >= exts.Count * 0.6) return UnitKind.Shoot;
        if (exts.Contains("lrf") || items.Any(n => n.StartsWith("DJI_") || n.StartsWith("GOPR") || n.StartsWith("GX0"))) return UnitKind.Shoot;
        return null;
    }

    private static bool IsMostlyVideo(string dir)
    {
        var exts = Disk.Visible(dir).Select(f => Rules.Ext(f.Name)).ToList();
        return exts.Count(Rules.VideoExt.Contains) > exts.Count(Rules.ImageExt.Contains);
    }

    /// Short description of a folder's contents for the AI.
    private static string Describe(string dir)
    {
        var files = Disk.FilesInside(dir).Take(5000).ToList();
        var kinds = string.Join(", ", files.GroupBy(f => Rules.Kind(f.Name)).OrderByDescending(g => g.Count()).Select(g => $"{g.Count()} {g.Key}"));
        var names = string.Join("; ", files.Take(25).Select(f => Path.GetRelativePath(dir, f.FullName)));
        return $"{files.Count} files ({kinds}), {files.Sum(f => f.Length) / 1048576.0:0.#} MB. Some names: {names}";
    }

    /// First picture or video inside a folder, to show the AI what the set looks like.
    public static string? SamplePicture(string dir) => Sample(dir, e => Rules.ImageExt.Contains(e) || Rules.VideoExt.Contains(e));

    /// First readable document inside a folder.
    public static string? SampleDocument(string dir) => Sample(dir, e => e is "pdf" or "txt" or "md" or "rtf" || Rules.OfficeExt.Contains(e));

    private static string? Sample(string dir, Func<string, bool> wanted) =>
        Disk.FilesInside(dir).Take(400).FirstOrDefault(f => wanted(Rules.Ext(f.Name)) && !Disk.IsCloudOnly(f))?.FullName;
}

namespace FileOrganizer;

/// A top folder. What kind of file it is decides this, never the AI.
public sealed record TypeFolder(string Name, string Hint, string Light, string Dark, string Symbol);

/// The one level of folders inside each top folder. The AI picks it. The hint tells it what belongs there.
public sealed record Branch(string Name, string Hint);

/// The folder system: Type › Branch › file. For example PDFs › Money › Chase Bank Statement 2026-12-01.pdf
public static class Taxonomy
{
    public const string Other = "Files";

    public static readonly TypeFolder[] Types =
    [
        new("Photos", "pictures and photo shoots", "#FFCC00", "#FFD60A", "photo"),
        new("Screenshots", "screenshots and screen recordings", "#30B0C7", "#40C8E0", "screenshot"),
        new("Videos", "videos and footage", "#AF52DE", "#BF5AF2", "video"),
        new("Music", "songs and recordings", "#FF2D55", "#FF375F", "music"),
        new("PDFs", "every PDF", "#FF3B30", "#FF453A", "pdf"),
        new("Documents", "Word, notes, spreadsheets and slides", "#007AFF", "#0A84FF", "document"),
        new("Design", "3D models, prints, CAD and Photoshop files", "#FF9500", "#FF9F0A", "design"),
        new("Code", "code files and whole projects", "#28CD41", "#32D74B", "code"),
        new("Apps", "apps and installers", "#5856D6", "#5E5CE6", "app"),
        new("Zips", "zips and backups", "#A2845E", "#AC8E68", "zip"),
        new(Other, "anything else", "#8E8E93", "#98989D", "folder"),
    ];

    public static readonly Branch[] Branches =
    [
        new("School", "classes, homework, notes, exams, study guides, transcripts, college applications"),
        new("Work", "jobs, resumes, cover letters, interviews, offers, internships"),
        new("Money", "banks, bills, receipts, orders, taxes, pay stubs"),
        new("Personal", "IDs, legal papers, health, family, friends, home, car, travel"),
        new("Projects", "things the person is making: apps, videos, shoots, 3D prints, designs"),
    ];

    public static TypeFolder? Type(string name) => Types.FirstOrDefault(t => t.Name.Equals(name, StringComparison.OrdinalIgnoreCase));

    /// The top folder something belongs in.
    public static string TypeName(OrgUnit unit)
    {
        switch (unit.Kind)
        {
            case UnitKind.Project: return "Code";
            case UnitKind.Model: return "Design";
            case UnitKind.App: return "Apps";
            case UnitKind.Recording: return "Videos";
            case UnitKind.Backup: return "Zips";
            case UnitKind.PlainFolder: return Other;
            case UnitKind.Shoot: return unit.MostlyVideo ? "Videos" : "Photos";
        }
        var ext = Rules.Ext(unit.Path);
        bool picture = Rules.ImageExt.Contains(ext), video = Rules.VideoExt.Contains(ext);
        if (picture || video)
        {
            if (Rules.IsScreenshot(unit.Path)) return "Screenshots";
            return picture ? "Photos" : "Videos";
        }
        if (Rules.AudioExt.Contains(ext)) return "Music";
        if (ext == "pdf") return "PDFs";
        if (Rules.DesignExt.Contains(ext)) return "Design";
        if (Rules.InstallerExt.Contains(ext)) return "Apps";
        if (Rules.ArchiveExt.Contains(ext)) return "Zips";
        if (Rules.DocumentExt.Contains(ext)) return "Documents";
        if (Rules.CodeExt.Contains(ext) || Rules.TextExt.Contains(ext)) return "Code";
        return Other;
    }
}

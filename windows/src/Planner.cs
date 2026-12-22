using System.ComponentModel;

namespace FileOrganizer;

/// One proposed change, shown in the review before anything happens.
public sealed class PlanItem(OrgUnit unit, string newName, string destDir, string type) : INotifyPropertyChanged
{
    public OrgUnit Unit { get; } = unit;
    public string DestDir { get; } = destDir;
    public string Type { get; } = type;
    public string Note { get; init; } = "";
    public bool Unsure { get; init; }

    private string _newName = newName;
    public string NewName { get => _newName; set { _newName = value; PropertyChanged?.Invoke(this, new(nameof(NewName))); } }
    private bool _include = true;
    public bool Include { get => _include; set { _include = value; PropertyChanged?.Invoke(this, new(nameof(Include))); } }

    public event PropertyChangedEventHandler? PropertyChanged;

    public string Source => Unit.Path;
    public string Was => "was: " + (Disk.Contains(KnownFolders.Home, Source) ? Path.GetRelativePath(KnownFolders.Home, Source) : Source);
    public bool Changes => !Disk.Same(Unit.Folder, DestDir) || Unit.Name != NewName;
}

/// AI answers -> Type › Branch › file
public static class Planner
{
    private static string Normalize(string s) => string.Concat(s.ToLowerInvariant().Where(char.IsLetterOrDigit));

    private static string? MatchCourse(string answer, IReadOnlyList<string> courses)
    {
        var a = answer.ToLowerInvariant().Trim();
        if (a == "") return null;
        if (courses.FirstOrDefault(c => c.ToLowerInvariant() == a) is { } exact) return exact;
        return courses.FirstOrDefault(c =>
        {
            var code = string.Join(" ", c.ToLowerInvariant().Split(' ', StringSplitOptions.RemoveEmptyEntries).Take(2));
            return a.Contains(code) || a.Replace(" ", "").Contains(code.Replace(" ", ""));
        });
    }

    /// The branch the AI picked, if it is a real one: a class, a branch from the list, or a folder the person's rules name.
    private static string BranchName(string answer, IReadOnlyList<string> courses, IReadOnlyList<string> rules)
    {
        if (MatchCourse(answer, courses) is { } course) return Rules.CleanName(course, 60);
        if (Taxonomy.Branches.FirstOrDefault(b => Normalize(b.Name) == Normalize(answer)) is { } branch) return branch.Name;
        var asked = Rules.CleanName(answer, 60);
        return CustomRules.Mention(asked, rules) ? Rules.TitleCase(asked) : "";
    }

    public static List<PlanItem> Build(string root, IEnumerable<(OrgUnit Unit, AIAnswer Answer, DateTime Date)> answers,
        IReadOnlyList<string> courses, IReadOnlyList<string> rules)
    {
        var items = new List<PlanItem>();
        foreach (var (u, a, date) in answers)
        {
            if (rules.Count > 0 && a.LeaveAlone) continue;
            var unsure = a.Confidence < 0.35;
            var top = Taxonomy.TypeName(u);
            var asked = Rules.CleanName(a.Folder, 60);
            if (CustomRules.Mention(asked, rules)) top = Taxonomy.Type(asked)?.Name ?? Rules.TitleCase(asked);
            var branch = unsure ? "" : BranchName(a.Branch, courses, rules);
            // the AI said School, but the title names the class
            if (branch == "School" && MatchCourse(a.Title, courses) is { } course) branch = Rules.CleanName(course, 60);
            // a folder the person asked for stays flat, unless their rules name what goes inside it
            if (Taxonomy.Type(top) == null && !CustomRules.Mention(branch, rules)) branch = "";
            var dest = Path.Combine(root, top);
            if (branch != "" && Normalize(branch) != Normalize(top)) dest = Path.Combine(dest, branch);
            // a folder can't move into itself (someone's own "Photos" folder that is one big shoot)
            if (u.IsFolder && Disk.Contains(u.Path, dest)) continue;

            var stem = u.IsFolder ? u.Name : Rules.BaseStem(u.Path);
            var title = Rules.TitleCase(Rules.CleanName(a.Title, 80));
            if (Rules.IsJunk(stem) ? title.Length < 3 : title.Length < 3 || !Rules.KeepsIdentity(stem, title))
                title = Rules.IsJunk(stem) ? "" : Rules.TitleCase(Rules.CleanName(stem));
            if (title == "") title = u.IsFolder ? "Folder" : Rules.SimpleTitle(u.Path);

            var note = unsure ? "AI wasn't sure what this is. Rename it here or untick it." : "";
            string name;
            if (u.IsFolder)
            {
                name = Rules.IsJunk(stem) && !unsure ? title : u.Name;
                if (note == "") note = $"Whole {u.KindName}, moved as one piece. Nothing inside changes.";
            }
            else
            {
                name = Rules.FinalFilename(title, date, Rules.FullExt(u.Path));
                if (u.Companions.Count > 0) note = $"+ {u.Companions.Count} companion file{(u.Companions.Count == 1 ? "" : "s")} move with it";
            }
            var item = new PlanItem(u, name, dest, top) { Note = note, Unsure = unsure };
            if (item.Changes) items.Add(item);
        }
        return [.. items.OrderBy(i => i.DestDir, Disk.NaturalOrder)];
    }
}

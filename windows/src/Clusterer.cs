using System.Text.RegularExpressions;

namespace FileOrganizer;

/// Groups look-alike files so the AI looks at each set once. Most stay single; similar photos taken together and
/// numbered series (Lab1…Lab9.java, Questions (1)…(10).txt) become one set.
public static class Clusterer
{
    public static List<List<OrgUnit>> Group(List<OrgUnit> units, CancellationToken stop)
    {
        var images = units.Where(u => u.Kind == UnitKind.File && Rules.ImageExt.Contains(Rules.Ext(u.Path))).ToList();
        return [.. ImageSets(images, stop), .. NameSeries([.. units.Except(images)])];
    }

    /// Photos in the same folder, taken within 20 minutes of each other, that look alike.
    private static IEnumerable<List<OrgUnit>> ImageSets(List<OrgUnit> images, CancellationToken stop)
    {
        var busy = new ParallelOptions { CancellationToken = stop, MaxDegreeOfParallelism = Math.Max(1, Environment.ProcessorCount / 2) };
        var close = TimeSpan.FromMinutes(20);
        foreach (var folder in images.GroupBy(u => u.Folder, StringComparer.OrdinalIgnoreCase))
        {
            var list = folder.ToArray();
            var times = new DateTime[list.Length];
            Parallel.For(0, list.Length, busy, i => times[i] = Metadata.Taken(list[i].Path) ?? Rules.MadeOn(list[i].Path));
            Array.Sort(times, list);
            // only photos taken close together can be a set, so only those are opened
            var prints = new ulong?[list.Length];
            Parallel.For(0, list.Length, busy, i =>
            {
                if (i > 0 && times[i] - times[i - 1] < close || i + 1 < list.Length && times[i + 1] - times[i] < close) prints[i] = Reader.Fingerprint(list[i].Path);
            });
            var set = new List<OrgUnit>();
            ulong? last = null;
            for (var i = 0; i < list.Length; i++)
            {
                var same = set.Count is > 0 and < 60 && times[i] - times[i - 1] < close && !(prints[i] is { } a && last is { } b && !Reader.Alike(a, b));
                if (!same && set.Count > 0)
                {
                    foreach (var done in Worth(set)) yield return done;
                    set = [];
                }
                set.Add(list[i]);
                last = prints[i] ?? last;
            }
            foreach (var done in Worth(set)) yield return done;
        }
    }

    /// Sets of 2 aren't worth it: split them back into singles.
    private static IEnumerable<List<OrgUnit>> Worth(List<OrgUnit> set) => set.Count >= 3 ? [set] : set.Select(u => new List<OrgUnit> { u });

    /// Same name apart from numbers, same type, same folder: "Lab1.java", "Lab2.java" …
    private static IEnumerable<List<OrgUnit>> NameSeries(List<OrgUnit> units)
    {
        var alone = 0;
        return units.GroupBy(u =>
        {
            var stem = Rules.BaseStem(u.Path);
            // "download (1)", "download (2)" only share a name that says nothing, so each is read on its own
            if (u.IsFolder || Rules.IsJunk(stem)) return "alone " + alone++;
            var name = Regex.Replace(Regex.Replace(stem.ToLowerInvariant(), @"\s*\(\d+\)$", ""), @"\d+", "#");
            return $"{u.Folder}|{name}|{Rules.FullExt(u.Path)}".ToLowerInvariant();
        }).SelectMany(g => g.Count() >= 3 ? g.Chunk(40).Select(c => c.ToList()) : g.Select(u => new List<OrgUnit> { u })).ToList();
    }
}

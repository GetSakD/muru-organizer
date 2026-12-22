namespace FileOrganizer;

/// The only code that moves files. Writes everything down for undo, and never deletes or replaces a file.
public static class Mover
{
    private const int LongestPath = 240;     // older programs stop working at 260

    public sealed class Result
    {
        public required RunRecord Record { get; init; }
        public int Moved { get; set; }
        /// Name and reason of everything that stayed where it was.
        public List<(string Name, string Why)> Left { get; } = [];
    }

    /// Moves nothing if the undo log can't be written: opening it throws.
    public static Result Run(IReadOnlyList<PlanItem> plan, string root)
    {
        var id = DateTimeOffset.UtcNow.ToUnixTimeSeconds();
        while (File.Exists(Path.Combine(History.Dir, $"{id}.json"))) id++;
        var record = new RunRecord { File = $"{id}.json", Date = DateTime.Now, Folder = root };
        var result = new Result { Record = record };
        var emptied = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        using var log = new MoveLog(record.File);

        foreach (var item in plan)
        {
            try
            {
                if (MoveOne(item, root, record, log)) result.Moved++;
                emptied.Add(item.Unit.Folder);
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException) { result.Left.Add((item.Unit.Name, Why(e))); }
        }

        // folders emptied by this cleanup go away, and undo makes them again
        foreach (var folder in emptied.OrderByDescending(f => f.Length))
            for (var d = folder; Disk.Contains(root, d) && !Disk.Same(root, d); d = Path.GetDirectoryName(d)!)
                if (!RemoveIfEmpty(d)) break;

        foreach (var type in plan.Select(p => p.Type).Distinct(StringComparer.OrdinalIgnoreCase))
        {
            var top = Path.Combine(root, type);
            if (!record.Moves.Any(m => Disk.Contains(top, m.To))) continue;
            if (!FolderLook.IsOurs(top) && !record.CreatedFolders.Any(c => Disk.Same(c, top))) record.Marked.Add(top);
            FolderLook.Decorate(top, type);
        }
        // if the record can't be saved, the log stays and becomes the record the next time the app starts
        try
        {
            if (record.Moves.Count > 0) History.Save(record);
            log.Finish();
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
        return result;
    }

    /// False when the item is already where it belongs.
    private static bool MoveOne(PlanItem item, string root, RunRecord record, MoveLog log)
    {
        var unit = item.Unit;
        if (!Disk.Exists(unit.Path)) throw new IOException("it isn't there anymore");
        // keep the original extension no matter what was typed
        var ext = unit.IsFolder ? "" : Rules.FullExt(unit.Path);
        var stem = item.NewName.Trim();
        if (ext != "" && stem.EndsWith("." + ext, StringComparison.OrdinalIgnoreCase)) stem = stem[..^(ext.Length + 1)];

        // room for " 99", so a second file with the same name fits too. A folder also needs room for the files inside it.
        var inside = unit.IsFolder ? Disk.Inside(unit.Path).Take(20000).Select(f => f.FullName.Length - unit.Path.Length).DefaultIfEmpty().Max() : ext.Length + 1;
        var room = LongestPath - item.DestDir.Length - 1 - inside - 3;
        if (room < Math.Min(8, stem.Length)) throw new IOException("the new name would be too long for Windows");
        stem = Rules.CleanName(stem, Math.Min(140, room), keepDate: true);
        if (stem == "") throw new IOException("it needs a name");

        for (var d = item.DestDir; !Disk.Same(d, root); d = Path.GetDirectoryName(d)!)
        {
            if (File.Exists(d)) throw new IOException($"there is already a file called {Path.GetFileName(d)}");
            if (Directory.Exists(d) && Disk.IsLink(new DirectoryInfo(d))) throw new IOException($"{Path.GetFileName(d)} is a shortcut to another place");
        }
        var target = FreePath(item.DestDir, stem, ext, unit);
        if (target == unit.Path) return false;

        var missing = new List<string>();
        for (var d = item.DestDir; !Directory.Exists(d); d = Path.GetDirectoryName(d)!) missing.Add(d);
        var moves = new List<Move> { new(unit.Path, target) };
        var bare = ext == "" ? target : target[..^(ext.Length + 1)];
        foreach (var c in unit.Companions) moves.Add(new(c, $"{bare}.{Rules.Ext(c)}"));

        log.Add(record with { Moves = moves, CreatedFolders = missing });
        var done = new List<Move>();
        try
        {
            Directory.CreateDirectory(item.DestDir);
            foreach (var m in moves)
            {
                MoveIt(m.From, m.To);
                done.Add(m);
            }
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            // a file and its companions stay together
            foreach (var m in Enumerable.Reverse(done).ToList())
                try { MoveIt(m.To, m.From); done.Remove(m); }
                catch (Exception again) when (again is IOException or UnauthorizedAccessException) { }
            record.Moves.AddRange(done);
            if (done.Count > 0) record.CreatedFolders.AddRange(missing);
            else RemoveEmpty(missing);
            throw;
        }
        record.Moves.AddRange(moves);
        record.CreatedFolders.AddRange(missing);
        return true;
    }

    /// Both of these refuse to replace something that is already there.
    private static void MoveIt(string from, string to)
    {
        if (Directory.Exists(from)) Directory.Move(from, to);
        else File.Move(from, to);
    }

    /// The first name that is free, for the file and for its companions: "Title.pdf", "Title 2.pdf", "Title 3.pdf"
    private static string FreePath(string folder, string stem, string ext, OrgUnit unit)
    {
        for (var n = 1; ; n++)
        {
            var name = n == 1 ? stem : $"{stem} {n}";
            var target = Path.Combine(folder, ext == "" ? name : $"{name}.{ext}");
            if (Disk.Same(target, unit.Path)) return target;
            if (!Disk.Exists(target) && !unit.Companions.Any(c => Disk.Exists(Path.Combine(folder, $"{name}.{Rules.Ext(c)}")))) return target;
        }
    }

    private static string Why(Exception e) => (e.HResult & 0xFFFF) switch
    {
        32 or 33 => "it's open in another program",
        5 => "Windows didn't allow it, maybe because it's open in another program",
        112 => "the disk is full",
        _ => e.Message.TrimEnd('.'),
    };

    /// Removes a folder only when nothing at all is left in it.
    private static bool RemoveIfEmpty(string dir)
    {
        try
        {
            if (KnownFolders.IsMain(dir) || Directory.EnumerateFileSystemEntries(dir).Any(p => !FolderLook.IsOurFile(p))) return false;
            FolderLook.Remove(dir);
            Directory.Delete(dir);
            return true;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return false; }
    }

    public static void RemoveEmpty(IEnumerable<string> folders)
    {
        foreach (var d in folders.OrderByDescending(f => f.Length)) RemoveIfEmpty(d);
    }

    // MARK: undo

    /// Puts everything back. Files that are open right now stay, and pressing Undo again gets them later.
    public static (RunRecord Record, string Message) Undo(RunRecord rec)
    {
        int back = 0, gone = 0, locked = 0;
        var restored = rec.Restored.ToList();
        foreach (var m in Enumerable.Reverse(rec.Moves).Where(m => !rec.IsRestored(m)))
        {
            if (!Disk.Exists(m.To) || Disk.Exists(m.From) && !Disk.Same(m.From, m.To))
            {
                if (!Disk.Exists(m.From)) gone++;
                restored.Add(m.To);
                continue;
            }
            if (PutBack(m) == null) { back++; restored.Add(m.To); }
            else locked++;
        }
        var after = rec with { Restored = restored, Undone = locked == 0 };
        if (locked == 0)
        {
            foreach (var f in rec.Marked) FolderLook.Remove(f);
            RemoveEmpty(rec.CreatedFolders);
        }
        History.Save(after);
        var message = $"Put back {back} item{(back == 1 ? "" : "s")} exactly where {(back == 1 ? "it was" : "they were")}.";
        if (gone > 0) message += $" {gone} had been moved since and {(gone == 1 ? "was" : "were")} left alone.";
        if (locked > 0) message += $" {locked} couldn't be moved, probably because {(locked == 1 ? "it's" : "they're")} open in another program. Close {(locked == 1 ? "it" : "them")} and undo again.";
        return (after, message);
    }

    public static (RunRecord Record, string Message) UndoOne(RunRecord rec, Move m)
    {
        if (!Disk.Exists(m.To)) return (rec, "That item isn't there anymore.");
        if (Disk.Exists(m.From) && !Disk.Same(m.From, m.To)) return (rec, "Something with the old name is already back in that spot.");
        if (PutBack(m) is { } why) return (rec, $"Couldn't move it back: {why}.");
        var after = rec with { Restored = [.. rec.Restored, m.To] };
        if (after.Moves.All(after.IsRestored))
        {
            after.Undone = true;
            foreach (var f in rec.Marked) FolderLook.Remove(f);
            RemoveEmpty(rec.CreatedFolders);
        }
        History.Save(after);
        return (after, "Put back: " + Path.GetFileName(m.From));
    }

    /// Null when it worked, otherwise why not.
    private static string? PutBack(Move m)
    {
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(m.From)!);
            MoveIt(m.To, m.From);
            return null;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return Why(e); }
    }
}

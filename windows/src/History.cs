using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace FileOrganizer;

public sealed record Move(string From, string To);

/// Everything one cleanup did, so it can be undone.
public sealed record RunRecord
{
    public required string File { get; init; }
    public required DateTime Date { get; init; }
    public required string Folder { get; init; }
    public List<Move> Moves { get; set; } = [];
    public List<string> CreatedFolders { get; set; } = [];
    public bool Undone { get; set; }
    public List<string> Restored { get; set; } = [];
    public List<string> Marked { get; set; } = [];       // folders that were already there and became ours in this cleanup

    public bool IsRestored(Move m) => Undone || Restored.Contains(m.To);
    [JsonIgnore] public int FolderCount => Moves.Select(m => Path.GetDirectoryName(m.To)).Distinct().Count();
}

/// The finished cleanups, one file each.
public static class History
{
    private static readonly JsonSerializerOptions Pretty = new() { WriteIndented = true };
    public static string Dir => Path.Combine(Store.Dir, "History");

    public static void Save(RunRecord r) => Disk.WriteWhole(Path.Combine(Dir, r.File), JsonSerializer.SerializeToUtf8Bytes(r, Pretty));

    public static List<RunRecord> Load()
    {
        if (!Directory.Exists(Dir)) return [];
        var all = new List<RunRecord>();
        foreach (var path in Directory.EnumerateFiles(Dir, "*.json"))
            try { if (JsonSerializer.Deserialize<RunRecord>(File.ReadAllBytes(path)) is { Moves.Count: > 0 } r) all.Add(r); }
            catch (Exception e) when (e is JsonException or IOException or UnauthorizedAccessException) { }
        return [.. all.OrderByDescending(r => r.Date)];
    }
}

/// The undo record of a cleanup that is still running. Every move is written down here before it happens, one line each,
/// so a crash or a power cut can still be undone. The finished record in History replaces it.
public sealed class MoveLog : IDisposable
{
    private const string Ending = ".moving";
    private readonly FileStream _file;

    public MoveLog(string file)
    {
        Directory.CreateDirectory(History.Dir);
        _file = new FileStream(Path.Combine(History.Dir, file + Ending), FileMode.CreateNew, FileAccess.Write, FileShare.Read);
    }

    public void Add(RunRecord step)
    {
        _file.Write(Encoding.UTF8.GetBytes(JsonSerializer.Serialize(step) + "\n"));
        _file.Flush(true);
    }

    /// Call once the finished record is saved.
    public void Finish()
    {
        _file.Dispose();
        File.Delete(_file.Name);
    }

    public void Dispose() => _file.Dispose();

    /// Turns what an interrupted cleanup left behind into a normal record. Undo skips a move that was written down but never happened.
    public static void Recover()
    {
        if (!Directory.Exists(History.Dir)) return;
        foreach (var path in Directory.GetFiles(History.Dir, "*" + Ending))
            try
            {
                if (!File.Exists(path[..^Ending.Length]))
                {
                    var steps = File.ReadAllLines(path).Select(Read).OfType<RunRecord>().ToList();
                    if (steps.Count > 0)
                        History.Save(steps[0] with
                        {
                            Moves = [.. steps.SelectMany(s => s.Moves)],
                            CreatedFolders = [.. steps.SelectMany(s => s.CreatedFolders)],
                        });
                }
                File.Delete(path);
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }   // tried again at the next start

        // a line cut off by the crash can't be read, and its move never started
        static RunRecord? Read(string line)
        {
            try { return JsonSerializer.Deserialize<RunRecord>(line); } catch (JsonException) { return null; }
        }
    }
}

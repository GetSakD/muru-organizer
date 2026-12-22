using System.Text.Json;

namespace FileOrganizer;

/// Remembers what the AI said about every file. A file that hasn't changed (same size and date) is never read again,
/// so later scans are quick and a cancelled scan continues where it stopped.
public sealed class IndexStore
{
    private sealed record Entry(long Size, DateTime Modified, string Model, AIAnswer Answer);

    private static string FilePath => Path.Combine(Store.Dir, "Data", "index.json");
    private readonly Dictionary<string, Entry> _entries = new(StringComparer.OrdinalIgnoreCase);
    private bool _changed;

    public IndexStore()
    {
        try
        {
            foreach (var (path, e) in JsonSerializer.Deserialize<Dictionary<string, Entry>>(File.ReadAllBytes(FilePath)) ?? []) _entries[path] = e;
        }
        catch (Exception e) when (e is JsonException or IOException or UnauthorizedAccessException) { }
    }

    public AIAnswer? Lookup(string path, string model)
    {
        if (!_entries.TryGetValue(path, out var e) || e.Model != model) return null;
        var f = new FileInfo(path);
        return f.Exists && f.Length == e.Size && f.LastWriteTimeUtc == e.Modified ? e.Answer : null;
    }

    public void Remember(string path, AIAnswer answer, string model)
    {
        var f = new FileInfo(path);
        if (!f.Exists) return;
        _entries[path] = new(f.Length, f.LastWriteTimeUtc, model, answer);
        _changed = true;
    }

    /// After files move, their index entries follow them.
    public void Moved(string from, string to)
    {
        if (!_entries.Remove(from, out var e)) return;
        _entries[to] = e;
        _changed = true;
    }

    public void Save()
    {
        if (!_changed) return;
        try
        {
            Disk.WriteWhole(FilePath, JsonSerializer.SerializeToUtf8Bytes(_entries));
            _changed = false;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }
}

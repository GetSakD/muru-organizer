using System.Text.Json;

namespace FileOrganizer;

/// The person's choices, kept in %LOCALAPPDATA%\File Organizer. Updating the app never touches them.
public sealed class Settings
{
    public string Courses { get; set; } = "";
    public List<string> Rules { get; set; } = [];
    public bool ReviewFirst { get; set; } = true;
    public bool OpenFolders { get; set; } = true;
    public string Model { get; set; } = "";
    public bool AutoUpdateCheck { get; set; } = true;
    public DateTime? LastUpdateCheck { get; set; }
    public DateTime? LastUpdateTry { get; set; }
}

public static class Store
{
    /// The tests set FILE_ORGANIZER_DATA so they never touch real settings or history.
    public static readonly string Dir = Environment.GetEnvironmentVariable("FILE_ORGANIZER_DATA") is { Length: > 0 } d
        ? Path.GetFullPath(d) : Path.Combine(KnownFolders.LocalAppData, "File Organizer");

    private static string SettingsFile => Path.Combine(Dir, "settings.json");
    public static readonly Settings Settings = Load();

    private static Settings Load()
    {
        try { return JsonSerializer.Deserialize<Settings>(File.ReadAllBytes(SettingsFile)) ?? new(); }
        catch (Exception e) when (e is JsonException or IOException or UnauthorizedAccessException) { return new(); }
    }

    public static void Save()
    {
        try { Disk.WriteWhole(SettingsFile, JsonSerializer.SerializeToUtf8Bytes(Settings, new JsonSerializerOptions { WriteIndented = true })); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }
}

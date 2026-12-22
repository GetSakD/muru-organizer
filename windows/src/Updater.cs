using System.Diagnostics;
using System.IO.Compression;
using System.Net.Http;
using System.Net.Http.Json;
using System.Security.Cryptography;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace FileOrganizer;

public enum UpdateState { Idle, Checking, UpToDate, Available, Installing, Failed }

/// Looks for a newer Windows version on GitHub every 7 days (or when asked) and installs it when the person says so.
/// Windows versions are the releases tagged windows-v…; the repo's "latest" release is always the Mac app.
public sealed class Updater : Observable
{
    private const string TagStart = "windows-v";
    private const string AssetName = "File-Organizer-Windows.zip";
    private static readonly string Releases = Environment.GetEnvironmentVariable("FILE_ORGANIZER_RELEASES")   // the tests use their own server
        ?? "https://api.github.com/repos/GetSakD/muru-organizer/releases?per_page=100";
    private static readonly HttpClient Http = new() { Timeout = TimeSpan.FromMinutes(30), DefaultRequestHeaders = { { "User-Agent", "FileOrganizer" } } };

    private sealed record Asset([property: JsonPropertyName("name")] string Name, [property: JsonPropertyName("browser_download_url")] string Url,
        [property: JsonPropertyName("digest")] string? Digest);
    private sealed record Release([property: JsonPropertyName("tag_name")] string Tag, [property: JsonPropertyName("draft")] bool Draft,
        [property: JsonPropertyName("prerelease")] bool Prerelease, [property: JsonPropertyName("assets")] Asset[] Assets)
    {
        public Version Version => System.Version.TryParse(Tag[TagStart.Length..], out var v) ? v : new(0, 0);
    }
    private Release? _release;

    private UpdateState _state;
    public UpdateState State { get => _state; private set { Set(ref _state, value); Changed(nameof(Message)); } }
    private string _problem = "";
    public string NewVersion => _release?.Version.ToString() ?? "";

    public bool Automatic { get => Store.Settings.AutoUpdateCheck; set { Store.Settings.AutoUpdateCheck = value; Store.Save(); Changed(); } }

    public string Message => State switch
    {
        UpdateState.Checking => "Looking on GitHub…",
        UpdateState.Available => $"Version {NewVersion} is ready to install.",
        UpdateState.Installing => "Installing…",
        UpdateState.Failed => _problem,
        UpdateState.UpToDate => "You have the newest version.",
        _ => Store.Settings.LastUpdateCheck is { } d ? $"Last checked {d:MMM d, yyyy} at {d:t}." : "Not checked yet.",
    };

    /// True when it's time for the automatic check. A failed try (offline) waits 6 hours, not 7 days.
    private static bool IsDue(DateTime now) =>
        !(Store.Settings.LastUpdateCheck is { } check && now - check < TimeSpan.FromDays(7))
        && !(Store.Settings.LastUpdateTry is { } tried && now - tried < TimeSpan.FromHours(6));

    public async Task Tick(bool busy)
    {
        if (Automatic && !busy && IsDue(DateTime.Now) && State is UpdateState.Idle or UpdateState.UpToDate) await Check(quietly: true);
    }

    public async Task Check(bool quietly = false)
    {
        State = UpdateState.Checking;
        Store.Settings.LastUpdateTry = DateTime.Now;
        try
        {
            using var limit = new CancellationTokenSource(TimeSpan.FromSeconds(20));
            var all = await Http.GetFromJsonAsync<Release[]>(Releases, limit.Token) ?? [];
            Store.Settings.LastUpdateCheck = DateTime.Now;
            _release = all.Where(r => r.Tag.StartsWith(TagStart) && !r.Draft && !r.Prerelease && r.Assets.Any(a => a.Name == AssetName)).MaxBy(r => r.Version);
            State = _release != null && _release.Version > System.Version.Parse(Installer.Version) ? UpdateState.Available : UpdateState.UpToDate;
        }
        catch (Exception e) when (e is HttpRequestException or OperationCanceledException or JsonException)
        {
            _problem = "Couldn't check for updates: GitHub didn't answer.";
            State = quietly ? UpdateState.Idle : UpdateState.Failed;
        }
        Store.Save();
    }

    /// Downloads and checks the new version, then lets it take over. True when this version has to close now.
    public async Task<bool> Install()
    {
        State = UpdateState.Installing;
        var work = Directory.CreateTempSubdirectory("FileOrganizerUpdate-").FullName;
        try
        {
            var asset = _release!.Assets.First(a => a.Name == AssetName);
            var zip = Path.Combine(work, AssetName);
            await using (var file = File.Create(zip))
            {
                await using var download = await Http.GetStreamAsync(asset.Url);
                await download.CopyToAsync(file);
            }
            await using (var file = File.OpenRead(zip))
                if (asset.Digest != "sha256:" + Convert.ToHexStringLower(await SHA256.HashDataAsync(file))) throw new IOException("the download was damaged");
            var app = Path.Combine(work, "app");
            await Task.Run(() => ZipFile.ExtractToDirectory(zip, app));
            var exe = Path.Combine(app, "FileOrganizer.exe");
            if (!File.Exists(exe) || !System.Version.TryParse(FileVersionInfo.GetVersionInfo(exe).ProductVersion, out var v) || v != _release.Version)
                throw new IOException("the download isn't the version it should be");
            // fails right here, with nothing changed, if Windows doesn't let the new version run
            Process.Start(new ProcessStartInfo(exe, ["--install", "--after", Environment.ProcessId.ToString()]) { UseShellExecute = false })?.Dispose();
            return true;
        }
        catch (Exception e) when (e is HttpRequestException or OperationCanceledException or IOException or UnauthorizedAccessException or InvalidDataException
            or System.ComponentModel.Win32Exception)
        {
            var why = e is System.ComponentModel.Win32Exception ? "Windows didn't let the new version run" : e.Message.TrimEnd('.');
            _problem = $"The update didn't install, so you're still on {Installer.Version}: {why}.";
            State = UpdateState.Failed;
            return false;
        }
    }
}

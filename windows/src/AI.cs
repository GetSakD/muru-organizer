using System.Diagnostics;
using System.Net.Http.Json;
using System.Text.Json;
using System.Text.Json.Nodes;
using Microsoft.Win32;

namespace FileOrganizer;

/// Which Qwen fits this PC. Picked automatically from its memory and graphics card.
public sealed record QwenChoice(string Id, string Label, int Gigabytes)
{
    public static readonly QwenChoice[] Options = [new("qwen3.5:9b", "Qwen 3.5 9B (best)", 7), new("qwen3.5:4b", "Qwen 3.5 4B (faster)", 3)];

    public string Text => $"{Label}, about {Gigabytes} GB";
    public override string ToString() => Text;      // what a screen reader says
    public static double MemoryGB { get; } = GC.GetGCMemoryInfo().TotalAvailableMemoryBytes / 1073741824.0;
    public static double GraphicsGB { get; } = LargestGraphicsCard() / 1073741824.0;

    // a "16 GB" PC reports a little less than 16, and an "8 GB" card a little less than 8
    public static QwenChoice Automatic => MemoryGB >= 15 && GraphicsGB >= 7.5 ? Options[0] : Options[1];
    public static QwenChoice Saved => Options.FirstOrDefault(o => o.Id == Store.Settings.Model) ?? Automatic;

    private static long LargestGraphicsCard()
    {
        long best = 0;
        try
        {
            using var cards = Registry.LocalMachine.OpenSubKey(@"SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}");
            foreach (var name in cards?.GetSubKeyNames().Where(n => n.All(char.IsAsciiDigit)) ?? [])
            {
                using var card = cards!.OpenSubKey(name);
                if (card?.GetValue("HardwareInformation.qwMemorySize") is long size) best = Math.Max(best, size);
            }
        }
        catch (Exception e) when (e is System.Security.SecurityException or UnauthorizedAccessException or IOException) { }
        return best;
    }
}

public enum AIState { Loading, Ready, NeedsOllama, Problem }

/// The AI. Ollama runs Qwen on this PC, and this class finds it, starts it, downloads the model and asks the questions.
public sealed class AIEngine : Observable
{
    private static readonly Uri Server = new("http://127.0.0.1:11434");
    private static readonly HttpClient Http = new(new SocketsHttpHandler { UseProxy = false }) { BaseAddress = Server, Timeout = Timeout.InfiniteTimeSpan };

    private AIState _state = AIState.Loading;
    public AIState State { get => _state; private set { if (Set(ref _state, value)) Changed(nameof(Fix)); } }
    private string _status = "Getting the AI ready…";
    public string Status { get => _status; private set => Set(ref _status, value); }
    private double? _download;
    /// 0…1 while the model downloads.
    public double? DownloadProgress { get => _download; private set => Set(ref _download, value); }
    private QwenChoice _choice = QwenChoice.Saved;
    public QwenChoice Choice { get => _choice; private set => Set(ref _choice, value); }

    /// What the button under the status says, or "" when there is nothing to fix.
    public string Fix => State switch { AIState.NeedsOllama => "Set Up the AI", AIState.Problem => "Try Again", _ => "" };

    /// Set by the command line to use one Ollama model without any setup.
    public string? OnlyModel { get; set; }
    public string ModelId => OnlyModel ?? Choice.Id;

    private Task? _preparing;

    /// Gets the AI ready, downloading the model the first time. Everyone who calls this waits for the same work.
    public Task Prepare()
    {
        if (OnlyModel != null) { State = AIState.Ready; Status = "Using Ollama"; return Task.CompletedTask; }
        if (_preparing is { IsCompleted: false }) return _preparing;
        return _preparing = PrepareNow(Choice);
    }

    public Task SwitchModel(QwenChoice c)
    {
        if (c == Choice) return Task.CompletedTask;
        Store.Settings.Model = c.Id;
        Store.Save();
        Choice = c;
        return _preparing = PrepareNow(c);
    }

    private async Task PrepareNow(QwenChoice c)
    {
        void Say(AIState state, string status, double? download = null)
        {
            if (c != Choice) return;      // the person picked another model in the meantime
            State = state; Status = status; DownloadProgress = download;
        }
        try
        {
            if (State != AIState.Ready) Say(AIState.Loading, "Getting the AI ready…");
            var models = await Models();
            if (models == null)
            {
                if (!StartOllama())
                {
                    Say(AIState.NeedsOllama, "The AI runs with Ollama, a free app that isn't on this PC yet. Without it, files are only sorted by type.");
                    return;
                }
                Say(AIState.Loading, "Starting Ollama…");
                for (var i = 0; i < 40 && models == null; i++) { await Task.Delay(1000); models = await Models(); }
                if (models == null) { Say(AIState.Problem, "Ollama didn't start. Open Ollama from the Start menu, then try again."); return; }
            }
            if (!models.Contains(c.Id))
            {
                await foreach (var part in Pull(c.Id))
                    Say(AIState.Loading, $"Downloading {c.Label} (one time, about {c.Gigabytes} GB)… {part:0%}", part);
            }
            Say(AIState.Ready, $"{c.Label} is running on this PC. Private and free; nothing leaves your computer.");
        }
        catch (Exception e) when (e is HttpRequestException or IOException or JsonException or InvalidOperationException)
        {
            Say(AIState.Problem, $"The AI couldn't be set up: {e.Message.TrimEnd('.')}.");
        }
    }

    private static async Task<HttpContent> Json<T>(T value)
    {
        var body = JsonContent.Create(value);
        await body.LoadIntoBufferAsync();       // so it is sent with its length, which every server understands
        return body;
    }

    /// The models Ollama has, or null when it isn't running.
    private static async Task<HashSet<string>?> Models()
    {
        try
        {
            using var limit = new CancellationTokenSource(TimeSpan.FromSeconds(3));
            var json = await Http.GetFromJsonAsync<JsonObject>("/api/tags", limit.Token);
            return [.. (json?["models"] as JsonArray ?? []).Select(m => m?["name"]?.ToString() ?? "")];
        }
        catch (Exception e) when (e is HttpRequestException or OperationCanceledException or JsonException) { return null; }
    }

    private static async IAsyncEnumerable<double> Pull(string model)
    {
        using var ask = new HttpRequestMessage(HttpMethod.Post, "/api/pull") { Content = await Json(new { model }) };
        using var reply = await Http.SendAsync(ask, HttpCompletionOption.ResponseHeadersRead);
        using var lines = new StreamReader(await reply.Content.ReadAsStreamAsync());
        var parts = new Dictionary<string, (double Done, double Total)>();
        var done = false;
        while (await lines.ReadLineAsync() is { } line)
        {
            if (JsonNode.Parse(line) is not JsonObject o) continue;
            if (o["error"] is { } error)
                throw new InvalidOperationException(error.ToString().Contains("newer version") ? "Ollama is too old for this model. Update Ollama, then try again" : error.ToString());
            done |= o["status"]?.ToString() == "success";
            if (o["digest"]?.ToString() is not { } digest || o["total"] is not { } total) continue;
            parts[digest] = ((double?)o["completed"] ?? 0, (double)total);
            yield return parts.Values.Sum(p => p.Done) / Math.Max(1, parts.Values.Sum(p => p.Total));
        }
        if (!done) throw new InvalidOperationException("the model download stopped");
    }

    /// Starts Ollama if it is on this PC. False when it isn't.
    private static bool StartOllama()
    {
        var folders = new[] { Path.Combine(KnownFolders.LocalAppData, "Programs", "Ollama") }
            .Concat((Environment.GetEnvironmentVariable("PATH") ?? "").Split(';', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries));
        foreach (var dir in folders)
            foreach (var (exe, args) in new[] { ("ollama app.exe", "hidden"), ("ollama.exe", "serve") })
            {
                var path = Path.Combine(dir, exe);
                if (!File.Exists(path)) continue;
                try { Process.Start(new ProcessStartInfo(path, args) { CreateNoWindow = true, UseShellExecute = false })?.Dispose(); return true; }
                catch (System.ComponentModel.Win32Exception) { }
            }
        return false;
    }

    /// Runs Ollama's own installer script in a window the person can see, then gets the model.
    public async Task SetUp()
    {
        if (State == AIState.NeedsOllama)
        {
            State = AIState.Loading;
            Status = "Installing Ollama… A window shows how far it is.";
            try
            {
                using var p = Process.Start(new ProcessStartInfo("powershell.exe",
                    ["-NoProfile", "-ExecutionPolicy", "Bypass", "-Command", "irm https://ollama.com/install.ps1 | iex"]) { UseShellExecute = true });
                if (p != null) await p.WaitForExitAsync();
            }
            catch (System.ComponentModel.Win32Exception) { }
        }
        await Prepare();
    }

    /// Asks the AI one question about a batch of items. Pictures are JPEGs.
    public async Task<string> Ask(string prompt, IReadOnlyList<byte[]> pictures, int items, bool rules, CancellationToken stop)
    {
        using var limit = CancellationTokenSource.CreateLinkedTokenSource(stop);
        limit.CancelAfter(TimeSpan.FromMinutes(10));
        using var question = await Json(new
        {
            model = ModelId,
            prompt = Prompt.Instructions + "\n\n" + prompt,
            images = pictures,
            stream = false,
            think = false,
            format = Prompt.Schema(items, rules),
            keep_alive = "10m",
            options = new { temperature = 0.1, num_ctx = 8192, num_predict = 100 + 120 * items },
        });
        using var reply = await Http.PostAsync("/api/generate", question, limit.Token);
        var json = await reply.Content.ReadFromJsonAsync<JsonObject>(limit.Token);
        if (json?["error"] is { } error) throw new InvalidOperationException(error.ToString());
        var text = json?["response"]?.ToString() ?? "";
        var end = text.LastIndexOf("</think>");
        return end < 0 ? text : text[(end + 8)..];
    }
}

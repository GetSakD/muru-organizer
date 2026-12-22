using System.Collections.ObjectModel;
using System.Net.Http;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace FileOrganizer;

public enum Phase { Idle, Scanning, Review, Applying, Done }

/// Runs a cleanup from start to finish. The window and the command line both use this.
public sealed class Organizer : Observable
{
    public AIEngine AI { get; } = new();
    private readonly IndexStore _index = new();
    private CancellationTokenSource _stop = new();

    private Phase _phase;
    public Phase Phase { get => _phase; private set { if (Set(ref _phase, value)) Changed(nameof(IsBusy)); } }
    public bool IsBusy => Phase is Phase.Scanning or Phase.Review or Phase.Applying;
    private string _message = "";
    /// How the last cleanup ended.
    public string Message { get => _message; private set => Set(ref _message, value); }
    /// True when the message is bad news.
    public bool Failed { get; private set; }

    public string Root { get; private set; } = KnownFolders.Desktop;
    public List<PlanItem> Plan { get; private set; } = [];
    public RunRecord? LastRun { get; private set; }

    private double _progress;
    public double Progress { get => _progress; private set { if (Set(ref _progress, value)) Changed(nameof(ProgressText)); } }
    private int _found;
    public int Found { get => _found; private set { if (Set(ref _found, value)) Changed(nameof(ProgressText)); } }
    private string _current = "";
    public string Current { get => _current; private set => Set(ref _current, value); }
    public string ProgressText => Found == 0 ? $"Looking through {Path.GetFileName(Root)}…" : $"Reading with AI… {(int)Math.Round(Progress * Found)} of {Found} items";

    private List<RunRecord> _history = [];
    public List<RunRecord> History { get => _history; private set => Set(ref _history, value); }

    public ObservableCollection<string> CustomRuleList { get; } = [.. Store.Settings.Rules];
    /// Also sort what earlier cleanups already put away (for when the rules changed).
    private bool _redo;
    public bool Redo { get => _redo; set => Set(ref _redo, value); }
    public bool ReviewFirst { get => Store.Settings.ReviewFirst; set { Store.Settings.ReviewFirst = value; Store.Save(); Changed(); } }
    public bool OpenFolders { get => Store.Settings.OpenFolders; set { Store.Settings.OpenFolders = value; Store.Save(); Changed(); } }
    public string CoursesText { get => Store.Settings.Courses; set { Store.Settings.Courses = value; Store.Save(); Changed(); } }
    private static List<string> Courses => [.. Store.Settings.Courses.Split('\n', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries)];

    public Organizer()
    {
        MoveLog.Recover();
        History = FileOrganizer.History.Load();
    }

    public void AddRule(string text)
    {
        var r = CustomRules.Tidy(text);
        if (r == "" || CustomRuleList.Contains(r)) return;
        CustomRuleList.Add(r);
        SaveRules();
    }
    public void RemoveRule(string r) { CustomRuleList.Remove(r); SaveRules(); }
    private void SaveRules() { Store.Settings.Rules = [.. CustomRuleList]; Store.Save(); }

    private void Finish(string message, bool failed = false) { Failed = failed; Message = message; Phase = Phase.Done; }
    public void Reset() { Plan = []; Phase = Phase.Idle; }
    public void Cancel() => _stop.Cancel();

    // MARK: scan

    /// Scans, and applies right away when the person turned the review off.
    public async Task Start(string folder)
    {
        await Scan(folder);
        if (Phase == Phase.Review && !ReviewFirst) await Apply();
    }

    /// Fills `Plan`. Nothing moves.
    public async Task Scan(string folder, IReadOnlyList<string>? extraRules = null)
    {
        if (Rules.RefuseReason(folder) is { } no) { Finish(no, failed: true); return; }
        Root = Path.TrimEndingDirectorySeparator(folder);
        Plan = [];
        Progress = 0; Found = 0; Current = "";
        Changed(nameof(ProgressText));
        _stop = new();
        Phase = Phase.Scanning;
        try
        {
            await ScanNow([.. CustomRuleList, .. extraRules ?? []], _stop.Token);
            Current = "";
            if (Plan.Count == 0) Finish("Nothing to organize here. It's already tidy.");
            else Phase = Phase.Review;
        }
        catch (OperationCanceledException) { Phase = Phase.Idle; }
        finally { _index.Save(); }
    }

    private async Task ScanNow(List<string> rules, CancellationToken stop)
    {
        var courses = Courses;
        string root = Root;
        await AI.Prepare().WaitAsync(stop);
        bool open = OpenFolders, redo = Redo;
        var units = await Task.Run(() => Inventory.Scan(root, open, redo, stop), stop);
        units = [.. units.OrderBy(u => u.IsFolder ? 0 : 1)];
        Found = units.Count;

        // 1. anything unchanged since last time comes straight from the index (no reading, no AI)
        var model = AnswerKey(rules, courses);
        var answers = new List<(OrgUnit, AIAnswer, DateTime)>();
        var todo = new List<OrgUnit>();
        await Task.Run(() =>
        {
            foreach (var u in units)
            {
                stop.ThrowIfCancellationRequested();
                var known = QuickAnswer(u, rules) ?? (u.IsFolder ? null : _index.Lookup(u.Path, model));
                if (known != null) answers.Add((u, known, Rules.FileDate(u.Path)));
                else todo.Add(u);
            }
        }, stop);
        var done = answers.Count;
        Progress = (double)done / Math.Max(units.Count, 1);
        // 2. look-alike photos and numbered series become one set each
        Current = "Grouping look-alike files…";
        var work = await Task.Run(() => Clusterer.Group(todo, stop), stop);
        // 3. batches: up to 6 documents or 3 pictures per AI request; the next batch is read while the AI works
        var batches = MakeBatches(work);
        ScanLog.Start($"{root}: {units.Count} items in {batches.Count} batches, {AI.ModelId}");
        var aiWorks = AI.State == AIState.Ready;
        Task<Prepared[]>? next = null;
        for (var b = 0; b < batches.Count; b++)
        {
            stop.ThrowIfCancellationRequested();
            var batch = batches[b];
            Current = string.Join(", ", batch.Select(s => s[0].Name + (s.Count > 1 ? $" (+{s.Count - 1} like it)" : "")));
            var prepared = await (next ?? PrepareAll(batch, root)).WaitAsync(stop);
            next = b + 1 < batches.Count ? PrepareAll(batches[b + 1], root) : null;
            var started = DateTime.Now;
            var got = aiWorks ? await AskBatch(prepared, courses, rules, stop) : [];
            ScanLog.Note($"batch {b + 1}: {batch.Sum(s => s.Count)} items ({prepared.Count(p => p.Picture != null)} pictures) in {(DateTime.Now - started).TotalSeconds:0.0}s");
            for (var k = 0; k < prepared.Length; k++)
            {
                var p = prepared[k];
                var answer = got.GetValueOrDefault(k) ?? new AIAnswer();     // no answer: confidence 0, so it is flagged in the review
                for (var i = 0; i < p.Members.Count; i++)
                {
                    var m = p.Members[i];
                    // a set keeps its order
                    var a = p.Members.Count > 1 && Rules.IsJunk(Rules.BaseStem(m.Path)) ? answer with { Title = $"{answer.Title} {i + 1:00}" } : answer;
                    if (answer.Confidence >= 0.35 && !m.IsFolder) _index.Remember(m.Path, a, model);
                    answers.Add((m, a, p.Dates[i]));
                }
            }
            _index.Save();
            done += batch.Sum(s => s.Count);
            Progress = (double)done / Math.Max(units.Count, 1);
        }
        ScanLog.Note("done");
        Plan = Planner.Build(root, answers, courses, rules);
    }

    /// Answers are remembered per model, rules and classes, so changing any of them asks the AI again.
    private string AnswerKey(List<string> rules, List<string> courses) =>
        AI.ModelId + "#" + Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(string.Join("\n", [.. rules, "|", .. courses]))))[..12];

    /// Installers, zips and music with a real name don't need the AI: the type says where they go.
    private static AIAnswer? QuickAnswer(OrgUnit u, List<string> rules)
    {
        if (rules.Count > 0 || u.IsFolder) return null;
        var ext = Rules.Ext(u.Path);
        var stem = Rules.BaseStem(u.Path);
        return (Rules.InstallerExt.Contains(ext) || Rules.ArchiveExt.Contains(ext) || Rules.AudioExt.Contains(ext)) && !Rules.IsJunk(stem)
            ? new AIAnswer { Title = stem, Confidence = 1 } : null;
    }

    private static List<List<List<OrgUnit>>> MakeBatches(List<List<OrgUnit>> work)
    {
        static bool Visual(OrgUnit u)
        {
            var ext = Rules.Ext(u.Path);
            return u.Kind is UnitKind.Shoot or UnitKind.Model || Rules.ImageExt.Contains(ext) || Rules.VideoExt.Contains(ext);
        }
        var pictures = work.ToLookup(set => Visual(set[0]));
        return [.. pictures[false].Chunk(6).Concat(pictures[true].Chunk(3)).Select(b => b.ToList())];
    }

    /// Everything the AI needs to know about one item, read ahead of time.
    private sealed record Prepared(List<OrgUnit> Members, DateTime[] Dates, string Text, byte[]? Picture);

    private static Task<Prepared[]> PrepareAll(List<List<OrgUnit>> sets, string root) =>
        Task.WhenAll(sets.Select(s => Task.Run(() => PrepareOne(s, root))));

    private static async Task<Prepared> PrepareOne(List<OrgUnit> members, string root)
    {
        static string Cut(string s, int max) => s.Length > max ? s[..max] : s;
        var unit = members[0];
        var where = Path.GetRelativePath(root, unit.Path);
        DateTime[] dates = [.. members.Select(m => m.IsFolder ? DateTime.Now : Rules.FileDate(m.Path))];
        string text, seen;
        byte[]? picture;
        if (unit.IsFolder)
        {
            text = $"A FOLDER kept whole ({unit.KindName}). Name: {unit.Name}. Now at: {where}. Contents: {Cut(unit.Summary, 700)}";
            if (Inventory.SampleDocument(unit.Path) is { } doc && await Reader.Read(doc) is { Text: not "" } inside)
                text += $"\nText from {Path.GetFileName(doc)}: {Cut(inside.Text, 500)}";
            var look = Inventory.SamplePicture(unit.Path) is { } sample ? await Reader.Read(sample) : new();
            (seen, picture) = (look.Visual, look.Picture);
            text += "\n(Title = the folder's new name; keep its meaningful words.)";
        }
        else
        {
            var c = await Reader.Read(unit.Path);
            text = members.Count > 1
                ? $"A SET of {members.Count} similar files that belong together (one answer covers them all; the title describes the set). Names: {string.Join(", ", members.Take(12).Select(m => m.Name))}. Now at: {where}. Type: {Rules.Kind(unit.Path)}. Date: {Rules.DayString(dates[0])}. Details of the first one below."
                : $"A FILE. Name: {unit.Name}. Now at: {where}. Type: {Rules.Kind(unit.Path)}. Date: {Rules.DayString(dates[0])}.";
            if (Metadata.Describe(unit.Path) is { Length: > 0 } known) text += $" Windows knows: {known}.";
            if (Metadata.DownloadedFrom(unit.Path) is { Length: > 0 } from) text += $" Downloaded from: {from}.";
            var words = System.Text.RegularExpressions.Regex.Replace(Cut(c.Text.Trim(), 1200), @"\s+", " ");
            if (words != "") text += "\nContent: " + words;
            (seen, picture) = (c.Visual, c.Picture);
            if (words == "" && picture == null) text += "\n(Content can't be read; use the name, type and folder.)";
        }
        if (seen != "") text += "\nSeen in its picture: " + Cut(seen, 500);
        return new(members, dates, text, picture);
    }

    /// One AI request for the whole batch; falls back to one item at a time if the answer can't be read.
    private async Task<Dictionary<int, AIAnswer>> AskBatch(Prepared[] items, List<string> courses, List<string> rules, CancellationToken stop)
    {
        async Task<Dictionary<int, AIAnswer>> Ask(Prepared[] some, string ending)
        {
            var pictures = new List<byte[]>();
            var texts = some.Select((p, i) =>
            {
                var t = $"### Item {i + 1}\n{p.Text}";
                if (p.Picture == null) return t;
                pictures.Add(p.Picture);
                return t + $"\n(Picture {pictures.Count} shows this item.)";
            }).ToList();
            var reply = await AI.Ask(Prompt.BuildBatch(texts, courses, rules) + ending, pictures, some.Length, rules.Count > 0, stop);
            ScanLog.Note("AI: " + (reply.Length > 600 ? reply[..600] : reply).ReplaceLineEndings(" "));
            return Prompt.ParseBatch(reply);
        }
        try
        {
            foreach (var ending in new[] { "", "\n\nReturn ONLY the JSON array." })
            {
                var got = await Ask(items, ending);
                if (got.Keys.Count(k => k >= 0 && k < items.Length) >= Math.Max(1, items.Length - 1)) return got;
            }
            var result = new Dictionary<int, AIAnswer>();
            for (var i = 0; i < items.Length && items.Length > 1; i++)
                if ((await Ask([items[i]], "")).GetValueOrDefault(0) is { } a) result[i] = a;
            return result;
        }
        catch (Exception e) when (e is HttpRequestException or JsonException or IOException or InvalidOperationException
            || e is OperationCanceledException && !stop.IsCancellationRequested)
        {
            ScanLog.Note("error: " + e.Message);
            return [];
        }
    }

    // MARK: apply (the only step that changes files) and undo

    public async Task Apply()
    {
        Phase = Phase.Applying;
        var (plan, root) = (Plan.Where(p => p.Include).ToList(), Root);
        Mover.Result result;
        try { result = await Task.Run(() => Mover.Run(plan, root)); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            Finish("Nothing was moved, because the undo record couldn't be saved. Check that your disk isn't full.", failed: true);
            return;
        }
        foreach (var m in result.Record.Moves) _index.Moved(m.From, m.To);
        _index.Save();
        LastRun = result.Record;
        LoadHistory();
        Plan = [];
        var message = $"Organized {result.Moved} item{(result.Moved == 1 ? "" : "s")} into simple folders.";
        if (result.Left.Count > 0)
        {
            message += $"\n{result.Left.Count} stayed where {(result.Left.Count == 1 ? "it was" : "they were")}:";
            foreach (var (name, why) in result.Left.Take(5)) message += $"\n{name}: {why}";
            if (result.Left.Count > 5) message += $"\nand {result.Left.Count - 5} more";
        }
        Finish(message, failed: result.Moved == 0 && result.Left.Count > 0);
    }

    public async Task<string> Undo(RunRecord rec) => await Undoing(() => Mover.Undo(rec));
    public async Task<string> UndoOne(RunRecord rec, Move m) => await Undoing(() => Mover.UndoOne(rec, m));

    private async Task<string> Undoing(Func<(RunRecord Record, string Message)> work)
    {
        try
        {
            var (after, message) = await Task.Run(work);
            if (LastRun?.File == after.File) LastRun = after;
            LoadHistory();
            return message;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return $"The undo didn't finish: {e.Message.TrimEnd('.')}. Try again."; }
    }

    /// Undo from the page that shows a finished cleanup.
    public async Task UndoLast() { if (LastRun is { } r) Finish(await Undo(r)); }

    public void LoadHistory() => History = FileOrganizer.History.Load();
}

/// Data\scan-log.txt shows how fast the last scan was and what the AI answered.
public static class ScanLog
{
    private static string FilePath => Path.Combine(Store.Dir, "Data", "scan-log.txt");

    public static void Start(string s) => Write(s, FileMode.Create);
    public static void Note(string s) => Write("   " + s, FileMode.Append);

    private static void Write(string s, FileMode mode)
    {
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(FilePath)!);
            using var w = new StreamWriter(new FileStream(FilePath, mode));
            w.WriteLine($"{DateTime.Now:HH:mm:ss} {s}");
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }
}

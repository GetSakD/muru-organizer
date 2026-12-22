using System.Text.Json;
using System.Text.Json.Nodes;

namespace FileOrganizer;

/// What the AI said about one item.
public sealed record AIAnswer
{
    public string Title { get; init; } = "";
    public string Branch { get; init; } = "";       // School, Money… or one of the classes
    public string Folder { get; init; } = "";       // only when one of the person's own rules names a folder
    public bool LeaveAlone { get; init; }           // only when one of the person's own rules says so
    public double Confidence { get; init; }
}

/// What we ask the AI. The same words as the Mac app.
public static class Prompt
{
    public const string Instructions =
        "You organize a person's files so anything can be found in seconds. " +
        "For each item you get, decide two things: a clear title and the one branch it belongs to. " +
        "Titles are 2 to 7 words, topic first, like \"CSS 142 Midterm 2 Study Guide\" or \"Chase Bank Statement\". " +
        "If the current name already has real words or numbers (a person's name, a project, a number like -3), keep them all in the title. " +
        "Never invent facts. If you truly can't tell what something is, use a low confidence. " +
        "Answer with JSON only, no other text.";

    public static string BuildBatch(IReadOnlyList<string> items, IReadOnlyList<string> courses, IReadOnlyList<string> rules)
    {
        var p = "Branches (name: what goes there):\n" + string.Join("\n", Taxonomy.Branches.Select(b => $"- {b.Name}: {b.Hint}"));
        if (courses.Count > 0)
            p += "\n" + string.Join("\n", courses.Select(c => $"- {c}: only things from this exact class. Work from any other class goes in School"));
        if (rules.Count > 0)
            p += "\n\nThe person's own rules. They win over everything above, but only for items they are about:\n" + string.Join("\n", rules.Select(r => "- " + r));
        p += "\n\nItems to organize:\n\n" + string.Join("\n\n", items);
        var extra = rules.Count == 0 ? "" : ", \"folder\": \"folder name if one of the person's own rules asks for one for this item, else empty\", \"leave_alone\": false";
        p += "\n\nReply with ONLY a JSON array, one object per item, in order:\n" +
            "[{\"item\": 1, \"title\": \"clear title, 2 to 7 words, no date, no extension\", \"branch\": \"one branch from the list\"" + extra + ", \"confidence\": 0.9}]";
        if (rules.Count > 0) p += "\nSet leave_alone to true only if one of the person's own rules says not to touch that item.";
        return p;
    }

    /// The shape Ollama has to stick to.
    public static JsonObject Schema(int items, bool rules)
    {
        static JsonObject Of(string type) => new() { ["type"] = type };
        var fields = new JsonObject { ["item"] = Of("integer"), ["title"] = Of("string"), ["branch"] = Of("string") };
        if (rules) { fields["folder"] = Of("string"); fields["leave_alone"] = Of("boolean"); }
        fields["confidence"] = Of("number");
        return new()
        {
            ["type"] = "array", ["minItems"] = items, ["maxItems"] = items,
            ["items"] = new JsonObject
            {
                ["type"] = "object",
                ["required"] = new JsonArray([.. fields.Select(f => (JsonNode)f.Key)]),
                ["properties"] = fields,
            },
        };
    }

    /// Reads `[{"item": 1, ...}, ...]` (or a single object) into answers keyed by 0-based item index. Models sometimes write
    /// numbers as text, or something around the JSON, so nothing about the answer is taken for granted.
    public static Dictionary<int, AIAnswer> ParseBatch(string text)
    {
        var result = new Dictionary<int, AIAnswer>();
        var i = 0;
        foreach (var o in Objects(text))
        {
            i++;
            try
            {
                result[(int)Number(o["item"], i) - 1] = new AIAnswer
                {
                    Title = Text(o["title"]), Branch = Text(o["branch"]), Folder = Text(o["folder"]),
                    LeaveAlone = o["leave_alone"] is JsonValue v && v.TryGetValue<bool>(out var leave) && leave,
                    Confidence = Number(o["confidence"], 0.5),
                };
            }
            catch (ArgumentException) { }   // the same field twice
        }
        return result;

        static string Text(JsonNode? n) => n is JsonValue v && v.TryGetValue<string>(out var s) ? s : "";
        static double Number(JsonNode? n, double otherwise) => n is JsonValue v
            ? v.TryGetValue<double>(out var d) ? d : double.TryParse(Text(v), System.Globalization.CultureInfo.InvariantCulture, out d) ? d : otherwise
            : otherwise;
    }

    private static IEnumerable<JsonObject> Objects(string text)
    {
        foreach (var (open, close) in new[] { ('[', ']'), ('{', '}') })
        {
            int s = text.IndexOf(open), e = text.LastIndexOf(close);
            if (s < 0 || e <= s) continue;
            JsonNode? node;
            try { node = JsonNode.Parse(text[s..(e + 1)]); } catch (JsonException) { continue; }
            if (node is JsonArray a && a.Count > 0 && a.All(x => x is JsonObject)) return a.Select(x => x!.AsObject());
            if (node is JsonObject o) return [o];
        }
        return [];
    }
}

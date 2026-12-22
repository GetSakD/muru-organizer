using System.Text.RegularExpressions;

namespace FileOrganizer;

/// The rules people type in their own words ("put receipts in a folder called Taxes").
public static class CustomRules
{
    private const int MaxLength = 300;

    public static string Tidy(string s)
    {
        var t = Regex.Replace(s, @"\s+", " ").Trim();
        return t.Length > MaxLength ? t[..MaxLength] : t;
    }

    /// True if the person's rules mention this folder by name, so the AI can't make folders up.
    public static bool Mention(string folder, IReadOnlyList<string> rules)
    {
        static string Words(string s) => " " + string.Join(" ", Regex.Matches(s.ToLowerInvariant(), @"[\p{L}\p{N}]+").Select(m => m.Value)) + " ";
        var f = Words(folder);
        return f.Length > 2 && rules.Any(r => Words(r).Contains(f));
    }
}

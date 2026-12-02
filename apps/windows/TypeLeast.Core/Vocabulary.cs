using System.Text;
using System.Text.RegularExpressions;

namespace TypeLeast.Core;

public sealed record VocabularyRule(string Original, string Replacement, string Context = "");

/// <summary>User vocabulary. Replacement spans are chosen against the original text, once.</summary>
public static class Vocabulary
{
    private const string Word = @"[A-Za-z\u00c0-\u024f\u1e00-\u1eff\p{Nd}_]";
    private static readonly Regex Boundaries = new(@"[。！？!?\r\n]|\.(?=\s|$)", RegexOptions.CultureInvariant);
    private static readonly Regex WordCharacter = new(Word, RegexOptions.CultureInvariant);
    private sealed record Replacement(int Start, int Length, int Order, VocabularyRule Rule);

    public static string[] Hotwords(string? text) => (text ?? "")
        .Split(['\r', '\n', '\u2028', '\u2029'], StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries)
        .Where(word => word.Length is > 0 and <= 120).Distinct(StringComparer.Ordinal).Take(200).ToArray();

    public static string[] ProtectedTerms(IEnumerable<VocabularyRule> rules, string hotwords) =>
        Hotwords(hotwords).Concat(rules.SelectMany(rule => new[] { rule.Original, rule.Replacement }))
            .Where(term => !string.IsNullOrWhiteSpace(term) && term.Length <= 120)
            .Distinct(StringComparer.OrdinalIgnoreCase).Take(100).ToArray();

    public static string Apply(IEnumerable<VocabularyRule> rules, string text)
    {
        if (text.Length == 0) return text;
        var matches = new List<Replacement>();
        var index = 0;
        foreach (var rule in rules)
        {
            if (string.IsNullOrEmpty(rule.Original) || string.IsNullOrEmpty(rule.Replacement)) continue;
            var left = WordCharacter.IsMatch(rule.Original[..1]) ? "(?<!" + Word + ")" : "";
            var right = WordCharacter.IsMatch(rule.Original[^1..]) ? "(?!" + Word + ")" : "";
            var pattern = left + Regex.Escape(rule.Original) + right;
            foreach (Match match in Regex.Matches(text, pattern, RegexOptions.IgnoreCase | RegexOptions.CultureInvariant))
                if (string.IsNullOrEmpty(rule.Context) || InSentence(text, match, rule.Context))
                    matches.Add(new Replacement(match.Index, match.Length, index, rule));
            index++;
        }
        if (matches.Count == 0) return text;
        var output = new StringBuilder(text.Length);
        var end = 0;
        foreach (var match in matches.OrderBy(match => match.Start).ThenByDescending(match => match.Length)
                     .ThenByDescending(match => !string.IsNullOrEmpty(match.Rule.Context)).ThenBy(match => match.Order))
        {
            if (match.Start < end) continue;
            output.Append(text, end, match.Start - end);
            output.Append(match.Rule.Replacement);
            end = match.Start + match.Length;
        }
        return output.Append(text, end, text.Length - end).ToString();
    }

    private static bool InSentence(string text, Match match, string context)
    {
        var start = 0;
        var end = text.Length;
        foreach (Match separator in Boundaries.Matches(text))
        {
            if (separator.Index >= match.Index) { end = separator.Index; break; }
            start = separator.Index + separator.Length;
        }
        return match.Index + match.Length <= end &&
            text.AsSpan(start, end - start).Contains(context, StringComparison.OrdinalIgnoreCase);
    }
}

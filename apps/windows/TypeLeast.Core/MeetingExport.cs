using System.Globalization;
using System.Text;

namespace TypeLeast.Core;

/// <summary>Formats meeting transcripts as Markdown or SubRip (.srt) subtitles.</summary>
public static class MeetingExport
{
    public static string FormatSrtTime(double seconds)
    {
        var clamped = Math.Max(0, double.IsFinite(seconds) ? seconds : 0);
        var span = TimeSpan.FromSeconds(clamped);
        var hours = (int)span.TotalHours;
        return string.Format(CultureInfo.InvariantCulture, "{0:00}:{1:00}:{2:00},{3:000}",
            hours, span.Minutes, span.Seconds, span.Milliseconds);
    }

    public static string SpeakerLabel(string? speaker, string microphoneLabel, string systemLabel)
    {
        if (string.IsNullOrWhiteSpace(speaker)) return "";
        var parts = speaker.Split(':', 2);
        var name = parts[0] switch
        {
            "microphone" => microphoneLabel,
            "system" => systemLabel,
            _ => parts[0],
        };
        return parts.Length > 1 && parts[1].Length > 0 ? name + " " + parts[1] : name;
    }

    public static string ToSrt(IReadOnlyList<MeetingSegment> segments, string microphoneLabel = "麦克风",
        string systemLabel = "系统声音", Func<string, string>? normalize = null)
    {
        if (segments.Count == 0) return "";
        var sb = new StringBuilder();
        var index = 1;
        for (var i = 0; i < segments.Count; i++)
        {
            var seg = segments[i];
            var text = (normalize?.Invoke(seg.Text) ?? seg.Text).Trim();
            if (text.Length == 0) continue;
            var start = Math.Max(0, seg.Start);
            var end = seg.End is { } explicitEnd && explicitEnd > start
                ? explicitEnd
                : (i + 1 < segments.Count && segments[i + 1].Start > start ? segments[i + 1].Start : start + 4);
            var label = SpeakerLabel(seg.Speaker, microphoneLabel, systemLabel);
            sb.AppendLine(index.ToString(CultureInfo.InvariantCulture));
            sb.Append(FormatSrtTime(start)).Append(" --> ").AppendLine(FormatSrtTime(end));
            sb.AppendLine(label.Length > 0 ? $"[{label}] {text}" : text);
            sb.AppendLine();
            index++;
        }
        return sb.ToString();
    }

    public static string ToMarkdown(IReadOnlyList<MeetingSegment> segments, string fallbackText,
        string microphoneLabel = "麦克风", string systemLabel = "系统声音", Func<string, string>? normalize = null)
    {
        var sb = new StringBuilder();
        sb.AppendLine("# Conference Transcript");
        sb.AppendLine();
        if (segments.Count == 0)
        {
            sb.AppendLine((normalize?.Invoke(fallbackText) ?? fallbackText).Trim());
            return sb.ToString();
        }
        foreach (var seg in segments)
        {
            var text = (normalize?.Invoke(seg.Text) ?? seg.Text).Trim();
            if (text.Length == 0) continue;
            var stamp = TimeSpan.FromSeconds(Math.Max(0, seg.Start)).ToString(@"mm\:ss", CultureInfo.InvariantCulture);
            var label = SpeakerLabel(seg.Speaker, microphoneLabel, systemLabel);
            sb.Append("- **").Append(stamp).Append("**");
            if (label.Length > 0) sb.Append(" · ").Append(label);
            sb.Append(": ").AppendLine(text);
        }
        return sb.ToString();
    }
}

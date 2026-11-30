using System;
using System.Reflection;
using SkiaSharp;

namespace TypeLeast.Ui;

internal static class SkiaLabel
{
    private static readonly Lazy<SKTypeface> Sans = new(() => Embedded("TypeLeast.Inter", "Segoe UI"));
    private static readonly Lazy<SKTypeface> Serif = new(() => Embedded("TypeLeast.LibreCaslonText", "Georgia"));
    private static readonly Lazy<SKTypeface> Cjk = new(() => SKTypeface.FromFamilyName("Microsoft YaHei UI") ?? SKTypeface.Default);

    private static SKTypeface Embedded(string name, string fallback)
    {
        using var stream = Assembly.GetExecutingAssembly().GetManifestResourceStream(name);
        using var data = stream is null ? null : SKData.Create(stream);
        return (data is null ? null : SKTypeface.FromData(data)) ?? SKTypeface.FromFamilyName(fallback) ?? SKTypeface.Default;
    }

    private static SKFont Font(string text, float size, bool serif)
    {
        foreach (var c in text)
            if (c is >= '\u3000' and <= '\uD7FF') return new SKFont(Cjk.Value, size);
        return new SKFont(serif ? Serif.Value : Sans.Value, size);
    }

    public static float Measure(string text, float size)
    {
        using var font = Font(text, size, serif: false);
        return font.MeasureText(text);
    }

    public static void Draw(SKCanvas canvas, string text, float x, float centerY, float size, SKColor color,
        bool serif = false, float maximum = float.MaxValue, SKTextAlign align = SKTextAlign.Center)
    {
        if (text.Length == 0 || maximum <= 0) return;
        using var font = Font(text, size, serif);
        if (font.MeasureText(text) > maximum)
        {
            var end = text.Length;
            while (end > 0 && font.MeasureText(text[..end] + "…") > maximum)
            {
                end--;
                if (end > 0 && char.IsHighSurrogate(text[end - 1])) end--;
            }
            text = text[..end] + "…";
        }
        using var paint = new SKPaint { Color = color, IsAntialias = true };
        var metrics = font.Metrics;
        canvas.DrawText(text, x, centerY - (metrics.Ascent + metrics.Descent) / 2, align, font, paint);
    }
}

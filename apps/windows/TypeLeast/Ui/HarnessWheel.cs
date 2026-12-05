using System;
using System.Collections.Generic;
using System.Linq;
using System.Windows;
using System.Windows.Interop;
using System.Windows.Media;
using SkiaSharp;
using TypeLeast.Core;
using static TypeLeast.Core.HarnessWheelSelection;

namespace TypeLeast.Ui;

/// <summary>A no-activate two-ring selector. The empty angular seams and center cancel selection.</summary>
internal sealed class HarnessWheel : Window
{
    private const double Size = 420, Center = Size / 2;
    private readonly SkiaSurface drawing;
    private readonly AgentLibraryItem[] skills;
    private readonly AgentLibraryItem[] servers;
    private readonly Point initialPointer;
    private readonly HarnessWheelSelection selection;
    private bool frameAttached;
    private bool pointerArmed;
    private TimeSpan hoverStarted;
    public event Action? ItemClicked;

    public HarnessWheel(IReadOnlyList<AgentLibraryItem> items)
    {
        skills = items.Where(item => item.Kind == "skill").Take(16).ToArray();
        servers = items.Where(item => item.Kind == "mcp").Take(16).ToArray();
        selection = new HarnessWheelSelection(skills.Length, servers.Length);
        var mouse = System.Windows.Forms.Cursor.Position;
        initialPointer = new Point(mouse.X, mouse.Y);
        Width = Height = Size;
        WindowStyle = WindowStyle.None;
        AllowsTransparency = true;
        Background = Brushes.Transparent;
        Topmost = true;
        ShowActivated = false;
        ShowInTaskbar = false;
        Focusable = false;
        ResizeMode = ResizeMode.NoResize;
        drawing = new SkiaSurface(Paint);
        PreviewMouseLeftButtonUp += (_, e) =>
        {
            UpdatePointer(null, EventArgs.Empty);
            if (Selected is null) return;
            e.Handled = true;
            ItemClicked?.Invoke();
        };
        Content = drawing;
        SourceInitialized += (_, _) => Native.MakeNoActivate(new WindowInteropHelper(this).Handle);
        Loaded += (_, _) => Place();
        DpiChanged += (_, _) => Dispatcher.InvokeAsync(Place);
        Closed += (_, _) =>
        {
            if (frameAttached) CompositionTarget.Rendering -= UpdatePointer;
            frameAttached = false;
            drawing.Dispose();
        };
    }

    private AgentLibraryItem[] Options => selection.ShowsMcp ? servers : skills;
    private AgentLibraryItem? Selected => selection.Item is { } index ? Options[index] : null;

    public void Open()
    {
        Show();
        Place();
        if (frameAttached) return;
        frameAttached = true;
        CompositionTarget.Rendering += UpdatePointer;
    }

    public AgentLibraryItem? Finish()
    {
        UpdatePointer(null, EventArgs.Empty);
        var chosen = Selected;
        Close();
        return chosen;
    }

    private void Place()
    {
        var handle = new WindowInteropHelper(this).Handle;
        if (handle == IntPtr.Zero || !Native.GetWindowRect(handle, out var rect)) return;
        var mouse = new System.Drawing.Point((int)initialPointer.X, (int)initialPointer.Y);
        var bounds = System.Windows.Forms.Screen.FromPoint(mouse).WorkingArea;
        var width = rect.Right - rect.Left;
        var height = rect.Bottom - rect.Top;
        var x = Math.Clamp(mouse.X - width / 2, bounds.Left, Math.Max(bounds.Left, bounds.Right - width));
        var y = Math.Clamp(mouse.Y - height / 2, bounds.Top, Math.Max(bounds.Top, bounds.Bottom - height));
        Native.MoveWindow(handle, x, y);
    }

    private void UpdatePointer(object? sender, EventArgs args)
    {
        var screen = System.Windows.Forms.Cursor.Position;
        var mouse = PointFromScreen(new Point(screen.X, screen.Y));
        var moved = mouse - PointFromScreen(initialPointer);
        var previous = (selection.ShowsMcp, selection.Item);
        pointerArmed |= moved.Length >= 12;
        selection.Move(mouse.X - Center, mouse.Y - Center, pointerArmed);
        var changed = previous != (selection.ShowsMcp, selection.Item);
        if (changed) hoverStarted = System.Diagnostics.Stopwatch.GetElapsedTime(0);
        if (changed || (Selected is not null && HoverAge < .35)) drawing.Redraw();
    }

    private double HoverAge => (System.Diagnostics.Stopwatch.GetElapsedTime(0) - hoverStarted).TotalSeconds;

    private void Paint(SKCanvas canvas, float width, float height)
    {
        var center = new SKPoint((float)Center, (float)Center);
        using var paint = new SKPaint { IsAntialias = true };
        if (selection.LockedToMcp)
        {
            // The transparent seams must still receive clicks in a locked sector.
            paint.Color = new SKColor(0, 0, 0, 1);
            canvas.DrawCircle(center, OuterMax, paint);
        }
        var edge = new SKColor(105, 105, 112, 190);
        var low = new SKColor(40, 39, 43, 245);
        var active = new SKColor(36, 75, 198);
        var text = new SKColor(244, 244, 249);
        for (var index = 0; index < 2; index++)
        {
            var isMcp = index == 1;
            var start = (isMcp ? 0 : 180) + CategoryGap;
            Arc(InnerMin, InnerMax, start, 180 - 2 * CategoryGap, selection.ShowsMcp == isMcp ? active : low);
            SkiaLabel.Draw(canvas, isMcp ? "MCP" : "Skill", center.X, center.Y + (isMcp ? 61 : -61), 14, text);
        }
        var options = Options;
        var span = options.Length > 0 ? 360f / options.Length : 360;
        for (var index = 0; index < options.Length; index++)
        {
            var degrees = index * span;
            var radians = degrees * Math.PI / 180;
            canvas.Save();
            if (selection.Item == index && SystemParameters.ClientAreaAnimation)
            {
                var age = Math.Min(HoverAge, .35);
                var lift = age >= .35 ? 6 : 6 * (1 - Math.Exp(-age * 17) * Math.Cos(age * 23));
                canvas.Translate((float)(lift * Math.Cos(radians)), (float)(lift * Math.Sin(radians)));
            }
            Arc(OuterMin, OuterMax, degrees - span / 2 + ItemGap, span - 2 * ItemGap, selection.Item == index ? active : low);
            var x = center.X + (float)Math.Cos(radians) * 116;
            var y = center.Y + (float)Math.Sin(radians) * 116;
            SkiaLabel.Draw(canvas, options[index].Label, x, y, 11, text, maximum: Math.Clamp(span * .9f, 20, 88));
            canvas.Restore();
        }
        if (Selected is { } selected)
        {
            paint.Color = low;
            canvas.DrawRoundRect(36, 362, 348, 48, 12, 12, paint);
            SkiaLabel.Draw(canvas, selected.Label, center.X, 378, 13, text, maximum: 318);
            SkiaLabel.Draw(canvas, selected.Summary, center.X, 394, 11, text.WithAlpha(189), maximum: 318);
        }
        else if (options.Length == 0)
            SkiaLabel.Draw(canvas, L10n.T("库中没有匹配条目。"), center.X, center.Y, 11, text, maximum: 90);

        void Arc(double inner, double outer, float start, float sweep, SKColor color)
        {
            SKRect Bounds(double radius) => new(center.X - (float)radius, center.Y - (float)radius,
                center.X + (float)radius, center.Y + (float)radius);
            using var wedge = new SKPath();
            wedge.ArcTo(Bounds(outer), start, sweep, true);
            wedge.ArcTo(Bounds(inner), start + sweep, -sweep, false);
            wedge.Close();
            paint.Style = SKPaintStyle.Fill;
            paint.Color = color;
            canvas.DrawPath(wedge, paint);
            paint.Style = SKPaintStyle.Stroke;
            paint.StrokeWidth = 1;
            paint.Color = edge;
            canvas.DrawPath(wedge, paint);
            paint.Style = SKPaintStyle.Fill;
        }
    }
}

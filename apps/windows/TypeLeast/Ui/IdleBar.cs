using System;
using System.Diagnostics;
using SkiaSharp;
using System.Windows.Controls;
using System.Windows;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using TypeLeast.Core;

namespace TypeLeast.Ui;

/// <summary>A resting voice capsule that expands to show the current shortcut.</summary>
internal sealed class IdleBar : Window
{
    private readonly IdleVoiceView voice;

    public IdleBar(AppHost host)
    {
        WindowStyle = WindowStyle.None;
        AllowsTransparency = true;
        Background = Brushes.Transparent;
        Topmost = true;
        ShowInTaskbar = false;
        ShowActivated = false;
        Focusable = false;
        ResizeMode = ResizeMode.NoResize;
        SizeToContent = SizeToContent.Manual;
        Width = IdleVoiceView.CanvasWidth;
        Height = IdleVoiceView.CanvasHeight;
        UseLayoutRounding = true;
        voice = new IdleVoiceView(host.Toggle, () => L10n.T("开始听写") + "  " + host.HotkeyLabel);
        Content = voice;
        SourceInitialized += (_, _) => Native.MakeNoActivate(new WindowInteropHelper(this).Handle);
        IsVisibleChanged += (_, _) => { if (IsVisible) Place(); else voice.Reset(); };
        DpiChanged += (_, _) => Dispatcher.InvokeAsync(Place);
        Closed += (_, _) => voice.Dispose();
    }

    private void Place()
    {
        var handle = new WindowInteropHelper(this).Handle;
        if (handle == IntPtr.Zero || !Native.GetWindowRect(handle, out var rect)) return;
        var screen = System.Windows.Forms.Screen.FromPoint(System.Windows.Forms.Cursor.Position);
        var area = screen.WorkingArea;
        Native.MoveWindow(handle, area.Left + (area.Width - (rect.Right - rect.Left)) / 2,
            area.Bottom - (rect.Bottom - rect.Top));
    }
}

internal sealed class IdleVoiceView : Decorator, IDisposable
{
    public const double CanvasWidth = 356;
    public const double CanvasHeight = 58;
    private const double BottomMargin = 12;

    private readonly Action onClick;
    private readonly Func<string> hint;
    private readonly Stopwatch clock = new();
    private bool hovering, animating;
    private double expansion;
    private readonly SkiaSurface drawing;
    private static readonly float[] BarHeights = [6, 11, 16, 11, 6];

    public IdleVoiceView(Action onClick, Func<string> hint)
    {
        this.onClick = onClick;
        this.hint = hint;
        Focusable = false;
        SnapsToDevicePixels = true;
        Cursor = Cursors.Hand;
        ToolTip = L10n.T("开始听写");
        drawing = new SkiaSurface(Paint) { IsHitTestVisible = false };
        Child = drawing;
        Unloaded += (_, _) => StopAnimation();
    }

    public void Reset()
    {
        StopAnimation();
        hovering = false;
        expansion = 0;
        drawing.Redraw();
    }

    private Rect CapsuleRect(double surfaceW = CanvasWidth, double surfaceH = CanvasHeight)
    {
        var expandedWidth = Math.Clamp(SkiaLabel.Measure(hint(), 12) + 62, 176, 330);
        var cw = 56 + (expandedWidth - 56) * expansion;
        var ch = 16 + 18 * expansion;
        return new Rect((surfaceW - cw) / 2.0, surfaceH - BottomMargin - ch, cw, ch);
    }

    protected override Size MeasureOverride(Size available)
    {
        var size = new Size(CanvasWidth, CanvasHeight);
        base.MeasureOverride(size);
        return size;
    }

    private void Paint(SKCanvas canvas, float surfaceW, float surfaceH)
    {
        if (surfaceW < 2 || surfaceH < 2) return;
        var rect = CapsuleRect(surfaceW, surfaceH);
        var width = (float)rect.Width;
        var height = (float)rect.Height;
        canvas.Save();
        canvas.Translate((float)rect.X, (float)rect.Y);
        var mid = height / 2;
        var shade = (byte)Math.Round(128 * (1 - expansion));
        using var paint = new SKPaint
        {
            Color = new SKColor(shade, shade, shade, (byte)(128 + 127 * expansion)),
            IsAntialias = true
        };
        var bounds = new SKRect(.5f, .5f, width - .5f, height - .5f);
        canvas.DrawRoundRect(bounds, mid, mid, paint);
        paint.Style = SKPaintStyle.Stroke;
        paint.Color = new SKColor(247, 247, 247, 84);
        canvas.DrawRoundRect(bounds, mid, mid, paint);
        paint.Style = SKPaintStyle.Fill;
        var x = width / 2 + (float)((28 - width / 2) * expansion);
        for (var i = 0; i < BarHeights.Length; i++)
        {
            var delay = i * .06;
            var progress = (float)Math.Clamp((expansion - delay) / (1 - delay), 0, 1);
            var bar = 3.2f + (BarHeights[i] - 3.2f) * progress;
            paint.Color = new SKColor(247, 247, 247, (byte)(152 + expansion * 90));
            canvas.DrawRoundRect(x + (i - 2) * 5 - 1.6f, mid - bar / 2, 3.2f, bar, 1.6f, 1.6f, paint);
        }
        var opacity = (float)Math.Clamp((expansion - .35) / .65, 0, 1);
        var labelX = 48 + (1 - opacity) * 5;
        if (opacity > 0 && width > labelX + 10)
            SkiaLabel.Draw(canvas, hint(), labelX, mid, 12, new SKColor(247, 247, 247, (byte)(opacity * 255)),
                maximum: width - labelX - 10, align: SKTextAlign.Left);
        canvas.Restore();
    }

    protected override HitTestResult? HitTestCore(PointHitTestParameters parameters)
    {
        var point = parameters.HitPoint;
        var rect = CapsuleRect(ActualWidth > 0 ? ActualWidth : CanvasWidth, ActualHeight > 0 ? ActualHeight : CanvasHeight);
        var radius = rect.Height / 2;
        if (radius <= 0 || !rect.Contains(point)) return null;
        var centerX = Math.Clamp(point.X, rect.Left + radius, Math.Max(rect.Left + radius, rect.Right - radius));
        var dx = point.X - centerX;
        var dy = point.Y - (rect.Top + radius);
        return dx * dx + dy * dy <= radius * radius ? new PointHitTestResult(this, point) : null;
    }

    public void Dispose() { StopAnimation(); drawing.Dispose(); }

    private void SetHover(bool value)
    {
        hovering = value;
        if (!SystemParameters.ClientAreaAnimation)
        {
            expansion = value ? 1 : 0;
            StopAnimation();
            drawing.Redraw();
            return;
        }
        if (animating) return;
        animating = true;
        clock.Restart();
        CompositionTarget.Rendering += OnFrame;
    }

    private void OnFrame(object? sender, EventArgs e)
    {
        var dt = Math.Min(0.1, clock.Elapsed.TotalSeconds);
        clock.Restart();
        var target = hovering ? 1.0 : 0.0;
        expansion += (target - expansion) * (1 - Math.Exp(-dt / 0.065));
        if (Math.Abs(target - expansion) < 0.002)
        {
            expansion = target;
            StopAnimation();
        }
        drawing.Redraw();
    }

    private void StopAnimation()
    {
        if (!animating) return;
        CompositionTarget.Rendering -= OnFrame;
        animating = false;
        clock.Stop();
    }

    protected override void OnMouseEnter(MouseEventArgs e) { base.OnMouseEnter(e); SetHover(true); }
    protected override void OnMouseLeave(MouseEventArgs e) { base.OnMouseLeave(e); SetHover(false); }
    protected override void OnMouseLeftButtonUp(MouseButtonEventArgs e) { onClick(); e.Handled = true; }
}

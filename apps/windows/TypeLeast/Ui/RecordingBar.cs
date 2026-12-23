using TypeLeast.Core;
using System;
using System.Threading;
using System.Threading.Tasks;
using SkiaSharp;
using System.Windows;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Threading;

namespace TypeLeast.Ui;

/// <summary>
/// The floating capsule at the bottom of the screen, drawn like the Mac pill: a small
/// dark capsule with × (cancel), a live waveform and a white finish disc while
/// listening; three breathing dots while the service works; the result for a moment.
/// Until the microphone delivers its first audio the waveform stays dim,
/// so the user can see when speech is really being captured.
/// It never takes focus from the app being dictated into. Everything is drawn in code
/// so the glyphs sit exactly in their circles at any DPI.
/// </summary>
internal sealed class RecordingBar : Window
{
    private readonly PillView pill;
    // Animation runs on every rendered frame (usually 60 per second) while the bar is live.
    private readonly System.Diagnostics.Stopwatch frameClock = new();
    private bool animating;
    private readonly DispatcherTimer hideTimer = new() { Interval = TimeSpan.FromMilliseconds(1800) };
    private AudioRecorder? recorder;
    private DateTime startedAt;
    private System.Windows.Forms.Screen? targetScreen;
    private double screenCheckTime;

    public RecordingBar(AppHost host)
    {
        WindowStyle = WindowStyle.None;
        AllowsTransparency = true;
        Background = Brushes.Transparent;
        Topmost = true;
        ShowInTaskbar = false;
        ShowActivated = false;
        ResizeMode = ResizeMode.NoResize;
        SizeToContent = SizeToContent.Manual;
        Width = PillView.CanvasWidth;
        Height = PillView.CanvasHeight;
        Focusable = false;
        UseLayoutRounding = true;

        pill = new PillView(host.Cancel, host.Toggle, fixedCanvas: true);
        Content = pill;

        hideTimer.Tick += (_, _) => { hideTimer.Stop(); StopAnimation(); Hide(); };
        SourceInitialized += (_, _) => TypeLeast.Native.MakeNoActivate(new WindowInteropHelper(this).Handle);
        DpiChanged += (_, _) => Dispatcher.InvokeAsync(() => Place());
        Closed += (_, _) => { StopAnimation(); pill.Dispose(); };
    }

    /// <summary>Use physical pixels so mixed-DPI displays keep the capsule centred.</summary>
    private void Place(bool followMouse = false)
    {
        if (followMouse || targetScreen is null)
            targetScreen = System.Windows.Forms.Screen.FromPoint(System.Windows.Forms.Cursor.Position);
        var handle = new WindowInteropHelper(this).Handle;
        if (handle == IntPtr.Zero || !Native.GetWindowRect(handle, out var rect)) return;
        var area = targetScreen.WorkingArea;
        var scale = VisualTreeHelper.GetDpi(this).DpiScaleY;
        Native.MoveWindow(handle, area.Left + (area.Width - (rect.Right - rect.Left)) / 2,
            area.Bottom - (rect.Bottom - rect.Top) - (int)Math.Round(12 * scale));
    }

    /// <summary>Hide at once (a toast takes its place).</summary>
    public void Dismiss() { hideTimer.Stop(); StopAnimation(); Hide(); }

    private void ShowBar()
    {
        hideTimer.Stop();
        if (!IsVisible)
        {
            Show();
            if (SystemParameters.ClientAreaAnimation)
                BeginAnimation(OpacityProperty, new DoubleAnimation(0, 1, TimeSpan.FromMilliseconds(180)));
        }
        Place(followMouse: true);
    }

    /// <param name="prefix">A short tag beside the waveform, e.g. "→EN " for 翻译模式.</param>
    public void ShowRecording(AudioRecorder rec, string prefix = "")
    {
        var alreadyRecording = ReferenceEquals(recorder, rec) && IsVisible;
        recorder = rec;
        if (!alreadyRecording) startedAt = DateTime.UtcNow;
        pill.SetRecording(prefix.Trim(), starting: !alreadyRecording);
        StartAnimation();
        ShowBar();
    }

    public void ShowThinking(string? text = null)
    {
        recorder = null;
        pill.SetThinking(text);
        StartAnimation();
        ShowBar();
    }

    public async Task BeginPasteFinale(CancellationToken cancellation)
    {
        recorder = null;
        pill.SetPasting();
        StartAnimation();
        ShowBar();
        if (SystemParameters.ClientAreaAnimation)
            await Task.Delay(230, cancellation);
    }

    public void ShowEffort(string label)
    {
        recorder = null;
        pill.SetEffort(label);
        StartAnimation();
        ShowBar();
        hideTimer.Interval = TimeSpan.FromSeconds(1.5);
        hideTimer.Start();
    }

    public void ShowResult(string text, bool warning)
    {
        recorder = null;
        pill.SetResult(text, warning);
        StartAnimation();
        ShowBar();
        hideTimer.Interval = TimeSpan.FromMilliseconds(warning ? 3500 : 1600);
        hideTimer.Start();
    }

    private void StartAnimation()
    {
        if (animating) return;
        animating = true;
        frameClock.Restart();
        CompositionTarget.Rendering += OnFrame;
    }

    private void StopAnimation()
    {
        if (!animating) return;
        animating = false;
        CompositionTarget.Rendering -= OnFrame;
    }

    private void OnFrame(object? sender, EventArgs e)
    {
        // Seconds since the last frame, capped so a stall does not jump the animation.
        var dt = Math.Min(0.1, frameClock.Elapsed.TotalSeconds);
        frameClock.Restart();
        if (dt <= 0) return;
        screenCheckTime += dt;
        if (screenCheckTime >= 0.1)
        {
            screenCheckTime = 0;
            var screen = System.Windows.Forms.Screen.FromPoint(System.Windows.Forms.Cursor.Position);
            if (screen.DeviceName != targetScreen?.DeviceName) Place(followMouse: true);
        }
        if (recorder is { } r)
        {
            var left = AudioRecorder.MaxSeconds - (DateTime.UtcNow - startedAt).TotalSeconds;
            pill.Advance(r.Voice, left <= 15 ? Math.Max(0, (int)Math.Ceiling(left)) : null, dt);
        }
        else
        {
            pill.Advance(VoiceLevel.Quiet, null, dt);
            if (pill.IsStaticSettled) StopAnimation();
        }
    }
}

/// <summary>Shared dark surface for the idle and live voice bars.</summary>
internal static class VoiceBarPalette
{
    public static readonly Brush Surface = Brushes.Black;
    public static readonly Pen Edge = new(new SolidColorBrush(Color.FromArgb(82, 255, 255, 255)), 1);
    public static readonly Brush StartingSurface = new SolidColorBrush(Color.FromArgb(128, 0, 0, 0));
    public static readonly Brush Foreground = new SolidColorBrush(Color.FromRgb(247, 247, 247));
    public static readonly Brush FinishSurface = Brushes.White;
    public static readonly Brush FinishHover = Brushes.White;
}

/// <summary>The voice capsule's state and drawing. Mouse hit regions follow the painted buttons.</summary>
internal sealed class PillView : System.Windows.Controls.Decorator, IDisposable
{
    private enum Look { Opening, Recording, Morphing, Thinking, Pasting, Effort, Result }

    public const double CanvasWidth = 368;
    public const double CanvasHeight = 76;

    private const float SmallHeight = 34, WorkingHeight = 52, ButtonSize = 24;
    private static readonly SKColor Surface = new(12, 11, 11);
    private static readonly SKColor White = new(247, 247, 247);
    private static readonly SKColor Warm = new(255, 127, 73);
    private static readonly string[] Stages = ["Musing", "Mulling", "Reflect"];
    private readonly Action onCancel;
    private readonly Action onStop;
    private readonly bool fixedCanvas;
    private readonly VoiceWaveform waveform = new();
    private readonly SkiaSurface drawing;
    private Look look = Look.Recording;
    private string badge = "";
    private string text = "";
    private int? countdown;
    private bool warning;
    private bool resizing;
    private float width;
    private float height;
    private double phase;
    private Rect cancelRect = Rect.Empty;
    private Rect stopRect = Rect.Empty;
    private Point pointer = new(-1, -1);

    public bool IsStaticSettled => look is Look.Result or Look.Effort && !resizing;

    public PillView(Action onCancel, Action onStop, bool allowAcceleration = true, bool fixedCanvas = false)
    {
        this.onCancel = onCancel;
        this.onStop = onStop;
        this.fixedCanvas = fixedCanvas;
        Focusable = false;
        drawing = new SkiaSurface(Paint, allowAcceleration) { IsHitTestVisible = false };
        Child = drawing;
    }

    public void SetRecording(string tag, bool starting = false)
    {
        badge = tag;
        if (starting)
        {
            waveform.Reset();
            phase = 0;
            countdown = null;
            Change(Look.Opening);
        }
        else if (look != Look.Opening) Change(Look.Recording);
        Redraw();
    }

    public void SetThinking(string? label, bool startingMicrophone = false)
    {
        text = label ?? "";
        if (startingMicrophone) Change(Look.Opening);
        else if (look is Look.Recording or Look.Opening)
            Change(SystemParameters.ClientAreaAnimation ? Look.Morphing : Look.Thinking);
        else if (look is not (Look.Morphing or Look.Thinking)) Change(Look.Thinking);
        Redraw();
    }

    public void SetPasting() => Change(Look.Pasting);
    public void SetEffort(string label) { text = label; Change(Look.Effort); }
    public void SetResult(string message, bool isWarning)
    {
        warning = isWarning;
        text = string.Join(' ', message.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries));
        if (text.Length > 65) text = text[..65] + "…";
        Change(Look.Result);
    }

    private void Change(Look target)
    {
        if (look != target)
        {
            look = target;
            phase = 0;
            cancelRect = stopRect = Rect.Empty;
        }
        Resize(1, snap: width <= 0 || !SystemParameters.ClientAreaAnimation);
        Redraw();
    }

    public void Advance(VoiceLevel voice, int? secondsLeft, double dt)
    {
        var animate = SystemParameters.ClientAreaAnimation;
        if (animate) phase += dt;
        if (look == Look.Opening && voice.HasAudio) Change(Look.Recording);
        if (look == Look.Morphing && phase >= .21) Change(Look.Thinking);
        if (look == Look.Recording) waveform.Advance(voice, dt, !animate);
        countdown = secondsLeft;
        Resize(dt, snap: !animate);
        Redraw();
    }

    // The media renderer supplies synthetic audio to the exact same drawing.
    public void Advance(double loudness, int? secondsLeft, bool audio, double dt) =>
        Advance(new VoiceLevel(loudness, loudness, VoiceResponse.Height(loudness), audio), secondsLeft, dt);

    private void Resize(double dt, bool snap)
    {
        var targetWidth = look switch
        {
            Look.Opening or Look.Recording => 128 + (countdown is null ? 0 : 38) + (badge.Length == 0 ? 0 : Math.Min(116, badge.Length * 9 + 18)),
            Look.Thinking or Look.Morphing => text.Length == 0 ? 214 : Math.Clamp(text.Length * 11 + 116, 214, 300),
            Look.Pasting => 90,
            Look.Effort => 144,
            _ => Math.Clamp(text.Length * 9 + 20, 118, 344),
        };
        var targetHeight = look is Look.Thinking or Look.Morphing ? WorkingHeight : SmallHeight;
        var progress = snap ? 1 : 1 - Math.Exp(-Math.Min(dt, .05) / .047);
        var nextWidth = width <= 0 ? targetWidth : width + (targetWidth - width) * (float)progress;
        var nextHeight = height <= 0 ? targetHeight : height + (targetHeight - height) * (float)progress;
        if (Math.Abs(targetWidth - nextWidth) <= .15f) nextWidth = targetWidth;
        if (Math.Abs(targetHeight - nextHeight) <= .15f) nextHeight = targetHeight;
        resizing = Math.Abs(targetWidth - nextWidth) > .15f || Math.Abs(targetHeight - nextHeight) > .15f;
        if (Math.Abs(nextWidth - width) > .05f || Math.Abs(nextHeight - height) > .05f)
        {
            width = nextWidth;
            height = nextHeight;
            if (!fixedCanvas) InvalidateMeasure();
        }
    }

    protected override Size MeasureOverride(Size available)
    {
        var size = fixedCanvas
            ? new Size(CanvasWidth, CanvasHeight)
            : new Size(Math.Ceiling(width > 0 ? width : 128), Math.Ceiling(height > 0 ? height : SmallHeight));
        base.MeasureOverride(size);
        return size;
    }

    private void Redraw() => drawing.Redraw();

    private void Paint(SKCanvas canvas, float surfaceW, float surfaceH)
    {
        if (surfaceW < 2 || surfaceH < 2) return;
        var w = fixedCanvas ? Math.Clamp(width > 0 ? width : 128f, 2f, surfaceW - 2f) : surfaceW;
        var h = fixedCanvas ? Math.Clamp(height > 0 ? height : SmallHeight, 2f, surfaceH - 2f) : surfaceH;
        var ox = fixedCanvas ? (surfaceW - w) / 2f : 0f;
        var oy = fixedCanvas ? (surfaceH - h) / 2f : 0f;
        canvas.Save();
        canvas.Translate(ox, oy);
        using var paint = new SKPaint { Color = Surface, IsAntialias = true };
        var capsule = new SKRect(.5f, .5f, w - .5f, h - .5f);
        canvas.DrawRoundRect(capsule, h / 2, h / 2, paint);
        paint.Color = White.WithAlpha(70);
        paint.Style = SKPaintStyle.Stroke;
        paint.StrokeWidth = 1;
        canvas.DrawRoundRect(capsule, h / 2, h / 2, paint);
        paint.Style = SKPaintStyle.Fill;
        canvas.Save();
        using var outline = new SKRoundRect(capsule, h / 2, h / 2);
        canvas.ClipRoundRect(outline, antialias: true);
        if (look is Look.Recording or Look.Opening)
            PaintCapture(canvas, paint, w, h, ox, oy);
        else if (look is Look.Morphing or Look.Thinking)
            PaintThinking(canvas, paint, w, h, ox, oy);
        else if (look == Look.Pasting)
            PaintPaste(canvas, paint, w, h);
        else
            SkiaLabel.Draw(canvas, text, w / 2, h / 2, look == Look.Effort ? 16 : 12,
                warning && look == Look.Result ? Warm : White, serif: look == Look.Effort, maximum: w - 20);
        canvas.Restore();
        canvas.Restore();
    }

    private void PaintCapture(SKCanvas canvas, SKPaint paint, float w, float h, float ox, float oy)
    {
        var middle = h / 2;
        var left = 16f;
        var right = w - 16;
        cancelRect = new Rect(ox + left - ButtonSize / 2, oy + middle - ButtonSize / 2, ButtonSize, ButtonSize);
        stopRect = new Rect(ox + right - ButtonSize / 2, oy + middle - ButtonSize / 2, ButtonSize, ButtonSize);
        paint.Color = cancelRect.Contains(pointer) ? new SKColor(94, 94, 94) : new SKColor(49, 48, 48);
        canvas.DrawCircle(left, middle, ButtonSize / 2, paint);
        paint.Color = White;
        canvas.DrawCircle(right, middle, ButtonSize / 2, paint);
        paint.StrokeWidth = 1.7f;
        paint.StrokeCap = SKStrokeCap.Round;
        canvas.DrawLine(left - 3.5f, middle - 3.5f, left + 3.5f, middle + 3.5f, paint);
        canvas.DrawLine(left - 3.5f, middle + 3.5f, left + 3.5f, middle - 3.5f, paint);
        paint.Color = Surface;
        canvas.DrawLine(right - 4.5f, middle, right - 1.1f, middle + 3.3f, paint);
        canvas.DrawLine(right - 1.1f, middle + 3.3f, right + 5, middle - 3.5f, paint);

        if (look == Look.Opening)
        {
            var x = 38 + (float)(phase % 1.1 / 1.1) * Math.Max(0, w - 76);
            using var shimmer = SKShader.CreateLinearGradient(new SKPoint(x - 16, 0), new SKPoint(x + 16, 0),
                [White.WithAlpha(15), White.WithAlpha(190), White.WithAlpha(15)], [0, .5f, 1], SKShaderTileMode.Clamp);
            paint.Shader = shimmer;
            canvas.DrawRoundRect(40, middle - 2, Math.Max(1, w - 80), 4, 2, 2, paint);
            paint.Shader = null;
            return;
        }

        paint.Color = White;
        var badgeShift = badge.Length == 0 ? 0f : Math.Min(36f, badge.Length * 3.5f + 12f);
        var center = w / 2 - (countdown is null ? 0 : 16) - badgeShift;
        for (var i = 0; i < VoiceWaveform.Count; i++)
        {
            var bar = (float)Math.Clamp(waveform.Height(i), 2, 25);
            var x = center + (i - (VoiceWaveform.Count - 1) / 2f) * 4;
            paint.Color = White.WithAlpha((byte)(255 * Math.Clamp(waveform.Opacity(i), 0, 1)));
            canvas.DrawRoundRect(x - 1, middle - bar / 2, 2, bar, 1, 1, paint);
        }
        if (badge.Length > 0)
        {
            var waveRight = center + (VoiceWaveform.Count - 1) * 2f + 8f;
            var badgeRight = right - ButtonSize / 2 - (countdown is null ? 6f : 34f);
            var badgeMax = Math.Max(40f, badgeRight - waveRight);
            SkiaLabel.Draw(canvas, badge, waveRight + badgeMax / 2f, middle, 9.5f, White, maximum: badgeMax);
        }
        if (countdown is int seconds)
            SkiaLabel.Draw(canvas, seconds.ToString(System.Globalization.CultureInfo.InvariantCulture), right - 27, middle, 11, Warm);
    }

    private void PaintThinking(SKCanvas canvas, SKPaint paint, float w, float h, float ox, float oy)
    {
        var middle = h / 2;
        cancelRect = new Rect(ox + 4, oy + middle - ButtonSize / 2, ButtonSize, ButtonSize);
        paint.Color = cancelRect.Contains(pointer) ? new SKColor(84, 84, 84) : new SKColor(46, 46, 46);
        canvas.DrawCircle(16, middle, ButtonSize / 2, paint);
        paint.Color = White;
        paint.StrokeWidth = 1.7f;
        canvas.DrawLine(12, middle - 4, 20, middle + 4, paint);
        canvas.DrawLine(12, middle + 4, 20, middle - 4, paint);
        var dotsX = Math.Min(72, w * .38f);
        var elapsed = SystemParameters.ClientAreaAnimation ? phase : 0;
        for (var row = 0; row < 2; row++)
        for (var dot = 0; dot < 10; dot++)
        {
            var signal = Math.Sin(dot * .61 - elapsed * 5 + row * .95);
            var radius = (float)(1.05 + (signal + 1) * .20);
            paint.Color = White.WithAlpha((byte)(105 + (signal + 1) * 67));
            canvas.DrawCircle(dotsX - 25 + dot * 5, middle + (row - .5f) * 8 + (float)signal * 2, radius, paint);
        }
        if (w < 165) return;
        var labelX = (dotsX + 30 + w) / 2;
        var labelMax = Math.Max(104f, w - (dotsX + 38));
        if (text.Length > 0)
        {
            var isRetry = text.Contains("重连") || text.Contains("Reconnect", StringComparison.OrdinalIgnoreCase) || text.Contains("Offline", StringComparison.OrdinalIgnoreCase);
            SkiaLabel.Draw(canvas, text, labelX, middle, 12.5f, isRetry ? Warm : White, maximum: labelMax);
        }
        else
        {
            var stage = Stages[(int)(elapsed / 1.35) % Stages.Length];
            var subtitle = (int)(elapsed / 1.35) % 2 == 0 ? "Refining" : "Polishing";
            SkiaLabel.Draw(canvas, stage, labelX, middle - 8, 13, White, maximum: 104);
            SkiaLabel.Draw(canvas, subtitle, labelX, middle + 9, 15, White.WithAlpha(193), serif: true, maximum: 104);
        }
    }

    private void PaintPaste(SKCanvas canvas, SKPaint paint, float w, float h)
    {
        var elapsed = SystemParameters.ClientAreaAnimation ? Math.Clamp(phase / .23, 0, 1) : 1;
        paint.Color = White.WithAlpha((byte)(220 * (1 - elapsed)));
        for (var index = 0; index < 20; index++)
        {
            var x = w / 2 + (index % 10 - 4.5f) * 6 * (float)(1 - elapsed);
            var y = h / 2 + (index < 10 ? -1 : 1) * (float)(6 * (1 - elapsed));
            canvas.DrawCircle(x, y, 1.45f, paint);
        }
        paint.Color = White.WithAlpha((byte)(255 * elapsed));
        paint.StrokeWidth = 1.8f;
        paint.StrokeCap = SKStrokeCap.Round;
        canvas.DrawLine(w / 2 - 5, h / 2, w / 2 - 1, h / 2 + 4, paint);
        canvas.DrawLine(w / 2 - 1, h / 2 + 4, w / 2 + 6, h / 2 - 4, paint);
    }

    protected override HitTestResult? HitTestCore(PointHitTestParameters parameters)
    {
        var point = parameters.HitPoint;
        return cancelRect.Contains(point) || stopRect.Contains(point) ? new PointHitTestResult(this, point) : null;
    }

    protected override void OnMouseMove(MouseEventArgs e) { pointer = e.GetPosition(this); Cursor = Cursors.Hand; Redraw(); }
    protected override void OnMouseLeave(MouseEventArgs e) { pointer = new Point(-1, -1); Redraw(); }
    protected override void OnMouseLeftButtonUp(MouseButtonEventArgs e)
    {
        var point = e.GetPosition(this);
        if (cancelRect.Contains(point)) onCancel();
        else if (stopRect.Contains(point)) onStop();
        else return;
        e.Handled = true;
    }

    public void Dispose() => drawing.Dispose();
}

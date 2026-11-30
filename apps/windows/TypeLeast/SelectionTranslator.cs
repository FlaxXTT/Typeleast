using System;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Threading;
using TypeLeast.Core;
using TypeLeast.Ui;

namespace TypeLeast;

/// <summary>
/// 选中即翻译: select text with the mouse in any app and a small 「翻译」 button appears next to it;
/// a click shows the translation in a bubble. The selection is read on this computer (UI Automation)
/// and sent to the model only after the click. Nothing is inserted or recorded. A low-level mouse
/// hook sees only button presses and where they happen. Both windows never take focus, so the app
/// being read keeps its focus and its selection.
/// </summary>
internal sealed class SelectionTranslator : IDisposable
{
    private static readonly TimeSpan ButtonTime = TimeSpan.FromSeconds(6);
    /// <summary>Longest selection translated at once, in characters.</summary>
    public const int Limit = 5000;

    private readonly Dispatcher dispatcher;
    private readonly Native.LowLevelKeyboardProc proc;
    private IntPtr handle;
    private readonly SelectionPopup popup = new();
    private readonly DispatcherTimer buttonTimer = new() { Interval = ButtonTime };
    private Native.MSLLHOOKSTRUCT downAt;
    private uint lastUpTime;
    private Native.MSLLHOOKSTRUCT lastUpAt;
    private int generation;

    public Func<bool> Enabled { get; set; } = () => true;
    public Func<string> PreferredTarget { get; set; } = () => "en";
    /// <summary>Translate (text, target); null on failure. Runs off the UI thread.</summary>
    public Func<string, string, System.Threading.CancellationToken, Task<string?>>? Translate { get; set; }
    private System.Threading.CancellationTokenSource? request;

    public SelectionTranslator(Dispatcher dispatcher)
    {
        this.dispatcher = dispatcher;
        proc = Callback; // keep the delegate alive for as long as the hook is installed
        buttonTimer.Tick += (_, _) => { buttonTimer.Stop(); if (popup.ShowsButton) Hide(); };
        popup.CloseRequested += Hide;
    }

    public bool Install()
    {
        if (handle != IntPtr.Zero) return true;
        using var module = Process.GetCurrentProcess().MainModule;
        handle = Native.SetWindowsHookExW(Native.WH_MOUSE_LL, proc, Native.GetModuleHandleW(module?.ModuleName), 0);
        if (handle == IntPtr.Zero) Log.Write("mousehook.fail", "error " + Marshal.GetLastWin32Error());
        return handle != IntPtr.Zero;
    }

    public void Dispose()
    {
        if (handle != IntPtr.Zero) Native.UnhookWindowsHookEx(handle);
        handle = IntPtr.Zero;
        Hide();
        popup.Close();
    }

    private IntPtr Callback(int nCode, IntPtr wParam, IntPtr lParam)
    {
        if (nCode >= 0)
        {
            var message = wParam.ToInt32();
            if (message is Native.WM_LBUTTONDOWN or Native.WM_LBUTTONUP)
            {
                var info = Marshal.PtrToStructure<Native.MSLLHOOKSTRUCT>(lParam);
                // The work is posted: a hook must return quickly.
                if (message == Native.WM_LBUTTONDOWN) { downAt = info; dispatcher.InvokeAsync(() => { if (!popup.Contains(info.X, info.Y)) Hide(); }); }
                else
                {
                    var dragged = Math.Abs(info.X - downAt.X) > 6 || Math.Abs(info.Y - downAt.Y) > 6;
                    var doubleClick = info.time - lastUpTime <= Native.GetDoubleClickTime()
                        && Math.Abs(info.X - lastUpAt.X) <= 4 && Math.Abs(info.Y - lastUpAt.Y) <= 4;
                    lastUpTime = info.time; lastUpAt = info;
                    if ((dragged || doubleClick) && !popup.Contains(info.X, info.Y)) dispatcher.InvokeAsync(() => _ = Selected(info.X, info.Y));
                }
            }
        }
        return Native.CallNextHookEx(handle, nCode, wParam, lParam);
    }

    public void Hide()
    {
        generation++;
        request?.Cancel();
        buttonTimer.Stop();
        popup.HideAll();
    }

    private async Task Selected(int x, int y)
    {
        var window = Native.GetForegroundWindow();
        if (!Enabled() || window == IntPtr.Zero || Shell.ProcessName(window).Equals("TypeLeast", StringComparison.OrdinalIgnoreCase)) return;
        var token = ++generation;
        // Give the app a moment to update its selection.
        await Task.Delay(150);
        var text = await Task.Run(() => FieldContextReader.Selection(window));
        if (token != generation || text is null || window != Native.GetForegroundWindow()) return;
        popup.ShowButton(x, y, async () =>
        {
            if (!Enabled() || window != Native.GetForegroundWindow()) { Hide(); return; }
            var current = await Task.Run(() => FieldContextReader.Selection(window));
            if (token != generation || current != text || window != Native.GetForegroundWindow()) return;
            await Run(text, token, SelectionLanguage.Target(text, PreferredTarget()));
        });
        buttonTimer.Stop(); buttonTimer.Start();
    }

    public void ShowFromShortcut(string text, string target)
    {
        Hide();
        var pointer = System.Windows.Forms.Cursor.Position;
        popup.SetAnchor(pointer.X, pointer.Y);
        _ = Run(text, generation, target);
    }

    private async Task Run(string text, int token, string target)
    {
        if (token != generation) return;
        buttonTimer.Stop();
        popup.ShowBubble(L10n.T("正在翻译…"), loading: true);
        var source = text.Length > Limit ? text[..Limit] : text;
        string? translated = null;
        using var cancellation = new System.Threading.CancellationTokenSource();
        request = cancellation;
        try
        {
            if (Translate is { } translate) translated = await translate(source, target, cancellation.Token);
        }
        catch (Exception e) when (e is ServiceException or OperationCanceledException or System.Net.Http.HttpRequestException) { }
        finally { if (ReferenceEquals(request, cancellation)) request = null; }
        if (token != generation) return;
        if (Translate is null) popup.ShowBubble(L10n.T("请先配置可用的整理模型。"), failed: true);
        else if (string.IsNullOrWhiteSpace(translated)) popup.ShowBubble(L10n.T("翻译失败"), failed: true);
        else popup.ShowBubble(translated);
    }
}

/// <summary>The button and the bubble: one topmost window that is never activated.</summary>
internal sealed class SelectionPopup : Window
{
    private Native.MSLLHOOKSTRUCT anchor;
    public bool ShowsButton { get; private set; }
    public event Action? CloseRequested;

    public SelectionPopup()
    {
        WindowStyle = WindowStyle.None;
        AllowsTransparency = true;
        Background = Brushes.Transparent;
        Topmost = true;
        ShowInTaskbar = false;
        ShowActivated = false;
        ResizeMode = ResizeMode.NoResize;
        SizeToContent = SizeToContent.WidthAndHeight;
        Focusable = false;
        SourceInitialized += (_, _) => Native.MakeNoActivate(new WindowInteropHelper(this).Handle);
    }

    /// <summary>Whether a screen point (physical pixels) is on this window.</summary>
    public bool Contains(int x, int y)
    {
        if (!IsVisible) return false;
        var hwnd = new WindowInteropHelper(this).Handle;
        return hwnd != IntPtr.Zero && Native.GetWindowRect(hwnd, out var r) && x >= r.Left && x < r.Right && y >= r.Top && y < r.Bottom;
    }

    public void ShowButton(int x, int y, Action click)
    {
        SetAnchor(x, y);
        ShowsButton = true;
        // A small round icon, so it covers as little of the text as possible.
        var dot = new Border
        {
            Width = 14, Height = 14, CornerRadius = new CornerRadius(7),
            Background = Theme.Hex("#FFFAFC"), BorderBrush = Theme.Hex("#FFFAFC"),
            BorderThickness = new Thickness(2),
            HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center,
            IsHitTestVisible = false,
            Child = new Border { Background = Theme.Hex("#FCB3B5"), CornerRadius = new CornerRadius(5) },
        };
        var button = new Border
        {
            Width = 24, Height = 24,
            Background = Brushes.Transparent,
            Margin = new Thickness(2),
            Cursor = Cursors.Hand,
            ToolTip = L10n.T("翻译"),
            Child = dot,
        };
        button.MouseLeftButtonUp += (_, _) => click();
        Present(button);
    }

    public void SetAnchor(int x, int y) => anchor = new Native.MSLLHOOKSTRUCT { X = x, Y = y };

    public void ShowBubble(string text, bool loading = false, bool failed = false)
    {
        ShowsButton = false;
        var body = new StackPanel { Width = 340 };
        var message = Theme.Text(text, 13.5, failed ? Theme.Hex("#B45309") : null);
        message.TextWrapping = TextWrapping.Wrap;
        body.Children.Add(new ScrollViewer { Content = message, MaxHeight = 260, VerticalScrollBarVisibility = ScrollBarVisibility.Auto });
        if (!loading)
        {
            var buttons = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right, Margin = new Thickness(0, 10, 0, 0) };
            if (!failed)
            {
                var copy = Action(L10n.T("复制"));
                copy.MouseLeftButtonUp += (_, _) => { if (Paster.SetText(text)) ((TextBlock)copy.Child).Text = L10n.T("已复制"); };
                buttons.Children.Add(copy);
            }
            var close = Action(L10n.T("关闭"));
            close.MouseLeftButtonUp += (_, _) => CloseRequested?.Invoke();
            buttons.Children.Add(close);
            body.Children.Add(buttons);
        }
        Present(new Border
        {
            Background = Theme.Background,
            BorderBrush = Theme.Line,
            BorderThickness = new Thickness(1),
            CornerRadius = new CornerRadius(12),
            Padding = new Thickness(14),
            Margin = new Thickness(4),
            Child = body,
        });
    }

    private static Border Action(string text) => new()
    {
        Background = Theme.Hex("#14000000"),
        CornerRadius = new CornerRadius(8),
        Padding = new Thickness(10, 4, 10, 4),
        Margin = new Thickness(6, 0, 0, 0),
        Cursor = Cursors.Hand,
        Child = Theme.Text(text, 12.5, null, wrap: false),
    };

    public void HideAll()
    {
        ShowsButton = false;
        if (IsVisible) Hide();
        Content = null;
    }

    private void Present(UIElement content)
    {
        Content = content;
        if (!IsVisible) Show();
        UpdateLayout();
        var handle = new WindowInteropHelper(this).Handle;
        if (!Native.GetWindowRect(handle, out var rect)) return;
        var area = System.Windows.Forms.Screen.FromPoint(new System.Drawing.Point(anchor.X, anchor.Y)).WorkingArea;
        var width = rect.Right - rect.Left;
        var height = rect.Bottom - rect.Top;
        var x = Math.Clamp(anchor.X + 6, area.Left, Math.Max(area.Left, area.Right - width));
        var proposedY = anchor.Y + 14 + height > area.Bottom ? anchor.Y - height - 10 : anchor.Y + 14;
        var y = Math.Clamp(proposedY, area.Top, Math.Max(area.Top, area.Bottom - height));
        Native.MoveWindow(handle, x, y);
    }
}

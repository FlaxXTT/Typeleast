using System;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Threading;
using TypeLeast.Core;
using TypeLeast.Ui;

namespace TypeLeast;

/// <summary>Shows a recommendation after prompt delivery without changing the prompt or target settings.</summary>
internal sealed class ModelAdvisor(ServiceClient client) : IDisposable
{
    private CancellationTokenSource? request;
    private Window? card;
    private DispatcherTimer? timer;

    public async Task RecommendAsync(string prompt, string app, string? title, LlmRoute route)
    {
        Reset();
        var operation = new CancellationTokenSource();
        request = operation;
        try
        {
            var reply = await client.RecommendModelAsync(prompt, app, title, route, operation.Token);
            if (!ReferenceEquals(request, operation) || reply.Recommendation is not { } suggestion) return;
            Show(suggestion);
        }
        catch (Exception e) when (e is ServiceException or OperationCanceledException) { }
        finally
        {
            if (ReferenceEquals(request, operation)) request = null;
            operation.Dispose();
        }
    }

    public void Reset()
    {
        request?.Cancel();
        request = null;
        timer?.Stop();
        timer = null;
        card?.Close();
        card = null;
    }

    private void Show(ModelRecommendation suggestion)
    {
        var details = Theme.Stack(6,
            Theme.Text(suggestion.App + " · " + suggestion.Model, 15, bold: true),
            Theme.Text(suggestion.Reason, 13, Theme.Grey));
        var controls = string.Join("  ·  ", new[] { suggestion.Effort, suggestion.Thinking }.OfType<string>().Where(value => value.Length > 0));
        if (controls.Length > 0) details.Children.Add(Theme.Text(controls, 13, Theme.Accent));
        if (!string.IsNullOrEmpty(suggestion.EffortReason)) details.Children.Add(Theme.Text(suggestion.EffortReason, 12, Theme.Grey));
        var dismiss = Theme.Secondary(L10n.T("关闭"), Reset);
        var source = suggestion.CapabilitySource ?? suggestion.Source;
        if (!source.Contains("://", StringComparison.Ordinal)) source = "https://" + source;
        var link = Uri.TryCreate(source, UriKind.Absolute, out var address) && address.Scheme == "https" &&
            address.HostNameType == UriHostNameType.Dns && address.UserInfo.Length == 0
            ? Theme.Secondary(L10n.T("官方来源"), () => Shell.Open(address.AbsoluteUri)) : null;
        details.Children.Add(link is null ? Theme.Row(6, dismiss) : Theme.Row(6, link, dismiss));
        var window = new Window
        {
            Width = 320,
            SizeToContent = SizeToContent.Height,
            WindowStyle = WindowStyle.None,
            AllowsTransparency = true,
            Background = Brushes.Transparent,
            ResizeMode = ResizeMode.NoResize,
            Topmost = true,
            ShowActivated = false,
            ShowInTaskbar = false,
            Focusable = false,
            Content = Theme.Card(details),
        };
        window.SourceInitialized += (_, _) => Native.MakeNoActivate(new WindowInteropHelper(window).Handle);
        window.Loaded += (_, _) =>
        {
            var handle = new WindowInteropHelper(window).Handle;
            var area = System.Windows.Forms.Screen.FromPoint(System.Windows.Forms.Cursor.Position).WorkingArea;
            if (Native.GetWindowRect(handle, out var rect))
                Native.MoveWindow(handle, area.Right - (rect.Right - rect.Left) - 16, area.Bottom - (rect.Bottom - rect.Top) - 16);
        };
        card = window;
        timer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(9) };
        timer.Tick += (_, _) => Reset();
        window.Show();
        timer.Start();
    }

    public void Dispose() => Reset();
}

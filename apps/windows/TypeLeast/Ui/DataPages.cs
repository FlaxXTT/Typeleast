using System;
using System.IO;
using System.Collections.Generic;
using System.Security.Cryptography;
using NAudio.Wave;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using TypeLeast.Core;

namespace TypeLeast.Ui;

internal sealed class PromptsPage : IPage
{
    private readonly AppHost host;
    private readonly StackPanel root = new();
    private readonly TextBox search = Theme.Input("", 280, L10n.T("搜索提示词，例如 code review"));
    private readonly StackPanel results = Theme.Stack(8);
    private readonly TextBlock status = Theme.Text("", 12, Theme.Grey);
    private bool busy;
    public UIElement View => root;

    public PromptsPage(AppHost host)
    {
        this.host = host;
        search.KeyDown += (_, e) => { if (e.Key == Key.Enter) _ = Search(); };
        System.Windows.Automation.AutomationProperties.SetName(search, L10n.T("搜索提示词"));
        var actions = Theme.Row(8,
            search,
            Theme.Primary(L10n.T("搜索"), () => _ = Search()),
            Theme.Secondary(L10n.T("注册 MCP"), () => _ = RegisterMcp()),
            Theme.Secondary("prompts.chat ↗", () => Shell.Open("https://prompts.chat/")));
        root.Children.Add(Theme.Text("Prompts", 36));
        root.Children.Add(Theme.Card(Theme.Stack(10,
            Theme.Text(L10n.T("直接从 prompts.chat MCP 搜索提示词，查看全文或导入为本地 Skill。"), 13, Theme.Grey),
            actions, status)));
        root.Children.Add(results);
    }

    public void Refresh() { }

    private async System.Threading.Tasks.Task Search()
    {
        if (busy) return;
        var query = search.Text.Trim();
        if (query.Length == 0) { status.Text = L10n.T("请输入关键词。"); return; }
        if (!host.ServiceUp) { status.Text = L10n.T("本地服务未就绪"); return; }
        busy = true;
        status.Text = L10n.T("正在搜索…");
        results.Children.Clear();
        try
        {
            var response = await host.Client.SearchPromptsChatAsync(query, 12);
            if (response.Prompts.Count == 0)
            {
                status.Text = L10n.T("没有找到匹配的提示词。");
                return;
            }
            status.Text = L10n.T("找到 {0} 条提示词。", response.Prompts.Count);
            foreach (var item in response.Prompts)
            {
                var metaParts = new List<string>();
                if (!string.IsNullOrWhiteSpace(item.Author)) metaParts.Add("@" + item.Author);
                if (!string.IsNullOrWhiteSpace(item.Category)) metaParts.Add(item.Category);
                metaParts.Add("▲ " + item.Votes);
                var buttons = Theme.Row(6,
                    Theme.Secondary(L10n.T("查看全文"), () => _ = ShowDetail(item, import: false)),
                    Theme.Primary(L10n.T("导入为 Skill"), () => _ = ShowDetail(item, import: true)));
                var card = Theme.Stack(6,
                    Theme.SettingRow(item.Title, Theme.Text(string.Join(" · ", metaParts), 12, Theme.Grey), buttons),
                    Theme.Text(string.IsNullOrWhiteSpace(item.Description) ? item.ContentPreview : item.Description, 13, Theme.Grey));
                results.Children.Add(Theme.Card(card));
            }
        }
        catch (ServiceException e)
        {
            status.Text = L10n.T("搜索失败（{0}）", DiagnosticEvent.SafeReason(e.Code));
        }
        finally { busy = false; }
    }

    private async System.Threading.Tasks.Task ShowDetail(PromptsChatItem item, bool import)
    {
        if (busy || !host.ServiceUp) return;
        busy = true;
        status.Text = L10n.T("正在读取…");
        try
        {
            var detail = await host.Client.GetPromptChatAsync(item.Id);
            if (import)
            {
                await host.Client.ImportPromptChatSkillAsync(detail);
                await host.RefreshHarnessItems();
                status.Text = L10n.T("已导入为 Skill：{0}", detail.Title);
                return;
            }
            status.Text = "";
            var box = new TextBox
            {
                Text = detail.Content, IsReadOnly = true, TextWrapping = TextWrapping.Wrap, AcceptsReturn = true,
                VerticalScrollBarVisibility = ScrollBarVisibility.Auto, FontFamily = Theme.Font, FontSize = 13,
            };
            var dock = new DockPanel();
            var window = new Window
            {
                Owner = Window.GetWindow(root), Title = detail.Title, Width = 680, Height = 460,
                WindowStartupLocation = WindowStartupLocation.CenterOwner,
                ShowInTaskbar = false, Background = Theme.Background,
                Content = new Border { Padding = new Thickness(20), Child = dock },
            };
            var bar = Theme.Row(8,
                Theme.Primary(L10n.T("复制"), () => { Paster.SetText(detail.Content); status.Text = L10n.T("已复制"); }),
                Theme.Secondary(L10n.T("关闭"), window.Close));
            DockPanel.SetDock(bar, Dock.Bottom);
            dock.Children.Add(bar);
            dock.Children.Add(box);
            window.ShowDialog();
        }
        catch (ServiceException e)
        {
            status.Text = L10n.T("操作失败（{0}）", DiagnosticEvent.SafeReason(e.Code));
        }
        finally { busy = false; }
    }

    private async System.Threading.Tasks.Task RegisterMcp()
    {
        if (busy || !host.ServiceUp) { status.Text = L10n.T("本地服务未就绪"); return; }
        busy = true;
        status.Text = L10n.T("正在处理…");
        try
        {
            await host.Client.RegisterPromptsChatMcpAsync();
            await host.RefreshHarnessItems();
            status.Text = L10n.T("已注册 prompts.chat MCP 到技能与 MCP。");
        }
        catch (ServiceException e)
        {
            status.Text = L10n.T("操作失败（{0}）", DiagnosticEvent.SafeReason(e.Code));
        }
        finally { busy = false; }
    }
}

internal sealed class HistoryPage : IPage
{
    private readonly AppHost host;
    private readonly FrameworkElement historyControls;
    private readonly StackPanel root = new(), list = new();
    private readonly TextBox search = Theme.Input("", 280);
    private readonly ComboBox filter = Theme.Choice(180);
    private long revision = -1;
    private readonly List<(HistoryEntry Entry, Button Retry, Button Play)> audioButtons = new();
    private WaveOutEvent? player;
    private WaveFileReader? audioReader;
    private byte[]? playingAudio;
    private string? playingId;
    public UIElement View => root;
    public HistoryPage(AppHost host)
    {
        this.host = host;
        root.Children.Add(Theme.Text("History", 28, bold: true));
        var retention = Controls.Retention(host);
        foreach (var label in new[] { "全部", "已整理", "已用原文" }) filter.Items.Add(L10n.T(label));
        filter.SelectedIndex = 0;
        search.ToolTip = L10n.T("搜索历史"); System.Windows.Automation.AutomationProperties.SetName(search, L10n.T("搜索历史"));
        historyControls = Theme.Card(Theme.Stack(12, Theme.SettingRow(L10n.T("保留时长"), null, retention),
            Theme.Row(8, filter, search, Theme.Secondary(L10n.T("导出 JSON"), host.ExportHistoryJson),
                Theme.Secondary(L10n.T("清空全部历史"), () =>
            {
                if (MessageBox.Show(L10n.T("删除全部历史、统计和录音？无法撤销。"), "TypeLeast", MessageBoxButton.OKCancel, MessageBoxImage.Warning) == MessageBoxResult.OK) host.ClearHistory();
            }))));
        root.Children.Add(historyControls);
        root.Children.Add(list);
        root.IsVisibleChanged += (_, _) => { if (!root.IsVisible) StopAudio(); };
        search.TextChanged += (_, _) => Render(); filter.SelectionChanged += (_, _) => Render();
        Refresh();
    }
    public void Refresh()
    {
        if (revision != host.History.Revision) Render();
        else RefreshAudioButtons();
    }
    private void Render()
    {
        revision = host.History.Revision;
        list.Children.Clear();
        audioButtons.Clear();
        historyControls.Visibility = host.PrivacyLocked ? Visibility.Collapsed : Visibility.Visible;
        if (host.PrivacyLocked)
        {
            StopAudio();
            list.Children.Add(Theme.Card(Theme.Stack(8,
                Theme.Text(L10n.T("历史记录和 API Key 仍处于锁定状态。"), 14),
                Theme.Primary(L10n.T("使用 Windows Hello 解锁"), async () => await host.UnlockVault()))));
            return;
        }
        var query = search.Text.Trim();
        var entries = host.History.Entries.Where(e => (filter.SelectedIndex != 1 || !e.Fallback && e.Reason != "strength-off")
            && (filter.SelectedIndex != 2 || e.Fallback || e.Reason == "strength-off")
            && (query.Length == 0 || e.Text.Contains(query, StringComparison.CurrentCultureIgnoreCase) || e.Raw.Contains(query, StringComparison.CurrentCultureIgnoreCase)
                || e.App.Contains(query, StringComparison.CurrentCultureIgnoreCase)
                || (e.Corrections?.Any(correction => correction.To.Contains(query, StringComparison.CurrentCultureIgnoreCase)
                    || correction.From.Contains(query, StringComparison.CurrentCultureIgnoreCase)) ?? false))).ToList();
        if (entries.Count == 0) list.Children.Add(Theme.Card(Theme.Text(L10n.T("没有匹配的记录。"), 14, Theme.Grey)));
        foreach (var group in entries.GroupBy(e => e.Time.LocalDateTime.Date))
        {
            list.Children.Add(Theme.SectionTitle(group.Key.ToString("D", L10n.Culture)));
            foreach (var entry in group)
            {
                var actions = Theme.Row(8, Theme.Secondary(L10n.T("复制结果"), () => Paster.SetText(entry.Text)),
                    Theme.Secondary(L10n.T("复制原话"), () => Paster.SetText(entry.Raw.Length > 0 ? entry.Raw : entry.Text)),
                    Theme.Secondary(L10n.T("删除"), () => host.DeleteHistory(entry.Id)));
                var retry = Theme.Secondary(L10n.T(entry.PendingCleanup ? "重试整理" : host.AudioAvailable(entry) ? "用录音重试" : "重新整理"), () => _ = host.RetryHistory(entry));
                retry.ToolTip = entry.PendingCleanup ? L10n.T("重试整理") : L10n.T("有录音时用录音重试，否则使用原文重新整理。结果复制到剪贴板。");
                var play = Theme.Secondary(L10n.T("播放录音"), () => ToggleAudio(entry));
                audioButtons.Add((entry, retry, play));
                actions.Children.Add(play);
                actions.Children.Add(retry);
                var reason = Messages.FallbackNote(entry.Reason);
                var meta = entry.Time.ToLocalTime().ToString("t", L10n.Culture) + (entry.App.Length > 0 ? " · " + entry.App : "")
                    + (reason is not null ? " · " + reason + " (" + DiagnosticEvent.SafeReason(entry.Reason) + ")" : "");
                var badges = new WrapPanel();
                void Badge(string title, System.Windows.Media.SolidColorBrush color) {
                    var badge=Theme.Badge(title,color);badge.Margin=new Thickness(0,0,6,4);badges.Children.Add(badge);
                }
                if (entry.Task is { } task) Badge(L10n.T(task=="assistant"?"提示词模式":task=="translation"?"翻译":task=="refine"?"优化选区":"听写"),task=="assistant"?Theme.Style:Theme.Accent);
                else if(entry.Request is {Strength:var stored} && stored!="off" && new[]{"prompt","concise","promptbeta","promptbrief","promptify","conservative","maximal"}.Contains(stored)) {
                    var mode=CleanupModes.Stored(stored);
                    Badge(CleanupModes.Title(mode),mode=="concise"?Theme.Accent:mode=="promptbeta"?Theme.Style:Theme.Success);
                }
                if(entry.Fallback)Badge(L10n.T(entry.PendingCleanup ? "整理未完成，未输入。" : "已用原文"),Theme.Warning);
                var details = Theme.Stack(10, Theme.Text(meta, 12, Theme.Grey), SelectableEntry(entry.Text), badges);
                if (entry.Corrections is { Count: > 0 } corrections)
                {
                    var changes = Theme.Stack(3);
                    foreach (var correction in corrections)
                        changes.Children.Add(Theme.Text(correction.From + " → " + correction.To, 13, Theme.Grey));
                    details.Children.Add(new Expander { Header = L10n.T("纠错记录"), Foreground = Theme.Ink, Content = changes });
                }
                details.Children.Add(actions);
                list.Children.Add(Theme.Card(details));
            }
        }
        if (playingId is not null && !audioButtons.Any(button => button.Entry.Id == playingId))
            StopAudio();
        else RefreshAudioButtons();
    }

    private void RefreshAudioButtons()
    {
        foreach (var (entry, retry, play) in audioButtons)
        {
            var available = host.AudioAvailable(entry);
            var playing = playingId == entry.Id;
            play.Content = L10n.T(playing ? "停止播放" : "播放录音");
            play.Visibility = available || playing ? Visibility.Visible : Visibility.Collapsed;
            play.IsEnabled = playing || host.Phase == DictationPhase.Idle;
            var canRetry = host.CanRetry(entry);
            retry.Content = L10n.T(entry.PendingCleanup ? "重试整理" : available ? "用录音重试" : "重新整理");
            retry.Visibility = available || entry.PendingCleanup || canRetry ? Visibility.Visible : Visibility.Collapsed;
            retry.IsEnabled = host.Phase == DictationPhase.Idle && canRetry;
        }
    }

    private void ToggleAudio(HistoryEntry entry)
    {
        var wasPlaying = playingId == entry.Id;
        StopAudio();
        if (wasPlaying || host.Phase != DictationPhase.Idle || !host.AudioAvailable(entry)) return;
        try
        {
            playingAudio = host.RetainedAudio.Load(entry.AudioId!);
            audioReader = new WaveFileReader(new MemoryStream(playingAudio, writable: false));
            var output = new WaveOutEvent();
            player = output;
            playingId = entry.Id;
            output.PlaybackStopped += (_, _) => root.Dispatcher.InvokeAsync(() =>
            {
                if (player == output) StopAudio();
            });
            output.Init(audioReader);
            output.Play();
            RefreshAudioButtons();
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or CryptographicException or NAudio.MmException)
        {
            StopAudio();
            host.SetHint(L10n.T("无法播放这段录音。"));
        }
    }

    private void StopAudio()
    {
        var output = player;
        player = null;
        playingId = null;
        output?.Dispose();
        audioReader?.Dispose();
        audioReader = null;
        if (playingAudio is not null) CryptographicOperations.ZeroMemory(playingAudio);
        playingAudio = null;
        RefreshAudioButtons();
    }

    /// <summary>The entry's text, selectable and copyable.</summary>
    private TextBox SelectableEntry(string text)
    {
        var box = new TextBox { Text = text, IsReadOnly = true, TextWrapping = TextWrapping.Wrap, Background = Theme.CardFill,
            Foreground = Theme.Ink, BorderThickness = new Thickness(0), FontFamily = Theme.Font, FontSize = 14, MaxHeight = 240,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
        box.ContextMenu = new ContextMenu { Items = { new MenuItem { Header = L10n.T("复制"), Command = ApplicationCommands.Copy } } };
        return box;
    }
}

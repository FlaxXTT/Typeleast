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
    public UIElement View { get; } = Theme.Stack(12, Theme.Text("Prompts", 36),
        Theme.Secondary("prompts.chat ↗", () => Shell.Open("https://prompts.chat/")));
    public void Refresh() { }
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
                if (entry.Task is { } task) Badge(L10n.T(task=="assistant"?"提示词模式":task=="translation"?"翻译":"听写"),task=="assistant"?Theme.Style:Theme.Accent);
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

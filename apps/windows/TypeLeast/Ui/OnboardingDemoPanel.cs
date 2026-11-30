using System;
using System.Diagnostics;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using TypeLeast.Core;

namespace TypeLeast.Ui;

internal sealed class OnboardingDemoPanel : StackPanel
{
    internal enum Shortcut { Dictation, Translation, Skill }
    private enum Demo { Dictation, VoiceTranslation, SelectionTranslation, Skill }

    private readonly AppHost host;
    private readonly ComboBox mode = Theme.Choice(250);
    private readonly TextBlock instructions = Theme.Text("", 14, Theme.Grey);
    private readonly TextBox example = Theme.Input("", 360);
    private readonly TextBox result = Theme.Input("", 360);
    private readonly ContentControl shortcut = new();
    private readonly ContentControl animation = new();
    private readonly Button play;
    private readonly PillView pill;
    private readonly Stopwatch clock = new();
    private CancellationTokenSource? operation;
    private bool recording;

    public OnboardingDemoPanel(AppHost host)
    {
        this.host = host;
        foreach (var label in new[] { "口述成文字", "说话后翻译", "选中文字翻译", "调用 Skill" })
            mode.Items.Add(L10n.T(label));
        mode.SelectedIndex = 0;
        mode.SelectionChanged += (_, _) => Reset();
        example.IsReadOnly = true;
        example.TextWrapping = TextWrapping.Wrap;
        example.HorizontalAlignment = HorizontalAlignment.Left;
        result.TextWrapping = TextWrapping.Wrap;
        result.HorizontalAlignment = HorizontalAlignment.Left;
        System.Windows.Automation.AutomationProperties.SetName(example, L10n.T("练习示例"));
        System.Windows.Automation.AutomationProperties.SetName(result, L10n.T("练习结果"));
        play = Theme.Primary(L10n.T("播放示例"), () => _ = Play());
        pill = new PillView(Reset, StopSpeech);
        Children.Add(Theme.Card(Theme.Stack(10, mode, instructions, shortcut, example,
            Theme.Row(10, play, animation), result)));
        Reset();
        Unloaded += (_, _) => Reset();
    }

    public bool Busy => operation is not null;

    private Demo Current => (Demo)Math.Max(0, mode.SelectedIndex);
    private bool UsesSpeech => Current is Demo.Dictation or Demo.VoiceTranslation;
    private Shortcut CurrentShortcut => Current switch
    {
        Demo.Dictation => Shortcut.Dictation,
        Demo.Skill => Shortcut.Skill,
        _ => Shortcut.Translation,
    };

    public bool Handle(Shortcut input)
    {
        if (input != CurrentShortcut) return true;
        if (recording) StopSpeech();
        else if (!Busy)
        {
            if (UsesSpeech) Begin(TimeSpan.FromSeconds(5));
            else _ = Play();
        }
        return true;
    }

    private string Sample => Current switch
    {
        Demo.Dictation => L10n.T("嗯，报告周三发，不对，改成周四。"),
        Demo.Skill => L10n.T("提炼待办"),
        _ => "明天下午三点开会。",
    };
    private string Output => Current switch
    {
        Demo.Dictation => L10n.T("报告改为周四发送。"),
        Demo.Skill => L10n.T("请从这段文字中提炼待办，保留原文提到的负责人和截止时间。"),
        _ => "The meeting is at 3 p.m. tomorrow.",
    };

    public void Reset()
    {
        CancelCurrent();
        instructions.Text = L10n.T(Current switch
        {
            Demo.Dictation => "按一下开始，说完再按一下。整理好的文字会写到光标处。",
            Demo.VoiceTranslation => "按一下开始，说完再按一下。译文会写到光标处。",
            Demo.SelectionTranslation => "先选中文字，再按快捷键。译文会显示在单独的面板里。",
            _ => "打开 Harness EQ，移到想用的 Skill，再调用到当前输入框。",
        });
        shortcut.Content = Theme.Keycaps(CurrentShortcut switch
        {
            Shortcut.Dictation => host.HotkeyLabel,
            Shortcut.Translation => host.Settings.TranslateHotkey is { } key ? TapDetector.Label(key) : L10n.T("未设置快捷键"),
            _ => host.Settings.HarnessModifier is { } modifier ? TapDetector.Label(modifier) + " + Space" : L10n.T("未设置快捷键"),
        });
        example.Text = Sample;
        result.Text = "";
        result.Visibility = Visibility.Collapsed;
        animation.Content = null;
        play.IsEnabled = true;
        play.Content = L10n.T("播放示例");
    }

    private async Task Play()
    {
        if (recording) { StopSpeech(); return; }
        if (Busy) return;
        if (UsesSpeech) { Begin(TimeSpan.FromMilliseconds(1550)); return; }
        if (Current == Demo.SelectionTranslation)
        {
            example.Focus();
            example.SelectAll();
        }
        else animation.Content = Theme.Badge(L10n.T("提炼待办"), Theme.Accent);
        await Finish(TimeSpan.FromMilliseconds(550));
    }

    private void Begin(TimeSpan duration)
    {
        result.Visibility = Visibility.Collapsed;
        animation.Content = pill;
        pill.SetRecording("");
        recording = true;
        clock.Restart();
        CompositionTarget.Rendering += Animate;
        play.Content = L10n.T("结束听写");
        RunAfter(duration, StopSpeech);
    }

    private void Animate(object? sender, EventArgs args)
    {
        var elapsed = clock.Elapsed.TotalSeconds;
        pill.Advance(.5 + .42 * Math.Sin(elapsed * 9), null, true, 1.0 / 60);
    }

    private void StopSpeech()
    {
        if (!recording) return;
        CancelCurrent();
        pill.SetThinking("");
        play.IsEnabled = false;
        _ = Finish(TimeSpan.FromMilliseconds(550));
    }

    private async Task Finish(TimeSpan delay)
    {
        var token = new CancellationTokenSource();
        operation = token;
        play.IsEnabled = false;
        try
        {
            await Task.Delay(delay, token.Token);
            result.Text = Output;
            result.Visibility = Visibility.Visible;
            animation.Content = null;
        }
        catch (OperationCanceledException) when (token.IsCancellationRequested) { }
        finally
        {
            if (ReferenceEquals(operation, token))
            {
                operation = null;
                play.IsEnabled = true;
                play.Content = L10n.T("播放示例");
            }
            token.Dispose();
        }
    }

    private async void RunAfter(TimeSpan delay, Action action)
    {
        var token = new CancellationTokenSource();
        operation = token;
        try { await Task.Delay(delay, token.Token); action(); }
        catch (OperationCanceledException) when (token.IsCancellationRequested) { }
        finally { if (ReferenceEquals(operation, token)) operation = null; token.Dispose(); }
    }

    private void CancelCurrent()
    {
        operation?.Cancel();
        operation = null;
        if (recording) CompositionTarget.Rendering -= Animate;
        recording = false;
    }
}

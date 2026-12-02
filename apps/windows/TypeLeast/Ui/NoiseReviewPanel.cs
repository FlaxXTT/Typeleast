using System;
using System.Threading;
using System.Windows;
using System.Windows.Controls;
using TypeLeast.Core;

namespace TypeLeast.Ui;

/// <summary>Requires an explicit choice before output that failed a dictation quality check can be used.</summary>
internal sealed class NoiseReviewPanel : Window
{
    private string? chosen;

    private NoiseReviewPanel(DictateResponse result)
    {
        var review = result.QualityReview;
        Title = L10n.T(result.NoiseSuspected ? "核对识别结果" : "核对整理结果");
        Width = 620;
        MinHeight = 340;
        MaxHeight = Math.Max(MinHeight, SystemParameters.WorkArea.Height - 80);
        SizeToContent = SizeToContent.Height;
        ShowInTaskbar = false;
        Background = Theme.Background;
        WindowStartupLocation = WindowStartupLocation.CenterScreen;
        var original = review?.Original ?? result.Raw;
        var candidate = review?.Candidate ?? result.NoiseCandidate ?? result.Text;
        var explanation = Theme.Text(L10n.T(result.NoiseSuspected
            ? "录音可能包含噪声。请核对文字，再决定是否使用。"
            : "整理前后的内容存在差异。请核对并选择要使用的文本。"), 14, Theme.Grey);
        var draft = Editor(candidate, readOnly: false);
        var content = Theme.Stack(12, Theme.SectionTitle(Title), explanation);
        if (!string.IsNullOrWhiteSpace(original) && original != candidate)
        {
            content.Children.Add(Theme.Text(L10n.T("识别原文"), 13, bold: true));
            content.Children.Add(Editor(original, readOnly: true));
        }
        if (review?.Issues is { Count: > 0 } issues)
        {
            foreach (var issue in issues)
                content.Children.Add(Theme.Text(issue.Source + " → " + issue.Candidate, 13, Theme.Warning));
        }
        content.Children.Add(Theme.Text(L10n.T("可编辑的结果"), 13, bold: true));
        content.Children.Add(draft);
        var confirm = Theme.Primary(L10n.T("使用此结果"), () => Accept(draft.Text));
        confirm.IsEnabled = !string.IsNullOrWhiteSpace(draft.Text);
        draft.TextChanged += (_, _) => confirm.IsEnabled = !string.IsNullOrWhiteSpace(draft.Text);
        var cancel = Theme.Secondary(L10n.T("取消"), Close);
        cancel.IsCancel = true;
        var buttons = Theme.Row(8, cancel, confirm);
        if (!string.IsNullOrWhiteSpace(original) && original != candidate)
            buttons.Children.Add(Theme.Secondary(L10n.T("使用原文"), () => Accept(original)));
        content.Children.Add(buttons);
        Content = new ScrollViewer
        {
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            Padding = new Thickness(24),
            Content = content,
        };
    }

    private static TextBox Editor(string text, bool readOnly) => new()
    {
        Text = text,
        IsReadOnly = readOnly,
        AcceptsReturn = true,
        TextWrapping = TextWrapping.Wrap,
        FontFamily = Theme.Font,
        MinHeight = 80,
        MaxHeight = 160,
        Padding = new Thickness(10),
        VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
    };

    private void Accept(string text)
    {
        if (string.IsNullOrWhiteSpace(text)) return;
        chosen = text.Trim();
        DialogResult = true;
    }

    public static string? Choose(DictateResponse response, CancellationToken cancellation)
    {
        cancellation.ThrowIfCancellationRequested();
        var window = new NoiseReviewPanel(response);
        using var registration = cancellation.Register(() => window.Dispatcher.InvokeAsync(() =>
        {
            if (window.IsVisible) window.Close();
        }));
        return window.ShowDialog() == true ? window.chosen : null;
    }
}

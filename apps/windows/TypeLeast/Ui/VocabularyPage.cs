using System;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using TypeLeast.Core;

namespace TypeLeast.Ui;

internal sealed class VocabularyPage : IPage
{
    private readonly AppHost host;
    private readonly StackPanel root;
    private readonly StackPanel rules = Theme.Stack(8);
    private readonly TextBox hotwords;
    private readonly TextBox original = Theme.Input("", 150);
    private readonly TextBox replacement = Theme.Input("", 150);
    private readonly TextBox context = Theme.Input("", 150);
    private readonly TextBlock status = Theme.Text("", 12, Theme.Grey);
    private int editing = -1;
    public UIElement View => root;

    public VocabularyPage(AppHost host)
    {
        this.host = host;
        hotwords = new TextBox
        {
            Text = host.Settings.VocabularyHotwords,
            MinHeight = 86,
            MaxLength = 24_000,
            AcceptsReturn = true,
            FontFamily = Theme.Font,
            Padding = new Thickness(10),
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
        };
        System.Windows.Automation.AutomationProperties.SetName(hotwords, L10n.T("热词"));
        var save = Theme.Secondary(L10n.T("保存热词"), () =>
        {
            host.Settings.VocabularyHotwords = string.Join(Environment.NewLine, Vocabulary.Hotwords(hotwords.Text));
            if (host.SaveSettings()) status.Text = L10n.T("已保存");
        });
        var editor = Theme.Stack(5, Theme.SettingRow(L10n.T("替换前"), null, original),
            Theme.SettingRow(L10n.T("替换为"), null, replacement), Theme.SettingRow(L10n.T("同句条件"), null, context),
            Theme.Row(8, Theme.Primary(L10n.T("保存规则"), SaveRule), Theme.Secondary(L10n.T("取消"), ClearEditor)));
        original.MaxLength = replacement.MaxLength = context.MaxLength = 120;
        root = Theme.Stack(12, Theme.Text(L10n.T("词汇表"), 36),
            Theme.Card(Theme.Stack(8, Theme.SectionTitle(L10n.T("热词")), Theme.Text(L10n.T("每行一个热词。"), 13, Theme.Grey), hotwords, save)),
            Theme.Card(Theme.Stack(8, Theme.SectionTitle(L10n.T("文本替换")), editor, rules)), status);
        RenderRules();
    }

    public void Refresh() { }

    private void SaveRule()
    {
        var input = original.Text.Trim();
        var output = replacement.Text.Trim();
        if (input.Length == 0 || output.Length == 0) return;
        var all = host.Settings.VocabularyRules.ToList();
        var rule = new VocabularyRule(input, output, context.Text.Trim());
        if (editing >= 0 && editing < all.Count) all[editing] = rule;
        else if (all.Count < 500) all.Add(rule);
        else return;
        host.Settings.VocabularyRules = all;
        if (host.SaveSettings()) ClearEditor();
        RenderRules();
    }

    private void ClearEditor()
    {
        editing = -1;
        original.Clear();
        replacement.Clear();
        context.Clear();
    }

    private void RenderRules()
    {
        rules.Children.Clear();
        for (var index = 0; index < host.Settings.VocabularyRules.Count; index++)
        {
            var row = index;
            var rule = host.Settings.VocabularyRules[row];
            var edit = Theme.Secondary(L10n.T("编辑"), () =>
            {
                editing = row;
                original.Text = rule.Original;
                replacement.Text = rule.Replacement;
                context.Text = rule.Context;
                original.Focus();
            });
            var remove = Theme.Secondary(L10n.T("删除"), () =>
            {
                host.Settings.VocabularyRules = host.Settings.VocabularyRules.Where((_, i) => i != row).ToList();
                host.SaveSettings();
                ClearEditor();
                RenderRules();
            });
            var detail = string.IsNullOrEmpty(rule.Context) ? null : Theme.Text(rule.Context, 12, Theme.Grey);
            rules.Children.Add(Theme.SettingRow(rule.Original + " → " + rule.Replacement, detail, Theme.Row(6, edit, remove)));
        }
    }
}

using System;
using System.Collections.Generic;
using System.Linq;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using Microsoft.Win32;
using TypeLeast.Core;

namespace TypeLeast.Ui;

internal sealed class AgentToolLibraryPage : IPage
{
    private readonly AppHost host;
    private readonly StackPanel root;
    private readonly StackPanel list = Theme.Stack(6);
    private readonly TextBox search = Theme.Input("", 215);
    private readonly TextBox github = Theme.Input("", 285);
    private readonly ComboBox kind = Theme.Choice(80);
    private readonly TextBlock status = Theme.Text("", 12, Theme.Grey);
    private IReadOnlyList<AgentLibraryItem>? items;
    private readonly Queue<Func<Task>> pending = new();
    private bool busy;
    public UIElement View => root;

    public AgentToolLibraryPage(AppHost host)
    {
        this.host = host;
        kind.Items.Add("Skill");
        kind.Items.Add("MCP");
        kind.SelectedIndex = 0;
        System.Windows.Automation.AutomationProperties.SetName(search, L10n.T("搜索库"));
        System.Windows.Automation.AutomationProperties.SetName(github, L10n.T("GitHub 链接"));
        var tools = Theme.Row(8,
            Theme.Secondary(L10n.T("扫描本机 Skill"), async () => await Run(() => Scan("skill"))),
            Theme.Secondary(L10n.T("扫描本机 MCP"), async () => await Run(() => Scan("mcp"))),
            Theme.Secondary(L10n.T("导入文件"), async () => await Run(ImportFiles)));
        var imports = Theme.Row(8, github, kind, Theme.Secondary(L10n.T("预览 GitHub 导入"), async () => await Run(ImportGithub)));
        root = Theme.Stack(12, Theme.Text(L10n.T("技能与 MCP"), 36), tools,
            Theme.SettingRow(L10n.T("GitHub 链接"), null, imports), Theme.SettingRow(L10n.T("搜索库"), null, search), status, list);
        search.TextChanged += (_, _) => Render();
    }

    public void Refresh()
    {
        if (host.ServiceUp && items is null && !busy)
            _ = Run(Load);
    }

    private async Task<AgentLibraryReply> Request(object request)
    {
        var reply = await host.Client.AgentLibraryAsync(request);
        if (reply.Error is not null) throw new ServiceException(ServiceErrorKind.Http, reply.Error, code: reply.Error);
        return reply;
    }

    private async Task Run(Func<Task> action)
    {
        if (busy)
        {
            pending.Enqueue(action);
            return;
        }
        busy = true;
        try
        {
            var next = action;
            while (true)
            {
                status.Text = L10n.T("正在处理…");
                try { await next(); status.Text = ""; }
                catch (ServiceException error)
                {
                    status.Text = L10n.T("库操作失败（{0}）", DiagnosticEvent.SafeReason(error.Code));
                }
                if (pending.Count == 0) break;
                next = pending.Dequeue();
            }
        }
        finally { busy = false; }
    }

    private async Task Load()
    {
        items = (await Request(new { action = "list" })).Items;
        Render();
        await host.RefreshHarnessItems();
    }

    private void Render()
    {
        list.Children.Clear();
        if (items is null) return;
        var query = search.Text.Trim();
        foreach (var item in items.Where(item => item.Label.Contains(query, StringComparison.CurrentCultureIgnoreCase)
            || item.Summary.Contains(query, StringComparison.CurrentCultureIgnoreCase)))
        {
            var preview = Theme.Secondary(L10n.T("预览"), async () => await Run(() => PreviewItem(item)));
            var toggle = Theme.Secondary(L10n.T(item.Ignored ? "在转盘显示" : "在转盘隐藏"), async () => await Run(async () =>
            {
                await Request(new { action = "set-library-ignored", ignored = !item.Ignored, items = new[] { item.Id } });
                await Load();
            }));
            var detail = Theme.Text(item.Summary, 12, Theme.Grey);
            var title = item.Label + " · " + (item.Kind == "mcp" ? "MCP" : "Skill");
            var actionRow = item.IsBrokenReference
                ? Theme.Row(6, Theme.Badge(L10n.T("来源不可用"), Theme.Warning), preview, toggle)
                : Theme.Row(6, preview, toggle);
            list.Children.Add(Theme.Card(Theme.SettingRow(title, detail, actionRow)));
        }
        if (list.Children.Count == 0) list.Children.Add(Theme.Text(L10n.T("库中没有匹配条目。"), 14, Theme.Grey));
    }

    private async Task PreviewItem(AgentLibraryItem item)
    {
        // Resolve to model input text without running the Skill or MCP server.
        var reply = await Request(new { action = "invoke", items = new[] { item.Id } });
        if (string.IsNullOrEmpty(reply.Text)) return;
        var area = new TextBox
        {
            Text = reply.Text, IsReadOnly = true, TextWrapping = TextWrapping.Wrap, AcceptsReturn = true,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto, FontFamily = Theme.Font,
        };
        var dialog = Dialog(item.Label, area);
        dialog.ShowDialog();
    }

    private async Task Scan(string type)
    {
        var preview = await Request(new { action = type == "mcp" ? "scan-mcps" : "scan-skills" });
        if (type == "mcp")
        {
            var modes = Choose(preview.Imports, option => option.SelectionId ?? option.Path);
            if (modes.Count == 0) return;
            await Request(new { action = "confirm-mcp-scan", modes, token = preview.Token });
        }
        else
        {
            var paths = Choose(preview.Imports, option => option.Path).Keys.ToArray();
            if (paths.Length == 0) return;
            var selected = await Request(new { action = "preview-import", paths });
            var modes = selected.Imports.Where(option => option.Kind == "skill").ToDictionary(
                option => option.Path, option => option.Dependencies ? "reference" : "full");
            if (modes.Count == 0) return;
            await Request(new { action = "confirm-import", paths, modes, token = selected.Token, centralizeMarkdown = true });
        }
        await Load();
    }

    private async Task ImportFiles()
    {
        var picker = new OpenFileDialog { Filter = "Skill / MCP|*.md;*.skill;*.zip;*.json;*.jsonc;*.toml;*.yaml;*.yml", Multiselect = true };
        if (picker.ShowDialog(Window.GetWindow(root)) != true) return;
        var paths = picker.FileNames;
        var preview = await Request(new { action = "preview-import", paths });
        var modes = Choose(preview.Imports, option => option.Path);
        if (modes.Count == 0) return;
        await Request(new { action = "confirm-import", paths, modes, token = preview.Token, centralizeMarkdown = true });
        await Load();
    }

    private async Task ImportGithub()
    {
        var url = github.Text.Trim();
        if (url.Length == 0) return;
        var type = kind.SelectedIndex == 1 ? "mcp" : "skill";
        var preview = await Request(new { action = "preview-github-import", url, kind = type });
        var modes = Choose(preview.Imports, option => option.SelectionId ?? option.Path, githubImport: true);
        if (modes.Count == 0) return;
        await Request(new { action = "confirm-github-import", kind = type, url, modes, token = preview.Token, revision = preview.GithubRevision });
        await Load();
    }

    private Dictionary<string, string> Choose(IEnumerable<AgentImportOption> options, Func<AgentImportOption, string> key,
        bool githubImport = false)
    {
        var choices = options.Where(option => option.Kind is "skill" or "mcp").ToArray();
        if (choices.Length == 0)
        {
            MessageBox.Show(Window.GetWindow(root), L10n.T("没有可导入的条目。"), L10n.T("技能与 MCP"));
            return new();
        }
        var fields = new StackPanel();
        var rows = choices.Select(option => (Option: option,
            Check: new CheckBox { Content = option.Name + " · " + option.Path, ToolTip = option.Path, Margin = new Thickness(0, 5, 0, 5) })).ToList();
        foreach (var (_, check) in rows) fields.Children.Add(check);
        var scroll = new ScrollViewer { Content = fields, VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
        var body = new DockPanel();
        var dialog = Dialog(L10n.T("选择要导入的条目"), body);
        var buttons = Theme.Row(8, Theme.Primary(L10n.T("导入"), () => dialog.DialogResult = true),
            Theme.Secondary(L10n.T("取消"), () => dialog.DialogResult = false));
        DockPanel.SetDock(buttons, Dock.Bottom);
        body.Children.Add(buttons);
        body.Children.Add(scroll);
        if (dialog.ShowDialog() != true) return new();
        return rows.Where(row => row.Check.IsChecked == true)
            .ToDictionary(row => key(row.Option), row => !githubImport && row.Option.Dependencies ? "reference" : "full");
    }

    private Window Dialog(string title, UIElement body) => new()
    {
        Owner = Window.GetWindow(root), Title = title, Width = 680, Height = 450,
        WindowStartupLocation = WindowStartupLocation.CenterOwner,
        ShowInTaskbar = false, Background = Theme.Background,
        Content = new Border { Padding = new Thickness(20), Child = body },
    };
}

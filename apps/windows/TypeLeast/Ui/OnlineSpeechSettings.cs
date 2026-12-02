using System;
using System.Text.Json;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using TypeLeast.Core;

namespace TypeLeast.Ui;

internal sealed class OnlineSpeechSettings
{
    private readonly AppHost host;
    private readonly StackPanel body = Theme.Stack(8);
    private readonly StackPanel credentials = Theme.Stack(4);
    private readonly TextBlock status = Theme.Text("", 12, Theme.Grey);
    private readonly TextBlock conferenceStatus = Theme.Text("", 12, Theme.Grey);
    private readonly ComboBox source = Theme.Choice(190);
    public UIElement View => body;

    public OnlineSpeechSettings(AppHost host)
    {
        this.host = host;
        var settings = host.Settings;
        foreach (var choice in new[] { L10n.T("本地识别"), "豆包 ASR 2.0", "Fun-ASR Realtime" }) source.Items.Add(choice);
        source.SelectedIndex = (int)settings.OnlineSpeechProvider;
        source.SelectionChanged += (_, _) =>
        {
            if (source.SelectedIndex < 0) return;
            settings.OnlineSpeechProvider = (OnlineASRProvider)source.SelectedIndex;
            host.SaveSettings();
            ProviderFields();
        };
        body.Children.Add(Theme.SectionTitle(L10n.T("在线语音识别")));
        body.Children.Add(Theme.SettingRow(L10n.T("听写识别来源"), null, source));
        body.Children.Add(credentials);
        body.Children.Add(status);
        body.Children.Add(Theme.SectionTitle(L10n.T("会议")));
        var engine = Theme.Choice(190);
        engine.Items.Add(L10n.T("本地识别"));
        engine.Items.Add("豆包 ASR 2.0");
        engine.SelectedIndex = settings.UseCloudMeeting ? 1 : 0;
        engine.SelectionChanged += (_, _) => { settings.UseCloudMeeting = engine.SelectedIndex == 1; host.SaveSettings(); };
        body.Children.Add(Theme.SettingRow(L10n.T("会议识别来源"), null, engine));
        body.Children.Add(Theme.SettingRow(L10n.T("豆包录音文件识别模型 2.0"), null,
            Theme.Secondary(L10n.T("配置私有 TOS 桶"), OpenConferenceSettings)));
        body.Children.Add(conferenceStatus);
        ProviderFields();
    }

    private void ProviderFields()
    {
        credentials.Children.Clear();
        status.Text = "";
        var provider = host.Settings.OnlineSpeechProvider;
        if (provider == OnlineASRProvider.Local) return;
        var account = OnlineASRConfiguration.Account(provider);
        var key = Secret(host.Credentials.Read(account));
        credentials.Children.Add(Theme.SettingRow(L10n.T("API Key"), null, key));
        credentials.Children.Add(Theme.SettingRow(L10n.T("保存"), null, Theme.Secondary(L10n.T("保存"), () =>
        {
            status.Text = host.Credentials.Write(account, key.Password) ? L10n.T("已保存") : L10n.T("设置未保存。请检查文件权限和磁盘空间。");
        })));
        if (provider == OnlineASRProvider.FunASR)
            credentials.Children.Add(Theme.SettingRow(L10n.T("百炼工作空间 ID"), null,
                Setting(host.Settings.FunASRWorkspace, value => host.Settings.FunASRWorkspace = value)));
        else
        {
            credentials.Children.Add(Theme.SettingRow(L10n.T("语义顺滑"), null, Theme.Toggle(host.Settings.DoubaoSmoothing,
                value => { host.Settings.DoubaoSmoothing = value; host.SaveSettings(); })));
            credentials.Children.Add(Theme.SettingRow(L10n.T("热词表 ID"), null,
                Setting(host.Settings.DoubaoHotwordTable, value => host.Settings.DoubaoHotwordTable = value)));
            credentials.Children.Add(Theme.SettingRow(L10n.T("替换表 ID"), null,
                Setting(host.Settings.DoubaoReplacementTable, value => host.Settings.DoubaoReplacementTable = value)));
            credentials.Children.Add(Theme.SettingRow(L10n.T("识别场景"), null,
                Setting(host.Settings.DoubaoScene, value => host.Settings.DoubaoScene = value)));
        }
        var test = Theme.Secondary(L10n.T("测试连接"), () => { });
        test.Click += async (_, _) =>
        {
            test.IsEnabled = false;
            status.Text = L10n.T("正在处理…");
            try
            {
                var configuration = host.SpeechConfiguration() with { ApiKey = key.Password };
                var latency = await OnlineASR.TestAsync(configuration);
                status.Text = L10n.T("连接成功（{0} ms）", latency);
            }
            catch (Exception e) when (e is OnlineASRException or System.Net.WebSockets.WebSocketException
                or System.Net.Http.HttpRequestException or OperationCanceledException)
            { status.Text = L10n.T("在线识别连接失败。"); }
            finally { test.IsEnabled = true; }
        };
        credentials.Children.Add(test);
    }

    private TextBox Setting(string value, Action<string> update)
    {
        var field = Theme.Input(value, 250);
        field.MaxLength = 500;
        field.LostKeyboardFocus += (_, _) => { update(field.Text.Trim()); host.SaveSettings(); };
        return field;
    }

    private static PasswordBox Secret(string? value) => new()
    {
        Password = value ?? "", MinWidth = 220, MaxLength = 2048, Padding = new Thickness(8, 5, 8, 5),
    };

    private void OpenConferenceSettings()
    {
        var saved = host.MeetingStorage();
        var bucket = Theme.Input(saved?.Bucket ?? "", 230);
        var region = Theme.Input(saved?.Region ?? "", 230);
        var access = Secret(saved?.AccessKey);
        var secret = Secret(saved?.SecretKey);
        var speech = Secret(host.Credentials.Read("asr.doubao.meeting"));
        var feedback = Theme.Text("", 12, Theme.Warning);
        var window = new Window
        {
            Title = "Conference · TOS",
            Owner = Window.GetWindow(body),
            Width = 570,
            SizeToContent = SizeToContent.Height,
            WindowStartupLocation = WindowStartupLocation.CenterOwner,
            Background = Theme.Background,
        };
        var save = Theme.Primary(L10n.T("保存"), () =>
        {
            var configuration = new DoubaoMeetingStorage(bucket.Text.Trim(), region.Text.Trim(), access.Password.Trim(), secret.Password.Trim());
            if (!configuration.IsValid) { feedback.Text = L10n.T("请填写有效的私有 TOS 桶和凭据。"); return; }
            if (!host.Credentials.Write(DoubaoMeetingStorage.Account, JsonSerializer.Serialize(configuration)) ||
                !host.Credentials.Write("asr.doubao.meeting", speech.Password))
            { feedback.Text = L10n.T("设置未保存。请检查文件权限和磁盘空间。"); return; }
            window.DialogResult = true;
        });
        window.Content = new Border { Padding = new Thickness(24), Child = Theme.Stack(8,
            Theme.Text(L10n.T("会议语音会上传到此私有桶以进行豆包转写。"), 13, Theme.Grey),
            Theme.SettingRow(L10n.T("桶名称"), null, bucket), Theme.SettingRow(L10n.T("区域"), null, region),
            Theme.SettingRow("Access Key ID", null, access), Theme.SettingRow("Secret Access Key", null, secret),
            Theme.SettingRow(L10n.T("会议语音 API Key"), Theme.Text(L10n.T("留空则使用豆包听写的 API Key。"), 12, Theme.Grey), speech),
            feedback, Theme.Row(8, save, Theme.Secondary(L10n.T("取消"), window.Close))) };
        if (window.ShowDialog() == true) conferenceStatus.Text = L10n.T("已保存");
    }
}

using System;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Threading;
using TypeLeast.Core;
using TypeLeast.Ui;

namespace TypeLeast;

/// <summary>
/// The app: settings, the local service, the hotkey, the recorder, the windows,
/// and composition of the feature controllers. Everything
/// that touches the UI runs on the UI thread.
/// </summary>
internal sealed class AppHost : IDictationHost
{

    public AppSettings Settings { get; }
    /// <summary>In-app updates (UpdateController).</summary>
    public UpdateController Updates { get; }

    /// <summary>Why an update must wait (a dictation, Prompt Beta's questions), or null.</summary>
    private string? UpdateBlocker() =>
        window?.MeetingBusy == true ? L10n.T("会议结束后再更新。") :
        onboarding?.PracticeBusy == true ? L10n.T("练习结束后再更新。") :
        Phase != DictationPhase.Idle ? L10n.T("听写结束后再更新。")
        // Quitting would drop the questions and the answers given so far.
        : dictation.HasBeta ? L10n.T("更新前，请先生成或取消提示词模式。") : null;
    public LocalHistory History { get; }
    public ActivityLog Activity { get; }
    public ServiceClient Client { get; } = new();
    private readonly ModelAdvisor advisor;
    private readonly WindowsHelloVault vault;
    public ServiceManager Service { get; }
    public HealthResponse? Health { get; private set; }
    public DictationPhase Phase => dictation.Phase;
    public string Hint { get; private set; } = "";
    public string? SettingsSaveError { get; private set; }

    /// <summary>Something the windows show changed (raised on the UI thread).</summary>
    public event Action? Changed;
    /// <summary>A setting change could not be saved and was undone: pages showing it are rebuilt.</summary>
    public event Action? SettingsReverted;

    private readonly Application app;
    private readonly string settingsPath;
    private string savedSettingsJson = "{}";
    private readonly KeyboardHook hook;
    private readonly RecordingBar bar;
    private readonly DictationController dictation;
    private MainWindow? window;
    private Tray? tray;
    private DispatcherTimer? healthTimer;
    private DateTime lastHousekeeping = DateTime.MinValue;
    private bool quitting;
    public bool QuittingForSetup => quitting;
    private bool refreshing;
    public RetainedAudio RetainedAudio { get; }
    public long? LastMicrophoneStartMs => dictation.LastMicrophoneStartMs;
    private IdleBar? idleBar;
    private Onboarding? onboarding;
    private HarnessWheel? harnessWheel;
    private System.Collections.Generic.IReadOnlyList<AgentLibraryItem>? harnessItems;
    private IntPtr harnessTarget;
    private uint harnessTargetProcess;
    private int harnessGeneration;
    private bool harnessHeld;
    private CancellationTokenSource? harnessDelivery;
    private bool started;
    public bool IsMicrophoneTesting => dictation.IsMicrophoneTesting;
    public bool? MicrophoneReady { get => dictation.MicrophoneReady; private set => dictation.MicrophoneReady = value; }
    public bool? HotkeyReady { get; private set; }
    public double MicrophoneLevel => dictation.MicrophoneLevel;

    public ICredentialStore Credentials { get; }
    public AppHost(Application app, ICredentialStore? credentials = null)
    {
        this.app = app;
        advisor = new ModelAdvisor(Client);
        PrivateStorage.EnsureDirectory(AppPaths.StateDirectory());
        settingsPath = AppPaths.AppSettingsFile();
        Settings = AppSettings.Load(settingsPath);
        vault = new WindowsHelloVault(Settings.WindowsHelloLock);
        Credentials = credentials ?? new DpapiCredentialStore(System.IO.Path.Combine(AppPaths.StateDirectory(), "credentials"),
            new WindowsCredentials(), () => !vault.Locked);
        Updates = new UpdateController(Settings, app.Dispatcher, UpdateBlocker, () => quitting, SetHint, Raise, Quit);
        savedSettingsJson = System.Text.Json.JsonSerializer.Serialize(Settings, Json.Options);
        L10n.Configure(Settings.InterfaceLanguage);
        Theme.Apply(Settings.Appearance);
        History = new LocalHistory(AppPaths.AppHistoryDatabaseFile(), legacyPath: AppPaths.AppHistoryFile(), privacyLocked: vault.Locked);
        History.ApplyRetention(Settings.HistoryRetention);
        RetainedAudio = new RetainedAudio(System.IO.Path.Combine(AppPaths.StateDirectory(), "recordings"));
        PruneAudio();
        Activity = new ActivityLog(AppPaths.AppActivityFile());
        // The heatmap starts from whatever history is still kept, once.
        if (!vault.Locked) SeedActivity();
        Service = new ServiceManager(Client) { NodePathOverride = Settings.NodePath, ModelMirror = Settings.ModelMirror };
        hook = new KeyboardHook(Settings.Hotkey, Settings.TranslateHotkey);
        hook.SetAssistantKey(Settings.AssistantHotkey);
        hook.SetHarnessModifier(Settings.HarnessModifier);
        bar = new RecordingBar(this);
        dictation = new DictationController(this, app.Dispatcher, hook, bar);
        bar.IsVisibleChanged += (_, _) => UpdateIdleBar();
        if (Settings.PersistenceBlocked) Hint = L10n.T("设置文件无法读取，文件已保留，暂不覆盖。");
        if (Activity.LastError is not null) Hint = L10n.T("活动文件无法读取，文件已保留。");
        if (History.LastError is not null) Hint = L10n.T("历史无法读写，文件已保留。请检查文件权限。");
    }

    private SelectionTranslator? selection;
    public bool ServiceUp => Health?.Service == "typeleast";
    public SpeechModelCatalog? SpeechCatalog { get; private set; }
    public bool SwitchingSpeechRuntime { get; private set; }
    public SpeechStatus? Speech => Health?.Speech;
    public string HotkeyLabel => TapDetector.Label(Settings.Hotkey);
    public LlmRoute? ActiveRoute => Settings.ActiveRoute(Credentials.Read);
    public System.Collections.Generic.IReadOnlyList<LlmRoute> BackupRoutes => Settings.BackupRoutes(Credentials.Read, ActiveRoute);
    public bool LlmConfigured => ActiveRoute is not null;

    void IDictationHost.ClearModelAdvice() => advisor.Reset();

    void IDictationHost.RecommendPromptModel(string text, string app, string? title, LlmRoute route)
    {
        if (Settings.RecommendPromptModel && !quitting) _ = advisor.RecommendAsync(text, app, title, route);
    }

    public OnlineASRConfiguration SpeechConfiguration(bool meeting = false, OnlineASRProvider? providerOverride = null)
    {
        var provider = meeting ? OnlineASRProvider.Doubao : providerOverride ?? Settings.OnlineSpeechProvider;
        var key = provider == OnlineASRProvider.Local ? null : Credentials.Read(OnlineASRConfiguration.Account(provider));
        if (meeting) key = Credentials.Read("asr.doubao.meeting") ?? key;
        return new OnlineASRConfiguration(provider, key ?? "", Settings.FunASRWorkspace, Settings.VocabularyHotwords,
            Settings.DoubaoSmoothing, Settings.DoubaoHotwordTable, Settings.DoubaoReplacementTable, Settings.DoubaoScene);
    }

    public DoubaoMeetingStorage? MeetingStorage()
    {
        var saved = Credentials.Read(DoubaoMeetingStorage.Account);
        if (string.IsNullOrWhiteSpace(saved)) return null;
        try
        {
            var value = System.Text.Json.JsonSerializer.Deserialize<DoubaoMeetingStorage>(saved);
            return value?.IsValid == true ? value : null;
        }
        catch (System.Text.Json.JsonException) { return null; }
    }

    public string ModelSummary
    {
        get
        {
            if (!LlmConfigured) return L10n.T("没有整理模型（只去口头禅）");
            var preset = Settings.Preset;
            return preset.Name + " · " + Settings.LlmModel + (preset.Id == "ollama" ? L10n.T("（本机）") : L10n.T("（你的 Key）"));
        }
    }

    public string ServiceSummary => Service.State switch
    {
        ServiceManager.Phase.Running => ServiceUp ? L10n.T("本地服务就绪") : (Messages.SpeechProblem(Speech) is { Length: > 0 } p ? p : L10n.T("本地服务运行中")),
        ServiceManager.Phase.Starting => L10n.T("本地服务启动中…"),
        ServiceManager.Phase.Stopped => L10n.T("本地服务已停止"),
        _ => Service.Detail,
    };

    // ---- lifecycle

    public void Start(bool autostart)
    {
        if (started) return;
        started = true;
        _ = Updates.AutoCheck();
        Microsoft.Win32.SystemEvents.UserPreferenceChanged += SystemAppearanceChanged;
        Microsoft.Win32.SystemEvents.PowerModeChanged += PowerModeChanged;
        Microsoft.Win32.SystemEvents.SessionSwitch += SessionChanged;
        Log.Write("app.start", "version=" + typeof(AppHost).Assembly.GetName().Version);
        Service.Changed += () => app.Dispatcher.InvokeAsync(() =>
        {
            if (Service.State == ServiceManager.Phase.Running) _ = RefreshHealth();
            Raise();
        });
        Service.Start();

        hook.Tapped += () => app.Dispatcher.InvokeAsync(() => Toggle());
        hook.PasteLast += () => app.Dispatcher.InvokeAsync(() => _ = PasteLast());
        hook.CopyShortcut = Settings.PasteLastShortcut;
        hook.AssistantTapped += () => app.Dispatcher.InvokeAsync(() => ToggleAssistant());
        hook.TranslateTapped += () => app.Dispatcher.InvokeAsync(() => ToggleTranslate());
        hook.HarnessPressed += () => app.Dispatcher.InvokeAsync(() => _ = OpenHarness());
        hook.HarnessReleased += invoke => app.Dispatcher.InvokeAsync(() => _ = FinishHarness(invoke));
        hook.Escape += () => app.Dispatcher.InvokeAsync(Cancel);
        HotkeyReady = hook.Install();
        // 选中即翻译: the button and bubble next to a mouse selection. Nothing is inserted or recorded.
        selection = new SelectionTranslator(app.Dispatcher)
        {
            Enabled = () => !vault.Locked && Settings.SelectionTranslate && dictation.Phase == DictationPhase.Idle && !Settings.NeedsPractice,
            PreferredTarget = () => Settings.SelectionTranslateTarget is { Length: > 0 } target ? target : Settings.TranslateTarget,
            Translate = async (text, target, cancellation) =>
            {
                if (ActiveRoute is not { } route) return null;
                var result = await Client.PolishAsync(text, Settings.Language, "prompt", route, target, Settings.VariantsHeader,
                    cancellation, translatePrompt: AppPaths.ReadTranslationPrompt(), formulaFormat: Settings.NormalizedFormulaFormat,
                    llmBackups: BackupRoutes);
                // A failed translation comes back as the original text: report it instead of showing it.
                return result.Fallback ? null : result.InsertableText;
            },
        };
        selection.Install();
        if (HotkeyReady != true) Hint = L10n.T("无法注册快捷键，请用托盘菜单听写");

        tray = new Tray(this);
        JumpList.Update(Settings.Strength);
        healthTimer = new DispatcherTimer { Interval = HealthPolling.Busy };
        healthTimer.Tick += async (_, _) => await RefreshHealth();
        healthTimer.Start();

        // The 登录启动 switch shows what Windows will do at login, also after a change in Task Manager.
        if (Autostart.Check() is bool startsWithWindows && startsWithWindows != Settings.LaunchAtLogin)
        {
            Settings.LaunchAtLogin = startsWithWindows;
            SaveSettings();
        }
        if (!Settings.NeedsPractice && (!Settings.OnboardingDone || !autostart)) ShowWindow(MainWindow.Page.Home);
        if (!Settings.OnboardingDone) ShowOnboarding();
        UpdateIdleBar();
    }

    public async void Quit()
    {
        if (quitting) return;
        quitting = true;
        Microsoft.Win32.SystemEvents.UserPreferenceChanged -= SystemAppearanceChanged;
        Microsoft.Win32.SystemEvents.PowerModeChanged -= PowerModeChanged;
        Microsoft.Win32.SystemEvents.SessionSwitch -= SessionChanged;
        PruneAudio();
        CancelHarness();
        idleBar?.Hide();
        advisor.Dispose();
        if (window is not null) await window.StopMeeting();
        onboarding?.Close();
        Cancel();
        dictation.DropBeta();
        healthTimer?.Stop();
        dictation.Shutdown();
        hook.Dispose();
        selection?.Dispose();
        Service.Stop();
        tray?.Dispose();
        app.Shutdown();
    }

    public void ShowWindow(MainWindow.Page page)
    {
        if (Settings.NeedsPractice && page != MainWindow.Page.Settings) { ShowOnboarding(); return; }
        window ??= new MainWindow(this);
        _ = RefreshHealth();
        window.ShowPage(page);
        window.Show();
        if (window.WindowState == WindowState.Minimized) window.WindowState = WindowState.Normal;
        window.Activate();
        _ = Updates.AutoCheck();
    }

    private void Raise()
    {
        if (Phase != DictationPhase.Idle && (harnessHeld || harnessDelivery is not null)) CancelHarness();
        UpdateIdleBar();
        Changed?.Invoke();
    }
    /// <summary>Asleep, the regular check did not run: drop the retry recordings that expired meanwhile.</summary>
    private void PowerModeChanged(object sender, Microsoft.Win32.PowerModeChangedEventArgs e)
    {
        if (e.Mode == Microsoft.Win32.PowerModes.Resume) app.Dispatcher.InvokeAsync(() => { if (!quitting) PruneAudio(); });
    }

    public bool PrivacyLocked => vault.Locked;

    public async Task UnlockVault()
    {
        if (!vault.Locked || vault.Verifying || quitting) return;
        if (window is null || !window.IsVisible) ShowWindow(MainWindow.Page.Settings);
        var current = window;
        if (current is null) return;
        current.Activate();
        var owner = new System.Windows.Interop.WindowInteropHelper(current).EnsureHandle();
        var result = await vault.UnlockAsync(owner, L10n.T("解锁 TypeLeast 的历史记录和 API Key。"));
        if (quitting) return;
        History.SetPrivacyLock(vault.Locked);
        History.ApplyRetention(Settings.HistoryRetention);
        if (!vault.Locked) { SeedActivity(); PruneAudio(); }
        current.RefreshPrivacy();
        SetHint(result switch
        {
            WindowsHelloVault.UnlockResult.DpapiFallback => L10n.T("此电脑尚未配置 Windows Hello，已使用当前 Windows 用户保护。"),
            WindowsHelloVault.UnlockResult.Rejected => L10n.T("历史记录和 API Key 仍处于锁定状态。"),
            _ => L10n.T("已解锁"),
        });
    }

    public void LockVault()
    {
        if (!Settings.WindowsHelloLock) return;
        vault.Lock();
        CancelHarness();
        selection?.Hide();
        if (Phase != DictationPhase.Idle) Cancel();
        dictation.DropCancelled();
        advisor.Reset();
        History.SetPrivacyLock(true);
        if (window is not null) { _ = window.StopMeeting(); window.RefreshPrivacy(); }
        Raise();
    }

    private void SeedActivity() => Activity.SeedIfNeeded(History.Entries.Where(entry => entry.Text.Length > 0)
        .Select(entry => (entry.Time.LocalDateTime, ActivityLog.CountWords(entry.Text))));

    private void SessionChanged(object sender, Microsoft.Win32.SessionSwitchEventArgs e)
    {
        if (e.Reason == Microsoft.Win32.SessionSwitchReason.SessionLock)
            app.Dispatcher.InvokeAsync(() => { if (!quitting) LockVault(); });
    }

    private void SystemAppearanceChanged(object sender, Microsoft.Win32.UserPreferenceChangedEventArgs e)
        => app.Dispatcher.InvokeAsync(() => { if (!quitting && Settings.Appearance == "system") ApplyAppearance(); });
    private void ApplyAppearance()
    {
        if (window is null) Theme.Apply(Settings.Appearance);
        else window.ApplyAppearance(Settings.Appearance);
    }

    private void UpdateIdleBar()
    {
        if (!started || quitting) return;
        if (!Settings.NeedsPractice && Settings.ShowIdleBar && Phase == DictationPhase.Idle && !bar.IsVisible)
        { idleBar ??= new IdleBar(this); if (!idleBar.IsVisible) idleBar.Show(); }
        else idleBar?.Hide();
    }
    public bool CompleteOnboarding(bool practiced)
    {
        var previous=Settings.OnboardingDone;var gate=Settings.PracticeGateRequired;
        Settings.OnboardingDone=true;Settings.PracticeGateRequired=false;
        if(!SaveSettings()){Settings.OnboardingDone=previous;Settings.PracticeGateRequired=gate;return false;}
        ShowWindow(MainWindow.Page.Home);return true;
    }

    /// <summary>The onboarding's 拆解一段示例提示词: opens 提示词模式 on a sample prompt.</summary>
    public Task BreakdownSample() => dictation.StartBreakdown(L10n.T("你是一名资深产品经理。请为一款面向大学生的记账 App 写一份需求文档，包含目标用户、核心功能、首版范围和成功指标。语气专业但易读，控制在 1500 字以内。"));

    public void ShowOnboarding()
    {
        if (onboarding is null) { onboarding = new Onboarding(this); onboarding.Closed += (_, _) => onboarding = null; }
        onboarding.Show(); onboarding.Activate();
    }

    public bool SaveSettings()
    {
        try { Settings.Save(settingsPath); savedSettingsJson = System.Text.Json.JsonSerializer.Serialize(Settings, Json.Options); }
        catch (Exception e) {
            var restored = System.Text.Json.JsonSerializer.Deserialize<AppSettings>(savedSettingsJson, Json.Options)!;
            foreach (var property in typeof(AppSettings).GetProperties().Where(p => p.SetMethod?.IsPublic == true && !p.IsDefined(typeof(System.Text.Json.Serialization.JsonIgnoreAttribute), true))) property.SetValue(Settings, property.GetValue(restored));
            SettingsSaveError = L10n.T("设置未保存。请检查文件权限和磁盘空间。");
            Log.Write("settings.save.fail", e.GetType().Name); SetHint(L10n.T("设置未保存。请检查文件权限和磁盘空间。"));
            SettingsReverted?.Invoke(); return false; }
        SettingsSaveError = null;
        vault.SetEnabled(Settings.WindowsHelloLock);
        if (vault.Locked) CancelHarness();
        History.SetPrivacyLock(vault.Locked);
        ApplyAppearance();
        if (window is not null) window.ShowInTaskbar = Settings.ShowInTaskbar;
        hook.CopyShortcut = Settings.PasteLastShortcut;
        hook.SetKey(Settings.Hotkey);
        if (Settings.AssistantHotkey == Settings.Hotkey || Settings.AssistantHotkey == Settings.TranslateHotkey) Settings.AssistantHotkey = null;
        hook.SetAssistantKey(Settings.AssistantHotkey);
        hook.SetTranslateKey(Settings.TranslateHotkey);
        hook.SetHarnessModifier(Settings.HarnessModifier);
        Service.NodePathOverride = Settings.NodePath;
        Service.ModelMirror = Settings.ModelMirror;
        History.ApplyRetention(Settings.HistoryRetention); PruneAudio();
        Raise(); return true;
    }

    public void SetHint(string text)
    {
        Hint = text;
        Raise();
    }

    // ---- health and the service

    public async Task RefreshHealth()
    {
        if (refreshing || quitting) return;
        // Retry recordings live 24 hours; this runs at least every 30 seconds.
        if (Settings.KeepAudio24h) PruneAudio();
        if (DateTime.UtcNow - lastHousekeeping >= HealthPolling.Housekeeping)
        {
            lastHousekeeping = DateTime.UtcNow;
            History.ApplyRetention(Settings.HistoryRetention); PruneAudio();
        }
        refreshing = true;
        try
        {
            Health = await Client.HealthAsync();
            try { SpeechCatalog = await Client.GetSpeechModelsAsync(); } catch (ServiceException) { SpeechCatalog = null; }
        }
        catch (ServiceException)
        {
            Health = null;
        }
        finally { refreshing = false; }
        if (healthTimer is not null)
            healthTimer.Interval = SpeechCatalog?.RuntimeAccel?.Operation?.Running == true || SwitchingSpeechRuntime
                ? HealthPolling.Busy : HealthPolling.Interval(Health is not null, Health?.Speech?.Phase, SpeechCatalog?.Operation?.Phase);
        Raise();
    }

    public void RestartService()
    {
        Cancel();
        dictation.DropBeta();
        Health = null;
        Service.NodePathOverride = Settings.NodePath;
        Service.ModelMirror = Settings.ModelMirror;
        Service.Restart();
        SetHint(L10n.T("正在重启本地服务…"));
    }

    public Task DownloadModels()
    {
        ShowWindow(MainWindow.Page.Settings);
        window?.Open(SettingsGuide.Entries[3]);
        return Task.CompletedTask;
    }

    /// <summary>Download again after a failure: the model whose download failed, else the default one.</summary>
    public Task RetryModelDownload() =>
        (Speech?.Operation ?? SpeechCatalog?.Operation) is { Phase: "error" } op ? ManageSpeechModel(op.ModelId, download: true) : DownloadModels();

    public async Task ManageSpeechModel(string id, bool download = false, bool cancel = false)
    {
        if (!cancel && Phase != DictationPhase.Idle) return;
        try { await Client.SpeechModelActionAsync(id, download, cancel, Settings.ModelMirror); await RefreshHealth(); }
        catch (ServiceException) { SetHint(L10n.T("模型操作失败，请重试。当前模型保留。")); }
    }

    public async Task RefreshHarnessItems()
    {
        try
        {
            var reply = await Client.AgentLibraryAsync(new { action = "list", surface = "wheel" });
            if (reply.Error is null) harnessItems = reply.Items;
        }
        catch (ServiceException) { }
    }

    private async Task OpenHarness()
    {
        if (onboarding?.DemoShortcut(OnboardingDemoPanel.Shortcut.Skill) == true) return;
        if (harnessHeld) return;
        CancelHarness();
        harnessTarget = Native.GetForegroundWindow();
        Native.GetWindowThreadProcessId(harnessTarget, out harnessTargetProcess);
        if (!HarnessTargetIsCurrent(harnessTarget, harnessTargetProcess) || FieldContextReader.Blocked(harnessTarget)) return;
        harnessHeld = true;
        var generation = harnessGeneration;
        if (harnessItems is null) await RefreshHarnessItems();
        if (generation != harnessGeneration || !harnessHeld || harnessItems is null
            || !HarnessTargetIsCurrent(harnessTarget, harnessTargetProcess)) return;
        harnessWheel = new HarnessWheel(harnessItems);
        harnessWheel.ItemClicked += () => _ = FinishHarness(true);
        harnessWheel.Open();
    }

    private async Task FinishHarness(bool invoke)
    {
        if (!invoke) { CancelHarness(); return; }
        harnessHeld = false;
        var wheel = harnessWheel;
        harnessWheel = null;
        if (wheel is null) return;
        var item = wheel.Finish();
        var target = harnessTarget;
        var process = harnessTargetProcess;
        if (item is null || !HarnessTargetIsCurrent(target, process)) return;
        using var delivery = new CancellationTokenSource();
        harnessDelivery = delivery;
        try
        {
            var reply = await Client.AgentLibraryAsync(new { action = "invoke", items = new[] { item.Id } }, delivery.Token);
            if (!HarnessTargetIsCurrent(target, process)) return;
            if (reply.Text is { Length: > 0 } text)
            {
                // A click commits and closes immediately. Wait to synthesize Ctrl+V
                // until the held shortcut modifier cannot turn it into Alt+Ctrl+V.
                if (Settings.HarnessModifier is { } modifier)
                {
                    int key = TapDetector.VirtualKey(modifier);
                    while ((Native.GetAsyncKeyState(key) & 0x8000) != 0)
                    {
                        if (!HarnessTargetIsCurrent(target, process)) return;
                        await Task.Delay(20, delivery.Token);
                    }
                }
                var safeFocus = await Task.Run(() => FieldContextReader.AllowsHarnessPaste(target), delivery.Token)
                    .WaitAsync(TimeSpan.FromSeconds(1), delivery.Token);
                if (!safeFocus || !HarnessTargetIsCurrent(target, process)) return;
                var textToPaste = TerminalGuard.SafeText(text, Shell.ProcessName(target));
                await Paster.PasteAsync(textToPaste, target, restoreClipboard: true, ct: delivery.Token, allowClipboardFallback: false);
            }
            else
            {
                var message = L10n.T("无法调用所选条目。");
                SetHint(message);
                bar.ShowResult(message, warning: true);
            }
        }
        catch (OperationCanceledException) when (delivery.IsCancellationRequested) { }
        catch (TimeoutException) { }
        catch (ServiceException)
        {
            var message = L10n.T("无法调用所选条目。");
            SetHint(message);
            bar.ShowResult(message, warning: true);
        }
        finally { if (ReferenceEquals(harnessDelivery, delivery)) harnessDelivery = null; }
    }

    private bool HarnessTargetIsCurrent(IntPtr target, uint process)
    {
        if (quitting || vault.Locked || Phase != DictationPhase.Idle || Settings.NeedsPractice || !ServiceUp
            || target == IntPtr.Zero || process == 0 || process == (uint)Environment.ProcessId
            || Native.GetForegroundWindow() != target) return false;
        Native.GetWindowThreadProcessId(target, out var current);
        return current == process;
    }

    private void CancelHarness()
    {
        harnessGeneration++;
        harnessHeld = false;
        var delivery = harnessDelivery;
        harnessDelivery = null;
        delivery?.Cancel();
        harnessWheel?.Close();
        harnessWheel = null;
    }

    public async Task ManageSpeechRuntime(string id, bool download = false, bool cancel = false, uint adapterIndex = 0)
    {
        if (!cancel && (Phase != DictationPhase.Idle || SwitchingSpeechRuntime)) return;
        if (!download && !cancel) { SwitchingSpeechRuntime = true; Raise(); }
        try
        {
            await Client.ManageAsrRuntimeAsync(id, download, cancel, Settings.RuntimeDownloadSource, adapterIndex: adapterIndex);
        }
        catch (ServiceException)
        {
            SetHint(L10n.T("无法完成语音加速操作，请重试。"));
        }
        finally
        {
            if (!download && !cancel) SwitchingSpeechRuntime = false;
            await RefreshHealth();
            Raise();
        }
    }

    private void PruneAudio()
    {
        try
        {
            if (vault.Locked) RetainedAudio.PruneExpired();
            else RetainedAudio.Prune(Settings.KeepAudio24h && Settings.HistoryRetention != "never"
                ? History.Entries.Select(e => e.AudioId).OfType<string>() : Array.Empty<string>());
        }
        catch (Exception e) when (e is System.IO.IOException or UnauthorizedAccessException) { SetHint(L10n.T("无法删除保留的录音。请检查文件权限。")); }
    }
    public void DeleteHistory(string id) { History.Remove(id); PruneAudio(); Raise(); }
    public bool AudioAvailable(HistoryEntry entry)
    {
        if (vault.Locked) return false;
        try { return Settings.KeepAudio24h && RetainedAudio.Available(entry.AudioId); }
        catch (System.IO.IOException) { return false; }
    }

    public bool CanRetry(HistoryEntry entry) => !vault.Locked && entry.Request is { Strength: not "promptbeta" } && (entry.PendingCleanup || entry.Raw.Length > 0 || AudioAvailable(entry));

    public void ExportHistoryJson()
    {
        if (vault.Locked) { _ = UnlockVault(); return; }
        var dialog = new Microsoft.Win32.SaveFileDialog
        {
            Title = L10n.T("导出历史为 JSON"),
            Filter = "JSON (*.json)|*.json",
            FileName = "typeleast-history-" + DateTime.Now.ToString("yyyy-MM-dd") + ".json",
        };
        if (dialog.ShowDialog(window) != true) return;
        try
        {
            var export = History.Entries.Select(e => new
            {
                e.Id,
                Time = e.Time.ToString("O"),
                e.Task,
                e.App,
                e.Text,
                e.Raw,
                e.Fallback,
                e.Reason,
                e.Seconds,
                e.Inserted,
                e.Corrections,
                e.Intention,
            }).ToArray();
            var json = System.Text.Json.JsonSerializer.Serialize(export, Json.Options);
            System.IO.File.WriteAllText(dialog.FileName, json, System.Text.Encoding.UTF8);
            SetHint(L10n.T("已导出 {0} 条历史记录。", export.Length));
        }
        catch (Exception e) when (e is System.IO.IOException or UnauthorizedAccessException)
        {
            SetHint(L10n.T("导出历史失败，请检查文件权限。"));
        }
    }

    public bool StartMicrophoneTest() => onboarding?.PracticeBusy != true && dictation.StartMicrophoneTest();
    public void EndMicrophoneTest() => dictation.EndMicrophoneTest();
    public Task PasteLast() { if(onboarding?.PracticeActive==true || onboarding?.PracticeBusy==true)return Task.CompletedTask; if(Settings.NeedsPractice){ShowOnboarding();return Task.CompletedTask;}return dictation.PasteLast(); }
    public Task RetryHistory(HistoryEntry entry) { if(Settings.NeedsPractice){ShowOnboarding();return Task.CompletedTask;}return dictation.RetryHistory(entry); }
    public void Toggle() {
        if (vault.Locked) { _ = UnlockVault(); return; }
        if (window?.MeetingBusy == true) return;
        if (onboarding?.DemoShortcut(OnboardingDemoPanel.Shortcut.Dictation) == true) return;
        if(onboarding?.PracticeActive==true){onboarding.HandleShortcut();return;}
        if(Settings.NeedsPractice){ShowOnboarding();return;}dictation.Toggle();
    }
    public void ToggleTranslate() { if (vault.Locked) { _ = UnlockVault(); return; } if (onboarding?.DemoShortcut(OnboardingDemoPanel.Shortcut.Translation) == true) return; if(onboarding?.PracticeActive==true || onboarding?.PracticeBusy==true)return; if(Settings.NeedsPractice){ShowOnboarding();return;}_ = dictation.ToggleTranslate(); }
    public void ToggleAssistant() { if (vault.Locked) { _ = UnlockVault(); return; } if (onboarding?.DemoShortcut(OnboardingDemoPanel.Shortcut.Skill) == true) return; if(onboarding?.PracticeActive==true || onboarding?.PracticeBusy==true)return; if(Settings.NeedsPractice){ShowOnboarding();return;}dictation.ToggleAssistant(); }
    public void SetStrength(string code, bool announce = false) => dictation.SetStrength(code, announce);
    public void Cancel() { if(onboarding?.PracticeBusy==true)onboarding.CancelPractice();else dictation.Cancel(); }
    bool IDictationHost.Quitting => quitting;
    void IDictationHost.Changed() => Raise();
    void IDictationHost.PruneAudio() => PruneAudio();
    void IDictationHost.ShowSelectionTranslation(string text)
    {
        if (!vault.Locked && ActiveRoute is not null) selection?.ShowFromShortcut(text, Settings.TranslateTarget);
        else if (!vault.Locked) SetHint(L10n.T("请先配置可用的整理模型。"));
    }

    /// <summary>"删除全部历史": the per-day activity goes with it.</summary>
    public void ClearHistory()
    {
        History.Clear();
        if (History.LastError is not null) { SetHint(L10n.T("历史无法读写，文件已保留。请检查文件权限。")); return; }
        Activity.Clear();
        PruneAudio();
        Raise();
    }

    public void CopyLast()
    {
        if (History.Last is { } last) Paster.SetText(last.Text);
    }
}

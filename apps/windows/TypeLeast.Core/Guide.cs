namespace TypeLeast.Core;

public enum SettingsTab { General, Dictation, Translation, Personalization, Models, Harness }

/// <summary>Settings links for the home-page card and the setup guide. Page "" is the sidebar itself.</summary>
public static class SettingsGuide
{
    public sealed record Entry(string Title, string Place, string Page, SettingsTab Tab = SettingsTab.General);

    public static IReadOnlyList<Entry> Entries => new Entry[]
    {
        new(L10n.T("提示词模式"), L10n.T("侧栏"), ""),
        new(L10n.T("API Key"), L10n.T("设置 › 模型"), "settings", SettingsTab.Models),
        new(L10n.T("快捷键"), L10n.T("设置 › 听写"), "settings", SettingsTab.Dictation),
        new(L10n.T("语音模型"), L10n.T("设置 › 模型"), "settings", SettingsTab.Models),
        new(L10n.T("麦克风"), L10n.T("设置 › 通用"), "settings"),
    };
}

/// <summary>Speech models come from huggingface.co, which some networks block or slow down.</summary>
public static class ModelMirror
{
    public const string Suggested = "https://hf-mirror.com";

    /// <summary>A download that failed on the network (not a checksum or disk problem).</summary>
    public static bool NetworkFailure(SpeechStatus? speech) =>
        speech?.Operation is { Phase: "error", Error: "download-failed" }
        || speech is { Phase: "error", Error: { } error } && new[] { "could not reach", "was interrupted", " answered HTTP " }.Any(error.Contains);
}

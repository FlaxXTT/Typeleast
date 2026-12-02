namespace TypeLeast.Core;

/// <summary>
/// Where TypeLeast keeps its files on Windows, the same folders the service uses
/// (service/lib/paths.js): state in %APPDATA%\TypeLeast, models in
/// %LOCALAPPDATA%\TypeLeast\models. TYPELEAST_HOME overrides the state folder.
/// </summary>
public static class AppPaths
{
    public static string StateDirectory(IDictionary<string, string?>? env = null)
    {
        var e = env ?? Environment();
        var over = Get(e, "TYPELEAST_HOME");
        if (over is not null) return over;
        var appData = Get(e, "APPDATA") ?? System.Environment.GetFolderPath(System.Environment.SpecialFolder.ApplicationData);
        return Path.Combine(appData, "TypeLeast");
    }

    /// <summary>Settings and history of the app itself (the service has its own files beside them).</summary>
    public static string AppSettingsFile(string? stateDir = null) => Path.Combine(stateDir ?? StateDirectory(), "app-settings.json");
    public static string AppHistoryDatabaseFile(string? stateDir = null) => Path.Combine(stateDir ?? StateDirectory(), "app-history.sqlite");
    public static string AppHistoryFile(string? stateDir = null) => Path.Combine(stateDir ?? StateDirectory(), "app-history.json");
    public static string AppActivityFile(string? stateDir = null) => Path.Combine(stateDir ?? StateDirectory(), "app-activity.json");
    public static string LogFile(string? stateDir = null) => Path.Combine(stateDir ?? StateDirectory(), "typeleast-app.log");
    public const string TranslationPromptName = "translation-prompt.md";

    public static string? ReadTranslationPrompt()
    {
        try
        {
            var file = new FileInfo(Path.Combine(StateDirectory(), TranslationPromptName));
            if (!file.Exists || file.Length > 32_000 || file.Attributes.HasFlag(FileAttributes.ReparsePoint)) return null;
            var prompt = File.ReadAllText(file.FullName).Trim();
            return prompt.Length is > 0 and <= 8000 ? prompt : null;
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { return null; }
    }

    private static string? Get(IDictionary<string, string?> env, string key) =>
        env.TryGetValue(key, out var v) && !string.IsNullOrWhiteSpace(v) ? v.Trim() : null;

    public static IDictionary<string, string?> Environment()
    {
        var map = new Dictionary<string, string?>(StringComparer.OrdinalIgnoreCase);
        foreach (System.Collections.DictionaryEntry entry in System.Environment.GetEnvironmentVariables())
            map[(string)entry.Key] = entry.Value as string;
        return map;
    }
}

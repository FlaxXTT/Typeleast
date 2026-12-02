using System.Text.Json;
using System.Text.Json.Nodes;

namespace TypeLeast.Core;

public static class ServiceReviewSetting
{
    private const string Key = "deepSeekIntentReview";

    private static JsonObject Load(string path)
    {
        try { return JsonNode.Parse(File.ReadAllText(path)) as JsonObject ?? throw new JsonException(); }
        catch (FileNotFoundException) { return new JsonObject(); }
        catch (DirectoryNotFoundException) { return new JsonObject(); }
    }

    public static bool Read(string? stateDir = null) =>
        Load(Path.Combine(stateDir ?? AppPaths.StateDirectory(), "config.json"))[Key]?.GetValue<bool>() ?? false;

    public static void Save(bool enabled, string? stateDir = null)
    {
        var dir = stateDir ?? AppPaths.StateDirectory();
        var path = Path.Combine(dir, "config.json");
        var config = Load(path);
        config[Key] = enabled;
        Directory.CreateDirectory(dir);
        var temporary = Path.Combine(dir, Path.GetRandomFileName());
        try
        {
            File.WriteAllText(temporary, config.ToJsonString());
            File.Move(temporary, path, overwrite: true);
        }
        finally { File.Delete(temporary); }
    }

    public static bool IsConfigError(Exception error) =>
        error is IOException or UnauthorizedAccessException or JsonException or InvalidOperationException or FormatException;
}

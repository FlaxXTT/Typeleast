using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;
using TypeLeast.Core;

namespace TypeLeast;

/// <summary>
/// Read-only headless diagnostic entry point (`TypeLeast.exe --agent-check &lt;probe&gt;`).
/// Emits structured JSON without ever exposing API keys, Bearer tokens, or History contents.
/// </summary>
internal static class AgentDiagnostics
{
    public const string Argument = "--agent-check";

    public static bool TryRun(string[] args, out int exitCode)
    {
        var idx = Array.IndexOf(args, Argument);
        if (idx < 0) { exitCode = 0; return false; }
        var probe = idx + 1 < args.Length ? args[idx + 1] : "status";
        var text = Option(args, "--text");
        var wavPath = Option(args, "--wav");
        try
        {
            exitCode = RunAsync(probe, text, wavPath).GetAwaiter().GetResult();
        }
        catch (Exception e)
        {
            Console.WriteLine(JsonSerializer.Serialize(new
            {
                ok = false,
                probe,
                error = e.GetType().Name,
                message = e is ServiceException se ? se.Code ?? se.Kind.ToString() : "diagnostic-failed",
            }));
            exitCode = 1;
        }
        return true;
    }

    private static string? Option(string[] args, string flag)
    {
        var idx = Array.IndexOf(args, flag);
        return idx >= 0 && idx + 1 < args.Length ? args[idx + 1] : null;
    }

    private static async Task<int> RunAsync(string probe, string? text, string? wavPath)
    {
        var settingsPath = AppPaths.AppSettingsFile();
        var settings = AppSettings.Load(settingsPath);
        var version = typeof(AgentDiagnostics).Assembly.GetName().Version?.ToString(3) ?? "0";
        var client = new ServiceClient();
        var manager = new ServiceManager(client)
        {
            NodePathOverride = settings.NodePath,
            ModelMirror = settings.ModelMirror,
        };
        using var cts = new CancellationTokenSource(TimeSpan.FromSeconds(45));
        try
        {
            manager.Start();
            var deadline = DateTime.UtcNow.AddSeconds(18);
            while (manager.State is ServiceManager.Phase.Stopped or ServiceManager.Phase.Starting && DateTime.UtcNow < deadline)
                await Task.Delay(120, cts.Token).ConfigureAwait(false);
            var health = manager.State == ServiceManager.Phase.Running ? await client.HealthAsync(cts.Token).ConfigureAwait(false) : null;

            object payload = probe switch
            {
                "health" or "status" => new
                {
                    ok = health?.Service == "typeleast",
                    probe,
                    version,
                    os = Environment.OSVersion.VersionString,
                    serviceState = manager.State.ToString(),
                    serviceReady = health?.Service == "typeleast",
                    speechPhase = health?.Speech?.Phase,
                    speechModel = health?.Speech?.ModelId,
                    onlineProvider = settings.OnlineSpeechProvider.ToString(),
                    llmPreset = settings.LlmPresetId,
                    llmModel = settings.LlmModel,
                    maxSeconds = AudioRecorder.MaxSeconds,
                    formulaFormat = settings.NormalizedFormulaFormat,
                    automaticProviderFallback = settings.AutomaticProviderFallback,
                    windowsHelloLock = settings.WindowsHelloLock,
                    keepAudio24h = settings.KeepAudio24h,
                    credentialsNote = "omitted",
                },
                "test-skills" => await ProbeSkills(client, cts.Token).ConfigureAwait(false),
                "test-polish" or "test-refine" => await ProbePolish(client, settings, probe == "test-refine" ? "refine" : "dictation", text ?? "我今天想测试一下语音整理功能", cts.Token).ConfigureAwait(false),
                "test-wav" => await ProbeWav(client, settings, wavPath, cts.Token).ConfigureAwait(false),
                _ => new { ok = false, probe, error = "unknown-probe", supported = new[] { "health", "status", "test-skills", "test-polish", "test-refine", "test-wav" } },
            };
            Console.WriteLine(JsonSerializer.Serialize(payload, new JsonSerializerOptions { WriteIndented = true }));
            return payload.GetType().GetProperty("ok")?.GetValue(payload) is true ? 0 : 1;
        }
        finally
        {
            manager.Stop();
        }
    }

    private static async Task<object> ProbeSkills(ServiceClient client, CancellationToken ct)
    {
        var reply = await client.AgentLibraryAsync(new { action = "list", surface = "wheel" }, ct).ConfigureAwait(false);
        var items = reply.Items ?? new List<AgentLibraryItem>();
        return new
        {
            ok = reply.Error is null,
            probe = "test-skills",
            totalItems = items.Count,
            skills = items.Count(i => i.Kind == "skill"),
            mcps = items.Count(i => i.Kind == "mcp"),
            hasReframe = items.Any(i => i.Id == "builtin:reframe" || i.Name.Contains("reframe", StringComparison.OrdinalIgnoreCase)),
            brokenReferences = items.Count(i => i.IsBrokenReference),
            error = reply.Error,
        };
    }

    private static async Task<object> ProbePolish(ServiceClient client, AppSettings settings, string task, string text, CancellationToken ct)
    {
        var result = await client.PolishAsync(text, settings.Language, "prompt", null, null, settings.VariantsHeader,
            ct, formulaFormat: settings.NormalizedFormulaFormat, task: task).ConfigureAwait(false);
        return new
        {
            ok = true,
            probe = task == "refine" ? "test-refine" : "test-polish",
            task,
            fallback = result.Fallback,
            fallbackReason = DiagnosticEvent.SafeReason(result.FallbackReason),
            inputChars = text.Length,
            outputChars = result.Text.Length,
            credentialsNote = "no-key-sent-in-headless-probe",
        };
    }

    private static async Task<object> ProbeWav(ServiceClient client, AppSettings settings, string? wavPath, CancellationToken ct)
    {
        if (string.IsNullOrWhiteSpace(wavPath) || !File.Exists(wavPath))
            return new { ok = false, probe = "test-wav", error = "wav-not-found" };
        var wav = await File.ReadAllBytesAsync(wavPath, ct).ConfigureAwait(false);
        if (!Wav.IsCanonical(wav))
            return new { ok = false, probe = "test-wav", error = "asr-invalid-audio" };
        var result = await client.DictateAsync(wav, settings.Language, "agent-check", "off", null, ct: ct).ConfigureAwait(false);
        return new
        {
            ok = true,
            probe = "test-wav",
            bytes = wav.Length,
            seconds = Math.Round(Wav.Seconds(wav.Length - Wav.HeaderBytes), 2),
            rawChars = result.Raw.Length,
            transcribeMs = result.Ms?.Transcribe,
        };
    }
}

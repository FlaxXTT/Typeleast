using System.Buffers.Binary;
using System.Diagnostics;
using System.Net;
using System.Net.NetworkInformation;
using System.Net.WebSockets;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace TypeLeast.Core;

public enum OnlineASRProvider { Local, Doubao, FunASR }

public sealed record OnlineASRConfiguration(OnlineASRProvider Provider, string ApiKey, string Workspace = "",
    string Hotwords = "", bool Smoothing = true, string HotwordTable = "", string ReplacementTable = "", string Scene = "")
{
    public static string Account(OnlineASRProvider provider) => provider == OnlineASRProvider.Doubao ? "asr.doubao" : "asr.funasr";
}

public sealed class OnlineASRException(string code) : Exception(code)
{
    public string Code { get; } = code;
}

/// <summary>Authenticated, bounded, direct WebSocket connections to the selected ASR provider.</summary>
public static class OnlineASR
{
    private const int PacketBytes = 3200;
    private const int MaxResponse = 2 * 1024 * 1024;
    private static readonly HttpMessageInvoker Transport = new(new SocketsHttpHandler { AllowAutoRedirect = false });

    public static async Task<int> TestAsync(OnlineASRConfiguration config, CancellationToken ct = default)
    {
        var clock = Stopwatch.StartNew();
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(ct);
        timeout.CancelAfter(TimeSpan.FromSeconds(10));
        using var socket = await Connect(config, timeout.Token).ConfigureAwait(false);
        if (config.Provider == OnlineASRProvider.Doubao)
        {
            var first = await StartDoubao(socket, config, "auto", timeout.Token).ConfigureAwait(false);
            if (first.Last) throw Error("asr-invalid-response");
        }
        else await StartFunASR(socket, "auto", timeout.Token).ConfigureAwait(false);
        return (int)clock.ElapsedMilliseconds;
    }

    public const int DoubaoSegmentBytes = 150 * Wav.BytesPerSecond;
    public static int[] DefaultRetryDelaysMs { get; } = [400, 800, 1500, 2500];

    public static bool IsNetworkAvailable()
    {
        try { return NetworkInterface.GetIsNetworkAvailable(); }
        catch { return true; }
    }

    public static string ClassifyError(string? code, bool isOffline = false)
    {
        if (isOffline && code is "asr-network" or "asr-timeout" or "offline") return "offline";
        return string.IsNullOrWhiteSpace(code) ? "asr-network" : code;
    }

    public static bool IsRetryableCode(string? code) =>
        code is "asr-network" or "asr-timeout" or "offline";

    /// <summary>Splits a PCM byte length into bounded segments so long Doubao recordings stay under server session caps.</summary>
    public static List<(int Offset, int Length)> SegmentRanges(int pcmLength, int segmentBytes = DoubaoSegmentBytes)
    {
        var result = new List<(int, int)>();
        if (pcmLength <= 0) return result;
        var step = Math.Max(Wav.BytesPerSecond, segmentBytes - segmentBytes % 2);
        for (var offset = 0; offset < pcmLength; offset += step)
            result.Add((offset, Math.Min(step, pcmLength - offset)));
        return result;
    }

    /// <summary>Joins transcript segments with a space only between non-empty ASCII word boundaries.</summary>
    public static string JoinSegments(IEnumerable<string> segments)
    {
        var parts = segments.Select(s => s.Trim()).Where(s => s.Length > 0).ToList();
        if (parts.Count == 0) return "";
        var output = parts[0];
        for (var i = 1; i < parts.Count; i++)
        {
            var prev = output[^1];
            var next = parts[i][0];
            var needsSpace = char.IsAsciiLetterOrDigit(prev) && char.IsAsciiLetterOrDigit(next);
            output += (needsSpace ? " " : "") + parts[i];
        }
        return output;
    }

    /// <summary>Retries transient ASR errors with bounded backoff; exits fast when the OS reports offline.</summary>
    public static async Task<T> RetryAsync<T>(
        Func<Task<T>> initial,
        Func<Task<T>> replay,
        CancellationToken ct,
        int maxRetries = 4,
        int[]? retryDelaysMs = null,
        Func<bool>? networkAvailable = null,
        Action<int, int, string>? onRetry = null)
    {
        ct.ThrowIfCancellationRequested();
        var delays = retryDelaysMs ?? DefaultRetryDelaysMs;
        var checkNet = networkAvailable ?? IsNetworkAvailable;
        var attempt = 0;
        while (true)
        {
            try
            {
                return await (attempt == 0 ? initial() : replay()).ConfigureAwait(false);
            }
            catch (OnlineASRException e)
            {
                ct.ThrowIfCancellationRequested();
                var offline = !checkNet();
                var code = ClassifyError(e.Code, offline);
                var effectiveLimit = code == "offline" ? Math.Min(Math.Max(0, maxRetries), 2) : Math.Max(0, maxRetries);
                if (!IsRetryableCode(code) || attempt >= effectiveLimit)
                    throw code == e.Code ? e : Error(code);
                attempt++;
                onRetry?.Invoke(attempt, effectiveLimit, code);
                if (delays.Length > 0)
                {
                    var delay = delays[Math.Min(attempt - 1, delays.Length - 1)];
                    if (delay > 0) await Task.Delay(delay, ct).ConfigureAwait(false);
                }
            }
        }
    }

    public static async Task<string> TranscribeAsync(byte[] wav, string language, OnlineASRConfiguration config, CancellationToken ct)
    {
        if (!Wav.IsCanonical(wav)) throw Error("asr-invalid-audio");
        var pcmLength = wav.Length - Wav.HeaderBytes;
        if (config.Provider == OnlineASRProvider.Doubao && pcmLength > DoubaoSegmentBytes)
        {
            var texts = new List<string>();
            foreach (var (offset, length) in SegmentRanges(pcmLength, DoubaoSegmentBytes))
            {
                var seconds = Math.Clamp(Wav.Seconds(length) + 35, 40, 215);
                var text = await Recognize(SlicePackets(wav, Wav.HeaderBytes + offset, length), language, config,
                    TimeSpan.FromSeconds(seconds), ct).ConfigureAwait(false);
                if (!string.IsNullOrWhiteSpace(text)) texts.Add(text);
            }
            return JoinSegments(texts);
        }
        return await Recognize(BufferedPackets(wav), language, config,
            TimeSpan.FromSeconds(Math.Clamp(Wav.Seconds(pcmLength) + 35, 40, 1835)), ct).ConfigureAwait(false);
    }

    private static async IAsyncEnumerable<(ReadOnlyMemory<byte> Audio, bool Last)> SlicePackets(byte[] wav, int start, int totalLength)
    {
        await Task.CompletedTask.ConfigureAwait(false);
        var end = start + totalLength;
        for (var offset = start; offset < end; offset += PacketBytes)
        {
            var length = Math.Min(PacketBytes, end - offset);
            yield return (wav.AsMemory(offset, length), offset + length == end);
        }
    }

    /// <summary>Accepts canonical PCM packets from either a stored recording or an active capture.</summary>
    public static async Task<string> Recognize(IAsyncEnumerable<(ReadOnlyMemory<byte> Audio, bool Last)> packets, string language,
        OnlineASRConfiguration config, TimeSpan deadline, CancellationToken ct)
    {
        using var operation = CancellationTokenSource.CreateLinkedTokenSource(ct);
        operation.CancelAfter(deadline);
        var signal = operation.Token;
        try
        {
            using var socket = await Connect(config, signal).ConfigureAwait(false);
            Task<string> output;
            Task input;
            if (config.Provider == OnlineASRProvider.Doubao)
            {
                var first = await StartDoubao(socket, config, language, signal).ConfigureAwait(false);
                if (first.Last) return first.Text ?? "";
                input = SendDoubao(socket, packets, signal);
                output = ReadDoubao(socket, first.Text, signal);
            }
            else
            {
                var id = await StartFunASR(socket, language, signal).ConfigureAwait(false);
                input = SendFunASR(socket, id, packets, signal);
                output = ReadFunASR(socket, id, signal);
            }
            var firstDone = await Task.WhenAny(input, output).ConfigureAwait(false);
            if (firstDone == input)
            {
                try { await input.ConfigureAwait(false); }
                catch
                {
                    operation.Cancel();
                    try { await output.ConfigureAwait(false); } catch { }
                    throw;
                }
                return await output.ConfigureAwait(false);
            }
            try { return await output.ConfigureAwait(false); }
            finally
            {
                operation.Cancel();
                try { await input.ConfigureAwait(false); } catch { }
            }
        }
        catch (OperationCanceledException) when (!ct.IsCancellationRequested) { throw Error("asr-timeout"); }
        catch (WebSocketException) { ct.ThrowIfCancellationRequested(); throw Error("asr-network"); }
        catch (HttpRequestException) { ct.ThrowIfCancellationRequested(); throw Error("asr-network"); }
        catch (JsonException) { throw Error("asr-invalid-response"); }
    }

    private static async IAsyncEnumerable<(ReadOnlyMemory<byte> Audio, bool Last)> BufferedPackets(byte[] wav)
    {
        await Task.CompletedTask.ConfigureAwait(false);
        for (var offset = 44; offset < wav.Length; offset += PacketBytes)
        {
            var length = Math.Min(PacketBytes, wav.Length - offset);
            yield return (wav.AsMemory(offset, length), offset + length == wav.Length);
        }
    }

    private static async Task<ClientWebSocket> Connect(OnlineASRConfiguration config, CancellationToken ct)
    {
        var socket = new ClientWebSocket();
        try
        {
            var key = Key(config.ApiKey);
            Uri url;
            if (config.Provider == OnlineASRProvider.Doubao)
            {
                url = new Uri("wss://openspeech.bytedance.com/api/v3/sauc/bigmodel_nostream");
                var id = Guid.NewGuid().ToString();
                socket.Options.SetRequestHeader("X-Api-Key", key);
                socket.Options.SetRequestHeader("X-Api-Resource-Id", "volc.seedasr.sauc.duration");
                socket.Options.SetRequestHeader("X-Api-Request-Id", id);
                socket.Options.SetRequestHeader("X-Api-Connect-Id", id);
                socket.Options.SetRequestHeader("X-Api-Sequence", "-1");
            }
            else if (config.Provider == OnlineASRProvider.FunASR)
            {
                var workspace = config.Workspace.Trim().ToLowerInvariant();
                if (workspace.Length > 0 && !Regex.IsMatch(workspace, "^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$", RegexOptions.CultureInvariant))
                    throw Error("asr-invalid-workspace");
                var host = workspace.Length == 0 ? "dashscope.aliyuncs.com" : workspace + ".cn-beijing.maas.aliyuncs.com";
                url = new Uri("wss://" + host + "/api-ws/v1/inference");
                socket.Options.SetRequestHeader("Authorization", "Bearer " + key);
            }
            else throw Error("asr-invalid-provider");
            await socket.ConnectAsync(url, Transport, ct).ConfigureAwait(false);
            return socket;
        }
        catch { socket.Dispose(); throw; }
    }

    internal static string Key(string value)
    {
        var key = value.Trim();
        if (key.Length is < 1 or > 2048 || key.Any(c => c is < '!' or > '~')) throw Error("asr-missing-key");
        return key;
    }

    public static Dictionary<string, object> DoubaoRequest(OnlineASRConfiguration config, string language, bool meeting = false)
    {
        var options = new Dictionary<string, object>
        {
            ["model_name"] = "bigmodel", ["enable_itn"] = true, ["enable_punc"] = true,
            ["enable_ddc"] = config.Smoothing && language is "auto" or "zh" or "en",
        };
        if (meeting)
        {
            options["show_utterances"] = true;
            options["enable_speaker_info"] = true;
        }
        else options["result_type"] = "full";
        var corpus = new Dictionary<string, string>();
        var context = new Dictionary<string, object>();
        var words = Vocabulary.Hotwords(config.Hotwords);
        if (words.Length > 0) context["hotwords"] = words.Select(word => new { word }).ToArray();
        if (!meeting && !string.IsNullOrWhiteSpace(config.Scene))
        {
            context["context_type"] = "dialog_ctx";
            context["context_data"] = new[] { new { text = config.Scene.Trim() } };
        }
        if (context.Count > 0) corpus["context"] = JsonSerializer.Serialize(context);
        if (!string.IsNullOrWhiteSpace(config.HotwordTable)) corpus["boosting_table_id"] = config.HotwordTable.Trim();
        if (!string.IsNullOrWhiteSpace(config.ReplacementTable)) corpus["correct_table_id"] = config.ReplacementTable.Trim();
        if (corpus.Count > 0) options["corpus"] = corpus;
        return options;
    }

    private static async Task<(string? Text, bool Last)> StartDoubao(ClientWebSocket socket, OnlineASRConfiguration config, string language, CancellationToken ct)
    {
        var audio = new Dictionary<string, object> { ["format"] = "pcm", ["codec"] = "raw", ["rate"] = 16000, ["bits"] = 16, ["channel"] = 1 };
        var locale = language switch { "zh" => "zh-CN", "en" => "en-US", "yue" => "yue-CN", "ja" => "ja-JP", "ko" => "ko-KR", _ => null };
        if (locale is not null) audio["language"] = locale;
        var json = JsonSerializer.SerializeToUtf8Bytes(new { audio, request = DoubaoRequest(config, language) });
        await socket.SendAsync(Frame(0x10, 0x10, json).AsMemory(), WebSocketMessageType.Binary, true, ct).ConfigureAwait(false);
        return DoubaoFrame(await Receive(socket, ct).ConfigureAwait(false));
    }

    private static byte[] Frame(byte type, byte serialization, ReadOnlySpan<byte> payload)
    {
        var frame = new byte[8 + payload.Length];
        frame[0] = 0x11; frame[1] = type; frame[2] = serialization;
        BinaryPrimitives.WriteInt32BigEndian(frame.AsSpan(4, 4), payload.Length);
        payload.CopyTo(frame.AsSpan(8));
        return frame;
    }

    private static (string? Text, bool Last) DoubaoFrame(byte[] frame)
    {
        if (frame.Length < 8 || (frame[0] >> 4) != 1) throw Error("asr-invalid-response");
        var header = (frame[0] & 15) * 4;
        var type = frame[1] >> 4;
        var flags = frame[1] & 15;
        if (header < 4 || header > frame.Length - 4) throw Error("asr-invalid-response");
        if (type == 15) throw Error("asr-doubao-" + BinaryPrimitives.ReadUInt32BigEndian(frame.AsSpan(header)));
        var sizeOffset = header + ((flags & 1) != 0 ? 4 : 0);
        if (type != 9 || (frame[2] & 15) != 0 || sizeOffset > frame.Length - 4) throw Error("asr-invalid-response");
        var length = BinaryPrimitives.ReadInt32BigEndian(frame.AsSpan(sizeOffset, 4));
        if (length != frame.Length - sizeOffset - 4) throw Error("asr-invalid-response");
        if (length == 0) return (null, (flags & 2) != 0);
        using var document = JsonDocument.Parse(frame.AsMemory(sizeOffset + 4, length));
        return (String(Field(document.RootElement, "result"), "text"), (flags & 2) != 0);
    }

    private static async Task SendDoubao(ClientWebSocket socket, IAsyncEnumerable<(ReadOnlyMemory<byte> Audio, bool Last)> packets, CancellationToken ct)
    {
        await foreach (var packet in packets.WithCancellation(ct).ConfigureAwait(false))
        {
            var frame = Frame(packet.Last ? (byte)0x22 : (byte)0x20, 0, packet.Audio.Span);
            try { await socket.SendAsync(frame.AsMemory(), WebSocketMessageType.Binary, true, ct).ConfigureAwait(false); }
            finally { System.Security.Cryptography.CryptographicOperations.ZeroMemory(frame); }
        }
    }

    private static async Task<string> ReadDoubao(ClientWebSocket socket, string? initial, CancellationToken ct)
    {
        var text = initial ?? "";
        while (true)
        {
            var frame = DoubaoFrame(await Receive(socket, ct).ConfigureAwait(false));
            if (frame.Text is not null) text = frame.Text;
            if (frame.Last) return text.Trim();
        }
    }

    private static async Task<string> StartFunASR(ClientWebSocket socket, string language, CancellationToken ct)
    {
        var id = Guid.NewGuid().ToString();
        var parameters = new Dictionary<string, object>
        { ["format"] = "pcm", ["sample_rate"] = 16_000, ["disfluency_removal_enabled"] = true };
        if (language is "zh" or "en" or "ja" or "ko" or "yue") parameters["language_hints"] = new[] { language == "yue" ? "zh" : language };
        await Command(socket, "run-task", id, new { task_group = "audio", task = "asr", function = "recognition",
            model = "fun-asr-realtime", parameters, input = new { } }, ct).ConfigureAwait(false);
        using var reply = await Event(socket, id, ct).ConfigureAwait(false);
        if (String(Field(reply.RootElement, "header"), "event") != "task-started") throw Error("asr-invalid-response");
        return id;
    }

    private static async Task SendFunASR(ClientWebSocket socket, string id,
        IAsyncEnumerable<(ReadOnlyMemory<byte> Audio, bool Last)> packets, CancellationToken ct)
    {
        await foreach (var packet in packets.WithCancellation(ct).ConfigureAwait(false))
        {
            if (packet.Audio.Length > 0) await socket.SendAsync(packet.Audio, WebSocketMessageType.Binary, true, ct).ConfigureAwait(false);
            if (!packet.Last) await Task.Delay(20, ct).ConfigureAwait(false);
        }
        await Command(socket, "finish-task", id, new { input = new { } }, ct).ConfigureAwait(false);
    }

    private static async Task<string> ReadFunASR(ClientWebSocket socket, string id, CancellationToken ct)
    {
        var sentences = new SortedDictionary<int, string>();
        while (true)
        {
            using var message = await Event(socket, id, ct).ConfigureAwait(false);
            var type = String(Field(message.RootElement, "header"), "event");
            if (type == "task-finished") return string.Join(" ", sentences.Values);
            if (type != "result-generated") continue;
            var sentence = Field(Field(Field(message.RootElement, "payload"), "output"), "sentence");
            var terminal = Field(sentence, "sentence_end");
            if (Field(sentence, "heartbeat").ValueKind == JsonValueKind.True || terminal.ValueKind == JsonValueKind.False ||
                terminal.ValueKind != JsonValueKind.True && Field(sentence, "end_time").ValueKind != JsonValueKind.Number) continue;
            var index = Field(sentence, "sentence_id");
            if (index.ValueKind != JsonValueKind.Number) index = Field(sentence, "begin_time");
            if (index.ValueKind == JsonValueKind.Number && index.TryGetInt32(out var order) && String(sentence, "text") is { Length: > 0 } text)
                sentences[order] = text.Trim();
        }
    }

    private static async Task Command(ClientWebSocket socket, string action, string id, object payload, CancellationToken ct)
    {
        var data = JsonSerializer.SerializeToUtf8Bytes(new { header = new { action, task_id = id, streaming = "duplex" }, payload });
        await socket.SendAsync(data.AsMemory(), WebSocketMessageType.Text, true, ct).ConfigureAwait(false);
    }

    private static async Task<JsonDocument> Event(ClientWebSocket socket, string id, CancellationToken ct)
    {
        var document = JsonDocument.Parse(await Receive(socket, ct).ConfigureAwait(false));
        var header = Field(document.RootElement, "header");
        var valid = string.Equals(String(header, "task_id"), id, StringComparison.OrdinalIgnoreCase);
        var failed = String(header, "event") == "task-failed";
        if (valid && !failed) return document;
        document.Dispose();
        throw Error(valid ? "asr-funasr-rejected" : "asr-invalid-response");
    }

    private static async Task<byte[]> Receive(ClientWebSocket socket, CancellationToken ct)
    {
        using var message = new MemoryStream();
        var bytes = new byte[8192];
        while (true)
        {
            var part = await socket.ReceiveAsync(bytes.AsMemory(), ct).ConfigureAwait(false);
            if (part.MessageType == WebSocketMessageType.Close || message.Length + part.Count > MaxResponse)
                throw Error("asr-invalid-response");
            message.Write(bytes, 0, part.Count);
            if (part.EndOfMessage) return message.ToArray();
        }
    }

    internal static JsonElement Field(JsonElement item, string field) =>
        item.ValueKind == JsonValueKind.Object && item.TryGetProperty(field, out var value) ? value : default;
    internal static string? String(JsonElement item, string field) =>
        Field(item, field) is { ValueKind: JsonValueKind.String } value ? value.GetString() : null;
    private static OnlineASRException Error(string code) => new(code);
}

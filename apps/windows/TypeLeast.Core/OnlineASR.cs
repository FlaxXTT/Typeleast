using System.Buffers.Binary;
using System.Diagnostics;
using System.Net;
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

    public static Task<string> TranscribeAsync(byte[] wav, string language, OnlineASRConfiguration config, CancellationToken ct)
    {
        if (!Wav.IsCanonical(wav)) throw Error("asr-invalid-audio");
        return Recognize(BufferedPackets(wav), language, config, TimeSpan.FromSeconds(Math.Clamp(Wav.Seconds(wav.Length - 44) + 35, 40, 635)), ct);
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

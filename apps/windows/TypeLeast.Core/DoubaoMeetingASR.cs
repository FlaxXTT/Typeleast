using System.Globalization;
using System.Net;
using System.Net.Http.Headers;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace TypeLeast.Core;

public sealed record DoubaoMeetingStorage(string Bucket, string Region, string AccessKey, string SecretKey)
{
    public const string Account = "asr.doubao.meeting.storage";
    public bool IsValid => Regex.IsMatch(Bucket, "^[a-z0-9][a-z0-9-]{1,61}[a-z0-9]$", RegexOptions.CultureInvariant)
        && Regex.IsMatch(Region, "^[a-z0-9]+(?:-[a-z0-9]+)+$", RegexOptions.CultureInvariant)
        && !string.IsNullOrWhiteSpace(AccessKey) && !string.IsNullOrWhiteSpace(SecretKey);

    public Uri Sign(string method, string objectName, int seconds, DateTimeOffset now)
    {
        if (!IsValid) throw new OnlineASRException("meeting-storage-required");
        var date = now.UtcDateTime.ToString("yyyyMMdd'T'HHmmss'Z'", CultureInfo.InvariantCulture);
        var day = date[..8];
        var scope = day + "/" + Region + "/tos/request";
        var host = Bucket + ".tos-" + Region + ".volces.com";
        var path = "/" + string.Join("/", objectName.Split('/').Select(Uri.EscapeDataString));
        var fields = new SortedDictionary<string, string>(StringComparer.Ordinal)
        {
            ["X-Tos-Algorithm"] = "TOS4-HMAC-SHA256",
            ["X-Tos-Credential"] = AccessKey + "/" + scope,
            ["X-Tos-Date"] = date,
            ["X-Tos-Expires"] = seconds.ToString(CultureInfo.InvariantCulture),
            ["X-Tos-SignedHeaders"] = "host",
        };
        var query = string.Join("&", fields.Select(pair => Uri.EscapeDataString(pair.Key) + "=" + Uri.EscapeDataString(pair.Value)));
        var canonical = string.Join("\n", method, path, query, "host:" + host + "\n", "host", "UNSIGNED-PAYLOAD");
        var hash = Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(canonical))).ToLowerInvariant();
        var content = string.Join("\n", "TOS4-HMAC-SHA256", date, scope, hash);
        var key = Encoding.UTF8.GetBytes(SecretKey);
        try
        {
            foreach (var field in new[] { day, Region, "tos", "request" })
            {
                var next = HMACSHA256.HashData(key, Encoding.UTF8.GetBytes(field));
                CryptographicOperations.ZeroMemory(key);
                key = next;
            }
            var signature = Convert.ToHexString(HMACSHA256.HashData(key, Encoding.UTF8.GetBytes(content))).ToLowerInvariant();
            return new Uri("https://" + host + path + "?" + query + "&X-Tos-Signature=" + signature);
        }
        finally { CryptographicOperations.ZeroMemory(key); }
    }
}

public sealed record CloudMeetingResult(string Text, IReadOnlyList<MeetingSegment> Segments, bool CleanupFailed);

/// <summary>Doubao 2.0 file recognition uses a time-limited link to the user's private TOS bucket.</summary>
public sealed class DoubaoMeetingASR
{
    private const string Service = "https://openspeech.bytedance.com/api/v3/auc/bigmodel/";
    private static readonly HttpClient DefaultTransport = new(new SocketsHttpHandler { AllowAutoRedirect = false });
    private readonly HttpClient transport;
    private readonly Func<TimeSpan, CancellationToken, Task> pause;

    public DoubaoMeetingASR(HttpClient? transport = null, Func<TimeSpan, CancellationToken, Task>? pause = null)
    {
        this.transport = transport ?? DefaultTransport;
        this.pause = pause ?? Task.Delay;
    }

    public async Task<CloudMeetingResult> TranscribeAsync(byte[] wav, OnlineASRConfiguration config,
        DoubaoMeetingStorage storage, CancellationToken ct)
    {
        if (!Wav.IsCanonical(wav)) throw new OnlineASRException("asr-invalid-audio");
        var key = OnlineASR.Key(config.ApiKey);
        var objectName = "typeleast-meetings/" + Guid.NewGuid().ToString("N") + ".wav";
        var uploaded = false;
        CloudMeetingResult result;
        try
        {
            using var upload = new HttpRequestMessage(HttpMethod.Put, storage.Sign("PUT", objectName, 1800, DateTimeOffset.UtcNow))
            { Content = new ByteArrayContent(wav) };
            upload.Content.Headers.ContentType = new MediaTypeHeaderValue("audio/wav");
            uploaded = true; // A lost PUT response does not mean the object was never written.
            using (var response = await Send(upload, TimeSpan.FromSeconds(120), ct).ConfigureAwait(false))
                if (!response.IsSuccessStatusCode) throw new OnlineASRException("meeting-upload-failed");
            var id = Guid.NewGuid().ToString();
            var url = storage.Sign("GET", objectName, 14_400, DateTimeOffset.UtcNow);
            var request = new { audio = new { url = url.AbsoluteUri, format = "wav" }, request = OnlineASR.DoubaoRequest(config, "auto", meeting: true) };
            using (var submit = await Call("submit", key, id, request, ct).ConfigureAwait(false))
                if (Status(submit) != "20000000") throw new OnlineASRException("meeting-submit-rejected");
            result = await Poll(id, key, ct).ConfigureAwait(false);
        }
        catch
        {
            if (uploaded) await Cleanup(storage, objectName).ConfigureAwait(false);
            throw;
        }
        return result with { CleanupFailed = !await Cleanup(storage, objectName).ConfigureAwait(false) };
    }

    private async Task<CloudMeetingResult> Poll(string id, string key, CancellationToken ct)
    {
        using var deadline = CancellationTokenSource.CreateLinkedTokenSource(ct);
        deadline.CancelAfter(TimeSpan.FromHours(3));
        try
        {
            while (true)
            {
                await pause(TimeSpan.FromSeconds(3), deadline.Token).ConfigureAwait(false);
                using var response = await Call("query", key, id, new { }, deadline.Token).ConfigureAwait(false);
                switch (Status(response))
                {
                    case "20000001":
                    case "20000002": continue;
                    case "20000003": return new CloudMeetingResult("", Array.Empty<MeetingSegment>(), false);
                    case "20000000":
                        using (var document = JsonDocument.Parse(await ReadResult(response, deadline.Token).ConfigureAwait(false)))
                            return ParseResult(document.RootElement);
                    default: throw new OnlineASRException("meeting-query-rejected");
                }
            }
        }
        catch (OperationCanceledException) when (!ct.IsCancellationRequested) { throw new OnlineASRException("meeting-timeout"); }
    }

    private async Task<HttpResponseMessage> Call(string action, string key, string id, object body, CancellationToken ct)
    {
        using var request = new HttpRequestMessage(HttpMethod.Post, Service + action)
        {
            Content = new StringContent(JsonSerializer.Serialize(body), Encoding.UTF8, "application/json")
        };
        request.Headers.Add("X-Api-Key", key);
        request.Headers.Add("X-Api-Resource-Id", "volc.seedasr.auc");
        request.Headers.Add("X-Api-Request-Id", id);
        if (action == "submit") request.Headers.Add("X-Api-Sequence", "-1");
        return await Send(request, TimeSpan.FromSeconds(20), ct).ConfigureAwait(false);
    }

    private async Task<bool> Cleanup(DoubaoMeetingStorage storage, string objectName)
    {
        try
        {
            using var request = new HttpRequestMessage(HttpMethod.Delete, storage.Sign("DELETE", objectName, 300, DateTimeOffset.UtcNow));
            using var response = await Send(request, TimeSpan.FromSeconds(15), CancellationToken.None).ConfigureAwait(false);
            return response.IsSuccessStatusCode || response.StatusCode == HttpStatusCode.NotFound;
        }
        catch (OnlineASRException) { return false; }
    }

    private static string? Status(HttpResponseMessage response) => response.IsSuccessStatusCode &&
        response.Headers.TryGetValues("X-Api-Status-Code", out var values) ? values.FirstOrDefault() : null;

    private async Task<HttpResponseMessage> Send(HttpRequestMessage request, TimeSpan duration, CancellationToken ct)
    {
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(ct);
        timeout.CancelAfter(duration);
        try { return await transport.SendAsync(request, HttpCompletionOption.ResponseHeadersRead, timeout.Token).ConfigureAwait(false); }
        catch (HttpRequestException) { throw new OnlineASRException("meeting-network"); }
        catch (OperationCanceledException) when (!ct.IsCancellationRequested) { throw new OnlineASRException("meeting-timeout"); }
    }

    private static async Task<byte[]> ReadResult(HttpResponseMessage response, CancellationToken ct)
    {
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(ct);
        timeout.CancelAfter(TimeSpan.FromSeconds(20));
        await using var body = await response.Content.ReadAsStreamAsync(timeout.Token).ConfigureAwait(false);
        using var output = new MemoryStream();
        var bytes = new byte[8192];
        while (true)
        {
            var count = await body.ReadAsync(bytes.AsMemory(), timeout.Token).ConfigureAwait(false);
            if (count == 0) return output.ToArray();
            if (output.Length + count > 4 * 1024 * 1024) throw new OnlineASRException("meeting-invalid-response");
            output.Write(bytes, 0, count);
        }
    }

    private static CloudMeetingResult ParseResult(JsonElement root)
    {
        var result = OnlineASR.Field(root, "result");
        var text = OnlineASR.String(result, "text");
        if (text is null) throw new OnlineASRException("meeting-invalid-response");
        var utterances = OnlineASR.Field(result, "utterances");
        var segments = new List<MeetingSegment>();
        if (utterances.ValueKind == JsonValueKind.Array)
            foreach (var item in utterances.EnumerateArray())
            {
                var start = Milliseconds(item, "start_time");
                var end = Milliseconds(item, "end_time");
                var additions = OnlineASR.Field(item, "additions");
                var speaker = OnlineASR.String(additions, "speaker") ?? OnlineASR.String(additions, "speaker_id");
                if (start is { } time && OnlineASR.String(item, "text") is { Length: > 0 } phrase)
                    segments.Add(new MeetingSegment(phrase, time, end, speaker));
            }
        return new CloudMeetingResult(text, segments, false);
    }

    private static double? Milliseconds(JsonElement item, string key)
    {
        var value = OnlineASR.Field(item, key);
        return value.ValueKind == JsonValueKind.Number && value.TryGetInt64(out var milliseconds) ? milliseconds / 1000d : null;
    }
}

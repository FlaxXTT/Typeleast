using System;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Threading;
using Microsoft.Win32;
using TypeLeast.Core;

namespace TypeLeast.Ui;

internal sealed class MeetingPage : IPage
{
    private readonly AppHost host;
    private readonly StackPanel root;
    private readonly Button record;
    private readonly Button import;
    private readonly Button cancel;
    private readonly Button copy;
    private readonly Button exportMd;
    private readonly Button exportSrt;
    private readonly TextBlock state = Theme.Text("", 13, Theme.Grey);
    private readonly TextBlock engine = Theme.Text("", 13, Theme.Grey);
    private readonly TextBox transcript;
    private readonly DispatcherTimer timer = new() { Interval = TimeSpan.FromMilliseconds(250) };
    private MeetingRecorder? recorder;
    private CancellationTokenSource? cancellation;
    private Task? processing;
    private MeetingSegment[] lastSegments = Array.Empty<MeetingSegment>();
    public UIElement View => root;
    public bool Busy => recorder is not null || processing is not null;

    public MeetingPage(AppHost host)
    {
        this.host = host;
        record = Theme.Primary(L10n.T("开始会议录音"), ToggleRecording);
        import = Theme.Secondary(L10n.T("导入录音"), async () => await ImportRecording());
        cancel = Theme.Secondary(L10n.T("取消"), async () => await StopAsync());
        copy = Theme.Secondary(L10n.T("复制转写"), () => Paster.SetText(transcript!.Text));
        exportMd = Theme.Secondary(L10n.T("导出 Markdown"), () => ExportTranscript("md"));
        exportSrt = Theme.Secondary(L10n.T("导出 SRT"), () => ExportTranscript("srt"));
        transcript = new TextBox
        {
            AcceptsReturn = true, IsReadOnly = true, TextWrapping = TextWrapping.Wrap, FontFamily = Theme.Font, FontSize = 14,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Padding = new Thickness(12), MinHeight = 270, MaxHeight = 680,
        };
        System.Windows.Automation.AutomationProperties.SetName(transcript, L10n.T("会议转写"));
        root = Theme.Stack(12, Theme.Text("Conference", 36),
            Theme.Card(Theme.Stack(8, engine, state, Theme.Row(8, record, import, cancel, copy, exportMd, exportSrt))), transcript);
        timer.Tick += (_, _) =>
        {
            if (recorder is not { } active) return;
            state.Text = L10n.T("正在录制麦克风和系统声音 · {0}", active.Elapsed.ToString(@"mm\:ss"));
            if (active.Elapsed.TotalSeconds >= MeetingRecorder.MaxSeconds) ToggleRecording();
        };
        Refresh();
    }

    public void Refresh()
    {
        engine.Text = host.Settings.UseCloudMeeting
            ? L10n.T("豆包录音文件识别模型 2.0")
            : L10n.T("本地识别") + " · " + (host.Speech?.DisplayName ?? "");
        record.Content = L10n.T(recorder is null ? "开始会议录音" : "结束会议录音");
        record.IsEnabled = processing is null && host.Phase == DictationPhase.Idle;
        import.IsEnabled = !Busy;
        cancel.Visibility = Busy ? Visibility.Visible : Visibility.Collapsed;
        copy.IsEnabled = transcript.Text.Length > 0;
        exportMd.IsEnabled = transcript.Text.Length > 0;
        exportSrt.IsEnabled = lastSegments.Length > 0;
    }

    private void ExportTranscript(string format)
    {
        if (transcript.Text.Length == 0) return;
        var isSrt = format == "srt";
        var dialog = new SaveFileDialog
        {
            Filter = isSrt ? "SubRip (*.srt)|*.srt" : "Markdown (*.md)|*.md",
            FileName = "meeting-" + DateTime.Now.ToString("yyyy-MM-dd-HHmm") + (isSrt ? ".srt" : ".md"),
        };
        if (dialog.ShowDialog(Window.GetWindow(root)) != true) return;
        try
        {
            var body = isSrt
                ? MeetingExport.ToSrt(lastSegments, L10n.T("麦克风"), L10n.T("系统声音"), t => Vocabulary.Apply(host.Settings.VocabularyRules, t))
                : MeetingExport.ToMarkdown(lastSegments, transcript.Text, L10n.T("麦克风"), L10n.T("系统声音"), t => Vocabulary.Apply(host.Settings.VocabularyRules, t));
            File.WriteAllText(dialog.FileName, body, Encoding.UTF8);
            state.Text = L10n.T("已导出会议转写。");
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            state.Text = L10n.T("导出失败，请检查文件权限。");
        }
    }

    private bool CheckEngine()
    {
        if (host.Settings.UseCloudMeeting)
        {
            if (host.MeetingStorage() is not null && !string.IsNullOrWhiteSpace(host.SpeechConfiguration(meeting: true).ApiKey)) return true;
            state.Text = L10n.T("请先配置会议语音 API Key 和私有 TOS 桶。");
        }
        else
        {
            if (host.ServiceUp && host.Speech?.Ready == true) return true;
            state.Text = L10n.T("请先选择可用的本地语音模型。");
        }
        return false;
    }

    private void ToggleRecording()
    {
        if (processing is not null) return;
        if (recorder is { } active)
        {
            recorder = null;
            timer.Stop();
            Begin(async ct =>
            {
                using (active)
                using (var tracks = await active.StopAsync(ct))
                    await Transcribe(tracks.Microphone, tracks.Loopback, ct);
            });
            return;
        }
        if (!CheckEngine() || host.Phase != DictationPhase.Idle) return;
        var next = new MeetingRecorder();
        try
        {
            next.Start();
            recorder = next;
            timer.Start();
            state.Text = L10n.T("正在录制麦克风和系统声音 · {0}", "00:00");
        }
        catch (Exception e) when (e is InvalidOperationException or UnauthorizedAccessException or IOException or System.Runtime.InteropServices.COMException)
        {
            next.Dispose();
            state.Text = L10n.T("无法打开会议音频设备。");
        }
        Refresh();
    }

    private async Task ImportRecording()
    {
        if (Busy || !CheckEngine()) return;
        var picker = new OpenFileDialog { Filter = "PCM WAV (*.wav)|*.wav" };
        if (picker.ShowDialog(Window.GetWindow(root)) != true) return;
        Begin(async ct =>
        {
            var info = new FileInfo(picker.FileName);
            if (info.Length is <= 44 or > (44 + MeetingRecorder.MaxSeconds * Wav.BytesPerSecond))
                throw new OnlineASRException("asr-invalid-audio");
            var wav = await File.ReadAllBytesAsync(info.FullName, ct);
            try
            {
                if (!Wav.IsCanonical(wav)) throw new OnlineASRException("asr-invalid-audio");
                await Transcribe(wav, null, ct);
            }
            finally { CryptographicOperations.ZeroMemory(wav); }
        });
        if (processing is { } task) await task;
    }

    private void Begin(Func<CancellationToken, Task> action)
    {
        var source = new CancellationTokenSource();
        cancellation = source;
        processing = Run(action, source);
        Refresh();
    }

    private async Task Run(Func<CancellationToken, Task> action, CancellationTokenSource source)
    {
        await Task.Yield();
        state.Text = L10n.T("正在转写会议…");
        try { await action(source.Token); }
        catch (OperationCanceledException) when (source.IsCancellationRequested) { state.Text = L10n.T("已取消"); }
        catch (Exception e) when (e is ServiceException or OnlineASRException or IOException or UnauthorizedAccessException or
            TimeoutException or System.Text.Json.JsonException or System.Runtime.InteropServices.COMException)
        {
            var code = e is OnlineASRException online ? online.Code : (e as ServiceException)?.Code;
            state.Text = L10n.T("会议转写失败（{0}）", DiagnosticEvent.SafeReason(code));
        }
        finally
        {
            processing = null;
            cancellation = null;
            source.Dispose();
            Refresh();
        }
    }

    public async Task StopAsync()
    {
        timer.Stop();
        recorder?.Dispose();
        recorder = null;
        if (processing is { } task)
        {
            cancellation?.Cancel();
            await task;
        }
        else state.Text = L10n.T("已取消");
        Refresh();
    }

    private async Task Transcribe(byte[] wav, byte[]? loopback, CancellationToken ct)
    {
        if (host.Settings.UseCloudMeeting)
        {
            var storage = host.MeetingStorage() ?? throw new OnlineASRException("meeting-storage-required");
            var config = host.SpeechConfiguration(meeting: true);
            var service = new DoubaoMeetingASR();
            var microphone = await RecognizeCloudTrack(service, wav, "microphone", config, storage, ct);
            var system = loopback is null ? null : await RecognizeCloudTrack(service, loopback, "system", config, storage, ct);
            var segments = microphone.Segments.Concat(system?.Segments ?? Array.Empty<MeetingSegment>())
                .OrderBy(segment => segment.Start).ToArray();
            ShowTranscript(microphone.Text + (system?.Text is { Length: > 0 } text ? "\n" + text : ""), segments);
            if (microphone.CleanupFailed || system?.CleanupFailed == true)
                state.Text = L10n.T("转写完成，但无法删除 TOS 中的临时录音。");
            return;
        }

        var id = Guid.NewGuid();
        try
        {
            await host.Client.StartMeetingAsync(wav, host.Settings.Language, id, ct, loopback);
            while (true)
            {
                var report = await host.Client.GetMeetingAsync(id.ToString(), ct);
                if (report.Phase == "done" && report.Result is { } result)
                {
                    ShowTranscript(result.Text, result.Segments);
                    return;
                }
                if (report.Phase is not ("preparing" or "transcribing"))
                    throw new OnlineASRException(report.Code ?? "meeting-failed");
                await Task.Delay(900, ct);
            }
        }
        finally
        {
            try { await host.Client.CancelMeetingAsync(id.ToString()); }
            catch (ServiceException) { }
        }
    }

    private static async Task<CloudMeetingResult> RecognizeCloudTrack(DoubaoMeetingASR service, byte[] audio, string source,
        OnlineASRConfiguration configuration, DoubaoMeetingStorage storage, CancellationToken ct)
    {
        if (audio.AsSpan(44).IndexOfAnyExcept((byte)0) < 0)
            return new CloudMeetingResult("", Array.Empty<MeetingSegment>(), false);
        var result = await service.TranscribeAsync(audio, configuration, storage, ct);
        var segments = result.Segments.Count > 0
            ? result.Segments.Select(segment => segment with { Speaker = source + (segment.Speaker is { Length: > 0 } id ? ":" + id : "") }).ToArray()
            : result.Text.Length > 0 ? new[] { new MeetingSegment(result.Text, 0, null, source) } : Array.Empty<MeetingSegment>();
        return result with { Segments = segments };
    }

    private void ShowTranscript(string text, System.Collections.Generic.IReadOnlyCollection<MeetingSegment> segments)
    {
        lastSegments = segments.ToArray();
        if (segments.Count == 0) transcript.Text = Vocabulary.Apply(host.Settings.VocabularyRules, text.Trim());
        else
        {
            var output = new StringBuilder();
            foreach (var segment in segments)
            {
                var speaker = segment.Speaker?.Split(':', 2) ?? [];
                var name = speaker.FirstOrDefault() switch
                {
                    "microphone" => L10n.T("麦克风"),
                    "system" => L10n.T("系统声音"),
                    var current => current ?? "",
                };
                if (speaker.Length > 1) name += " " + speaker[1];
                output.Append(TimeSpan.FromSeconds(Math.Max(segment.Start, 0)).ToString(@"mm\:ss")).Append(' ');
                if (name.Length > 0) output.Append(name).Append("  ");
                output.AppendLine(Vocabulary.Apply(host.Settings.VocabularyRules, segment.Text));
            }
            transcript.Text = output.ToString();
        }
        state.Text = L10n.T(transcript.Text.Length == 0 ? "会议录音中没有识别到人声。" : "会议转写完成");
    }
}

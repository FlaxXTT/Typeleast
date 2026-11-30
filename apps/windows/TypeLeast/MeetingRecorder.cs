using System;
using System.Buffers.Binary;
using System.Diagnostics;
using System.IO;
using System.Security.Cryptography;
using System.Threading;
using System.Threading.Tasks;
using NAudio.CoreAudioApi;
using NAudio.Wave;
using TypeLeast.Core;

namespace TypeLeast;

/// <summary>Records microphone and loopback independently against the same monotonic clock.</summary>
internal sealed class MeetingRecorder : IDisposable
{
    public const int MaxSeconds = 600;
    private const int Rate = 16_000;
    private readonly Stopwatch clock = new();
    private Track? microphone;
    private Track? loopback;
    public TimeSpan Elapsed => clock.Elapsed;

    public void Start()
    {
        if (microphone is not null) throw new InvalidOperationException("Meeting capture already running");
        try
        {
            microphone = new Track(new WasapiCapture(), clock);
            loopback = new Track(new WasapiLoopbackCapture(), clock);
            clock.Restart();
            microphone.Start();
            loopback.Start();
        }
        catch { Dispose(); throw; }
    }

    public async Task<MeetingTracks> StopAsync(CancellationToken cancellation)
    {
        var mic = microphone ?? throw new InvalidOperationException("Meeting capture is not running");
        var system = loopback ?? throw new InvalidOperationException("Meeting capture is not running");
        var frames = Math.Clamp((int)Math.Round(clock.Elapsed.TotalSeconds * Rate), 1, MaxSeconds * Rate);
        var micStopped = mic.StopAsync();
        var systemStopped = system.StopAsync();
        await Task.WhenAll(micStopped, systemStopped).WaitAsync(TimeSpan.FromSeconds(5), cancellation);
        clock.Stop();
        return new MeetingTracks(mic.Wav(frames), system.Wav(frames));
    }

    public void Dispose()
    {
        clock.Stop();
        microphone?.Dispose();
        microphone = null;
        loopback?.Dispose();
        loopback = null;
    }

    private sealed class Track : IDisposable
    {
        private readonly WasapiCapture source;
        private readonly Stopwatch clock;
        private readonly WaveFormat format;
        private readonly MemoryStream pcm = new();
        private readonly TaskCompletionSource stopped = new(TaskCreationOptions.RunContinuationsAsynchronously);
        private readonly object gate = new();
        private double phase;
        private double sum;
        private int samples;
        private bool started, disposed;

        public Track(WasapiCapture source, Stopwatch clock)
        {
            this.source = source;
            this.clock = clock;
            format = source.WaveFormat is WaveFormatExtensible extensible
                ? extensible.ToStandardWaveFormat() : source.WaveFormat;
            if (format.SampleRate < Rate || format.Channels < 1 || format.BlockAlign <= 0 ||
                !((format.Encoding == WaveFormatEncoding.IeeeFloat && format.BitsPerSample == 32) ||
                  (format.Encoding == WaveFormatEncoding.Pcm && format.BitsPerSample is 16 or 24 or 32)))
            {
                source.Dispose();
                throw new InvalidDataException("Unsupported WASAPI capture format");
            }
            source.DataAvailable += Data;
            source.RecordingStopped += (_, args) =>
            {
                if (args.Exception is { } error) stopped.TrySetException(error);
                else stopped.TrySetResult();
            };
        }

        public void Start() { source.StartRecording(); started = true; }

        public Task StopAsync()
        {
            if (!started) return Task.CompletedTask;
            source.StopRecording();
            return stopped.Task;
        }

        private void Data(object? sender, WaveInEventArgs args)
        {
            var frames = args.BytesRecorded / format.BlockAlign;
            if (frames == 0) return;
            var estimatedStart = (int)Math.Round((clock.Elapsed.TotalSeconds - frames / (double)format.SampleRate) * Rate);
            lock (gate)
            {
                if (disposed) return;
                var position = (int)(pcm.Length / 2);
                if (estimatedStart > position && (position == 0 || estimatedStart - position > Rate / 5))
                {
                    pcm.SetLength(2L * Math.Min(estimatedStart, MaxSeconds * Rate));
                    pcm.Position = pcm.Length;
                    phase = sum = samples = 0;
                }
                var bytes = args.Buffer.AsSpan(0, frames * format.BlockAlign);
                for (var frame = 0; frame < frames && pcm.Length < MaxSeconds * Rate * 2L; frame++)
                {
                    var mono = 0d;
                    for (var channel = 0; channel < format.Channels; channel++)
                    {
                        var offset = frame * format.BlockAlign + channel * (format.BitsPerSample / 8);
                        mono += Sample(bytes[offset..]);
                    }
                    sum += mono / format.Channels;
                    samples++;
                    phase += Rate;
                    if (phase < format.SampleRate) continue;
                    var output = (short)Math.Round(Math.Clamp(sum / samples, -1, 1) * short.MaxValue);
                    pcm.WriteByte((byte)output);
                    pcm.WriteByte((byte)(output >> 8));
                    phase -= format.SampleRate;
                    sum = samples = 0;
                }
            }
        }

        private double Sample(ReadOnlySpan<byte> bytes)
        {
            if (format.Encoding == WaveFormatEncoding.IeeeFloat)
            {
                var value = BitConverter.Int32BitsToSingle(BinaryPrimitives.ReadInt32LittleEndian(bytes));
                return float.IsFinite(value) ? value : 0;
            }
            return format.BitsPerSample switch
            {
                16 => BinaryPrimitives.ReadInt16LittleEndian(bytes) / 32768d,
                24 => ((bytes[2] << 24) | (bytes[1] << 16) | (bytes[0] << 8)) / 2147483648d,
                _ => BinaryPrimitives.ReadInt32LittleEndian(bytes) / 2147483648d,
            };
        }

        public byte[] Wav(int frames)
        {
            lock (gate)
            {
                pcm.SetLength(frames * 2L);
                return TypeLeast.Core.Wav.FromPcm16(pcm.GetBuffer().AsSpan(0, frames * 2));
            }
        }

        public void Dispose()
        {
            lock (gate) disposed = true;
            source.DataAvailable -= Data;
            source.Dispose();
            lock (gate)
            {
                CryptographicOperations.ZeroMemory(pcm.GetBuffer());
                pcm.Dispose();
            }
        }
    }
}

internal sealed record MeetingTracks(byte[] Microphone, byte[] Loopback) : IDisposable
{
    public void Dispose()
    {
        CryptographicOperations.ZeroMemory(Microphone);
        CryptographicOperations.ZeroMemory(Loopback);
    }
}

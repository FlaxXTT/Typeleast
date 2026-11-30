using System;
using System.Collections.Generic;
using System.Runtime.CompilerServices;
using System.Security.Cryptography;
using System.Threading;
using System.Threading.Tasks;
using TypeLeast.Core;

namespace TypeLeast;

/// <summary>A live Doubao request consumes the current take. Stop publishes the exact end boundary.</summary>
internal sealed class LiveAsrTake
{
    private const int PacketBytes = 3200;
    private readonly AudioRecorder recorder;
    private readonly CancellationTokenSource lifecycle;
    private byte[]? finalWav;
    public Task<string> Transcript { get; }

    public LiveAsrTake(AudioRecorder recorder, OnlineASRConfiguration config, string language, CancellationToken cancellation)
    {
        this.recorder = recorder;
        lifecycle = CancellationTokenSource.CreateLinkedTokenSource(cancellation);
        Transcript = OnlineASR.Recognize(Packets(), language, config, TimeSpan.FromSeconds(AudioRecorder.MaxSeconds + 35), lifecycle.Token);
    }

    public void Complete(byte[] wav) => Volatile.Write(ref finalWav, wav);

    public async Task ReleaseAsync()
    {
        lifecycle.Cancel();
        try { await Transcript.ConfigureAwait(false); }
        catch (Exception e) when (e is OnlineASRException or OperationCanceledException) { }
        finally { lifecycle.Dispose(); Volatile.Write(ref finalWav, null); }
    }

    private async IAsyncEnumerable<(ReadOnlyMemory<byte> Audio, bool Last)> Packets([EnumeratorCancellation] CancellationToken cancellation = default)
    {
        var offset = 0;
        while (true)
        {
            cancellation.ThrowIfCancellationRequested();
            if (Volatile.Read(ref finalWav) is { } wav)
            {
                var length = Math.Min(PacketBytes, Math.Max(0, wav.Length - 44 - offset));
                var last = offset + length >= wav.Length - 44;
                yield return (wav.AsMemory(44 + offset, length), last);
                if (last) yield break;
                offset += length;
            }
            else if (recorder.ReadLivePacket(offset, PacketBytes) is { } pcm)
            {
                try { yield return (pcm, false); }
                finally { CryptographicOperations.ZeroMemory(pcm); }
                offset += pcm.Length;
            }
            else await Task.Delay(18, cancellation).ConfigureAwait(false);
        }
    }
}

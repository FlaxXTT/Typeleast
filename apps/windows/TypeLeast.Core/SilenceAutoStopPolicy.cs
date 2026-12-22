namespace TypeLeast.Core;

/// <summary>
/// Stops an unattended recording after prolonged continuous silence.
/// Requires a sustained voice burst (>= 200 ms) above threshold to reset the timer
/// so isolated keyboard clicks or mic pops do not keep an abandoned recording alive.
/// Mirrors macOS SilenceAutoStopPolicy.
/// </summary>
public sealed class SilenceAutoStopPolicy
{
    public const double DefaultTimeoutSeconds = 120;
    public const double DefaultVoiceThreshold = 0.08;
    public const double DefaultMinVoiceBurst = 0.20;

    public double TimeoutSeconds { get; }
    public double VoiceThreshold { get; }
    public double MinVoiceBurst { get; }

    private double? startedAt;
    private double? lastVoiceAt;
    private double? voiceBurstStartedAt;
    public bool Triggered { get; private set; }

    public SilenceAutoStopPolicy(
        double timeoutSeconds = DefaultTimeoutSeconds,
        double voiceThreshold = DefaultVoiceThreshold,
        double minVoiceBurst = DefaultMinVoiceBurst)
    {
        TimeoutSeconds = Math.Max(1, timeoutSeconds);
        VoiceThreshold = voiceThreshold;
        MinVoiceBurst = Math.Max(0, minVoiceBurst);
    }

    public void Reset(double now)
    {
        startedAt = now;
        lastVoiceAt = now;
        voiceBurstStartedAt = null;
        Triggered = false;
    }

    /// <summary>Returns true once when continuous silence reaches <see cref="TimeoutSeconds"/>.</summary>
    public bool Update(double voiceLevel, double now)
    {
        if (Triggered) return false;
        if (startedAt is null) Reset(now);
        var active = double.IsFinite(voiceLevel) && voiceLevel >= VoiceThreshold;
        if (active)
        {
            voiceBurstStartedAt ??= now;
            if (now - voiceBurstStartedAt.Value >= MinVoiceBurst - 1e-6)
                lastVoiceAt = now;
        }
        else
        {
            voiceBurstStartedAt = null;
        }
        var anchor = lastVoiceAt ?? startedAt ?? now;
        if (now - anchor >= TimeoutSeconds - 1e-6)
        {
            Triggered = true;
            return true;
        }
        return false;
    }
}

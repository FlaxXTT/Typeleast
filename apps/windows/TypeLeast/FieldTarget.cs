using System;
using System.Linq;
using System.Windows.Automation;

namespace TypeLeast;

/// <summary>Field identity only. Capturing a target does not read its text.</summary>
internal sealed class FieldTarget
{
    public IntPtr Window { get; }
    private readonly int[]? identity;
    private readonly uint process;
    private FieldTarget(IntPtr window, uint process, int[]? identity)
    { Window = window; this.process = process; this.identity = identity; }
    public static FieldTarget Capture() => CaptureFor(Native.GetForegroundWindow());

    /// <summary>The focused field of <paramref name="window"/>, if it is still in front. UI Automation can
    /// take a second in browsers and Electron apps, so dictation calls this off the UI thread, after the microphone is open.</summary>
    public static FieldTarget CaptureFor(IntPtr window)
    {
        Native.GetWindowThreadProcessId(window, out var process);
        if (window == IntPtr.Zero || Native.GetForegroundWindow() != window) return new(window, process, null);
        try { return new(window, process, AutomationElement.FocusedElement?.GetRuntimeId()); }
        catch (Exception) { return new(window, process, null); }
    }
    public bool HasSameWindowOwner()
    {
        if (Window == IntPtr.Zero || process == 0) return false;
        Native.GetWindowThreadProcessId(Window, out var current);
        return current == process;
    }

    public bool Matches()
    {
        if (!HasSameWindowOwner() || Native.GetForegroundWindow() != Window || identity is null) return false;
        try { return AutomationElement.FocusedElement?.GetRuntimeId().SequenceEqual(identity) == true; }
        catch (Exception) { return false; }
    }
}

using System;
using System.Runtime.InteropServices;
using System.Threading.Tasks;
using Windows.Security.Credentials.UI;

namespace TypeLeast;

/// <summary>Gates in-app access to the current user's DPAPI-protected history and credentials.</summary>
internal sealed class WindowsHelloVault(bool enabled)
{
    internal enum UnlockResult { Unlocked, DpapiFallback, Rejected }
    private bool enabled = enabled;
    private bool unlocked;
    private int generation;
    public bool Locked => enabled && !unlocked;
    public bool Verifying { get; private set; }

    public void SetEnabled(bool value)
    {
        if (enabled == value) return;
        enabled = value;
        Lock();
    }

    public void Lock()
    {
        generation++;
        unlocked = false;
    }

    public async Task<UnlockResult> UnlockAsync(IntPtr owner, string message)
    {
        if (!Locked) return UnlockResult.Unlocked;
        if (Verifying) return UnlockResult.Rejected;
        Verifying = true;
        var attempt = generation;
        try
        {
            var availability = await UserConsentVerifier.CheckAvailabilityAsync();
            if (attempt != generation) return UnlockResult.Rejected;
            if (availability is UserConsentVerifierAvailability.DeviceNotPresent or UserConsentVerifierAvailability.NotConfiguredForUser)
            {
                unlocked = true;
                return UnlockResult.DpapiFallback;
            }
            if (availability != UserConsentVerifierAvailability.Available || owner == IntPtr.Zero) return UnlockResult.Rejected;
            var result = await UserConsentVerifierInterop.RequestVerificationForWindowAsync(owner, message);
            if (attempt != generation || result != UserConsentVerificationResult.Verified) return UnlockResult.Rejected;
            unlocked = true;
            return UnlockResult.Unlocked;
        }
        catch (COMException) { return UnlockResult.Rejected; }
        finally { Verifying = false; }
    }
}

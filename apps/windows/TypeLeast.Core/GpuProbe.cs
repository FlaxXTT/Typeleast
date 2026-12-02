using System.Runtime.InteropServices;

namespace TypeLeast.Core;

public sealed record GraphicsAdapter(string Name, uint VendorId, ulong DedicatedVideoBytes, Version? DriverVersion, uint Index = 0)
{
    public string? RuntimeProvider => VendorId switch
    {
        0x10de => "cuda",
        0x1002 => "amd-directml",
        0x8086 => "intel-openvino",
        _ => null
    };
}

/// <summary>Enumerates physical Windows adapters without creating a D3D device.</summary>
public static class GpuProbe
{
    private const int NotFound = unchecked((int)0x887a0002);
    private const uint Software = 2;
    private static readonly Guid Factory1 = new("770aae78-f26f-4dba-a829-253c83d1b387");
    private static readonly Guid DxgiDevice = new("54ec77fa-1377-44e6-8c32-88fd5f44c84c");

    public static string Recommend(IEnumerable<GraphicsAdapter> adapters) =>
        PreferredAdapter(adapters)?.RuntimeProvider ?? "cpu";

    public static GraphicsAdapter? PreferredAdapter(IEnumerable<GraphicsAdapter> adapters, string? provider = null) => adapters
        .Where(adapter => adapter.RuntimeProvider is not null && (provider is null || adapter.RuntimeProvider == provider))
        .OrderByDescending(adapter => adapter.DedicatedVideoBytes)
        .ThenBy(adapter => adapter.Index)
        .FirstOrDefault();

    public static IReadOnlyList<GraphicsAdapter> Enumerate()
    {
        var adapters = new List<GraphicsAdapter>();
        if (!OperatingSystem.IsWindows() || CreateDXGIFactory1(in Factory1, out var factory) < 0)
            return adapters;
        try
        {
            // IDXGIFactory1::EnumAdapters1 follows the five IDXGIFactory methods.
            var enumerate = Method<EnumAdapters1>(factory, 12);
            for (uint index = 0; ; index++)
            {
                var result = enumerate(factory, index, out var adapter);
                if (result == NotFound || result < 0) break;
                try
                {
                    if (Method<GetDesc1>(adapter, 10)(adapter, out var description) < 0 ||
                        (description.Flags & Software) != 0) continue;
                    var driver = Method<CheckInterfaceSupport>(adapter, 9)(adapter, in DxgiDevice, out var version) >= 0 && version != 0
                        ? new Version((int)(version >> 48), (int)((version >> 32) & 0xffff),
                            (int)((version >> 16) & 0xffff), (int)(version & 0xffff))
                        : null;
                    adapters.Add(new GraphicsAdapter(description.Description, description.VendorId,
                        description.DedicatedVideoMemory.ToUInt64(), driver, index));
                }
                finally { Marshal.Release(adapter); }
            }
        }
        finally { Marshal.Release(factory); }
        return adapters;
    }

    private static T Method<T>(IntPtr instance, int slot) where T : Delegate =>
        Marshal.GetDelegateForFunctionPointer<T>(Marshal.ReadIntPtr(Marshal.ReadIntPtr(instance), slot * IntPtr.Size));

    [DllImport("dxgi.dll", ExactSpelling = true)]
    private static extern int CreateDXGIFactory1(in Guid iid, out IntPtr factory);

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    private delegate int EnumAdapters1(IntPtr self, uint index, out IntPtr adapter);
    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    private delegate int GetDesc1(IntPtr self, out AdapterDescription description);
    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    private delegate int CheckInterfaceSupport(IntPtr self, in Guid iid, out ulong version);

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct AdapterDescription
    {
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string Description;
        public uint VendorId, DeviceId, SubSysId, Revision;
        public UIntPtr DedicatedVideoMemory, DedicatedSystemMemory, SharedSystemMemory;
        public uint AdapterLuidLow;
        public int AdapterLuidHigh;
        public uint Flags;
    }
}

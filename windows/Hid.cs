using Microsoft.Win32.SafeHandles;
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Threading.Tasks;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Text;

internal class Endpoint
{
    internal string Path, ShortPath;
    public string Product { get; set; }
    public string Transport { get; set; }
    public int Slots { get; set; }

    [StructLayout(LayoutKind.Sequential)]
    struct InterfaceData { public int size; public Guid guid; public int flags; public IntPtr reserved; }
    [StructLayout(LayoutKind.Sequential)]
    struct Attributes { public int size; public ushort vendor, product, version; }
    [StructLayout(LayoutKind.Sequential, Size = 64)]
    struct Caps { public ushort usage, page, input, output; }

    [DllImport("hid.dll")] static extern void HidD_GetHidGuid(out Guid guid);
    [DllImport("hid.dll")] static extern bool HidD_GetAttributes(SafeFileHandle h, ref Attributes a);
    [DllImport("hid.dll")] static extern bool HidD_GetPreparsedData(SafeFileHandle h, out IntPtr data);
    [DllImport("hid.dll")] static extern bool HidD_FreePreparsedData(IntPtr data);
    [DllImport("hid.dll")] static extern int HidP_GetCaps(IntPtr data, out Caps caps);
    [DllImport("setupapi.dll", CharSet = CharSet.Unicode)]
    static extern IntPtr SetupDiGetClassDevs(ref Guid guid, string enumerator, IntPtr parent, uint flags);
    [DllImport("setupapi.dll")]
    static extern bool SetupDiEnumDeviceInterfaces(IntPtr set, IntPtr device, ref Guid guid, int index, ref InterfaceData info);
    [DllImport("setupapi.dll", CharSet = CharSet.Unicode)]
    static extern bool SetupDiGetDeviceInterfaceDetail(IntPtr set, ref InterfaceData info, IntPtr buf, int size, out int required, IntPtr device);
    [DllImport("setupapi.dll")] static extern bool SetupDiDestroyDeviceInfoList(IntPtr set);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    internal static extern SafeFileHandle CreateFile(string path, uint access, int share, IntPtr security, int mode, int attrs, IntPtr template);

    public static IEnumerable<Endpoint> Enumerate()
    {
        var all = Collections().ToArray();
        foreach (var e in all.Where(v => v.Path != null))
        {
            var key = e.Path.Replace("&col02#", "&col01#").Replace("&0001#", "&0000#");
            e.ShortPath = all.Where(v => v.ShortPath == key && v.Product == e.Product).Select(v => v.ShortPath).FirstOrDefault();
            yield return e;
        }
    }

    static IEnumerable<Endpoint> Collections()
    {
        Guid guid; HidD_GetHidGuid(out guid);
        var set = SetupDiGetClassDevs(ref guid, null, IntPtr.Zero, 0x12);
        if (set == new IntPtr(-1)) throw new IOException("无法枚举 HID 接口");
        try
        {
            var info = new InterfaceData { size = Marshal.SizeOf(typeof(InterfaceData)) };
            for (int i = 0; SetupDiEnumDeviceInterfaces(set, IntPtr.Zero, ref guid, i, ref info); i++)
            {
                int n;
                SetupDiGetDeviceInterfaceDetail(set, ref info, IntPtr.Zero, 0, out n, IntPtr.Zero);
                if (n < 10 || n > 65536) continue;
                IntPtr buffer = Marshal.AllocHGlobal(n);
                string path;
                try
                {
                    Marshal.WriteInt32(buffer, 8);
                    if (!SetupDiGetDeviceInterfaceDetail(set, ref info, buffer, n, out n, IntPtr.Zero)) continue;
                    path = Marshal.PtrToStringUni(buffer + 4);
                }
                finally { Marshal.FreeHGlobal(buffer); }
                using (var h = CreateFile(path, 0, 3, IntPtr.Zero, 3, 0, IntPtr.Zero))
                {
                    var a = new Attributes { size = Marshal.SizeOf(typeof(Attributes)) };
                    IntPtr p; Caps c;
                    if (h.IsInvalid || !HidD_GetAttributes(h, ref a) || a.vendor != 0x046d || !HidD_GetPreparsedData(h, out p)) continue;
                    try { if (HidP_GetCaps(p, out c) != 0x110000) continue; }
                    finally { HidD_FreePreparsedData(p); }
                    // HID++ long report collection only: never open raw keyboard or mouse streams.
                    if (c.page != 0xff00 && c.page != 0xff43) continue;
                    if (c.input == 7 && c.output == 7 && c.usage == 1)
                        yield return new Endpoint { ShortPath = path, Product = a.product.ToString("X4") };
                    if (c.input != 20 || c.output != 20) continue;
                    var e = new Endpoint { Path = path, Product = a.product.ToString("X4"), Transport = "HID++" };
                    switch (a.product)
                    {
                        case 0xc548: e.Transport = "Logi Bolt"; e.Slots = 6; break;
                        case 0xc52b: e.Transport = "Unifying"; e.Slots = 6; break;
                        case 0xc547: case 0xc54d: case 0xc539: case 0xc53f: case 0xc545:
                            e.Transport = "Lightspeed"; e.Slots = 2; break;
                    }
                    yield return e;
                }
            }
        }
        finally { SetupDiDestroyDeviceInfoList(set); }
    }
}

internal sealed class Hid : IDisposable
{
    readonly FileStream stream, registers;
    readonly SafeFileHandle handle;
    int softwareId;
    readonly byte[] large = new byte[20], small = new byte[7];
    Task<int> pendingLarge, pendingSmall;
    bool useShort;
    [DllImport("kernel32.dll")] static extern bool CancelIoEx(SafeFileHandle h, IntPtr op);

    public Hid(Endpoint e)
    {
        useShort = e.Product == "C548" || e.Product == "C52B";
        handle = Endpoint.CreateFile(e.Path, 0xc0000000, 3, IntPtr.Zero, 3, 0x40000000, IntPtr.Zero);
        if (handle.IsInvalid) throw new IOException("HID++ 接口被占用或已断开");
        stream = new FileStream(handle, FileAccess.ReadWrite, 1, true);
        if (e.ShortPath != null)
        {
            var h = Endpoint.CreateFile(e.ShortPath, 0xc0000000, 3, IntPtr.Zero, 3, 0x40000000, IntPtr.Zero);
            if (!h.IsInvalid) registers = new FileStream(h, FileAccess.ReadWrite, 1, true);
        }
    }
    public void Dispose() { CancelIoEx(handle, IntPtr.Zero);
        if (registers != null) { CancelIoEx(registers.SafeFileHandle, IntPtr.Zero); registers.Dispose(); }
        stream.Dispose(); handle.Dispose(); }

    static void Wait(SafeFileHandle handle, Task io, int timeout)
    {
        if (Task.WhenAny(io, Task.Delay(timeout)).GetAwaiter().GetResult() != io)
        {
            CancelIoEx(handle, IntPtr.Zero);
            try { io.GetAwaiter().GetResult(); } catch (Exception) { }
            throw new IOException("设备未响应");
        }
        io.GetAwaiter().GetResult();
    }

    public static byte[] Decode(byte[] tx, byte[] rx)
    {
        if (!((rx.Length == 20 && rx[0] == 0x11) || (rx.Length == 7 && rx[0] == 0x10)) || rx[1] != tx[1]) return null;
        if (rx[2] == 0x8f && rx[3] == tx[2] && rx[4] == tx[3]) throw new IOException("未连接或不支持此功能");
        if (rx[2] == 0xff && rx[3] == tx[2] && rx[4] == tx[3])
            throw new IOException("HID++ 错误 " + rx[5].ToString("X2"));
        if (rx[2] != tx[2] || rx[3] != tx[3]) return null;
        if (tx[2] == 0x83 && tx[3] == 0xb5 && tx[4] != rx[4]) return null;
        return rx.Skip(4).ToArray();
    }
    public byte[] Call(int slot, int feature, int function, params byte[] args)
    {
        int address = feature == 0x83 && function == 0xb5 ? function : (function << 4) | (8 + softwareId++ % 8);
        var tx = new byte[20]; tx[0] = 0x11; tx[1] = (byte)slot; tx[2] = (byte)feature; tx[3] = (byte)address;
        args.CopyTo(tx, 4);
        if (registers != null && args.Length <= 3 && (useShort || (feature == 0x83 && function == 0xb5)))
        {
            tx[0] = 0x10;
            Wait(registers.SafeFileHandle, registers.WriteAsync(tx, 0, 7), 400);
        }
        else Wait(handle, stream.WriteAsync(tx, 0, tx.Length), 400);

        var timeout = Task.Delay(320);
        while (!timeout.IsCompleted)
        {
            if (pendingLarge == null) pendingLarge = stream.ReadAsync(large, 0, large.Length);
            if (registers != null && pendingSmall == null) pendingSmall = registers.ReadAsync(small, 0, small.Length);
            var done = Task.WhenAny(pendingLarge, (Task)pendingSmall ?? timeout, timeout).GetAwaiter().GetResult();
            if (done == timeout) break;
            bool report = done == pendingLarge;
            var rx = report ? large : small;
            if (report) pendingLarge = null; else pendingSmall = null;
            if (((Task<int>)done).GetAwaiter().GetResult() != rx.Length) throw new IOException("数据长度异常");
            var payload = Decode(tx, rx);
            if (payload != null) return payload;
        }
        throw new IOException("无匹配响应");
    }
    public int Feature(int slot, int id)
    {
        return Call(slot, 0, 0, (byte)(id >> 8), (byte)id)[0];
    }
    public string Name(int slot)
    {
        var cookie = (byte)new Random().Next(1, 256);
        var ping = Call(slot, 0, 1, 0, 0, cookie);
        if (ping[2] != cookie || ping[0] < 2 || ping[0] > 15) throw new IOException("HID++ 版本不兼容");
        int info = Feature(slot, 5);
        if (info == 0) return "Logitech " + slot;
        int n = Call(slot, info, 0)[0];
        var bytes = new List<byte>();
        while (bytes.Count < n) bytes.AddRange(Call(slot, info, 1, (byte)bytes.Count));
        return Encoding.UTF8.GetString(bytes.ToArray(), 0, n).Trim('\0', ' ');
    }
}

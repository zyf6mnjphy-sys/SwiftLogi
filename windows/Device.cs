using System;
using System.IO;
using System.Linq;
using System.Collections.Generic;

internal sealed class Device
{
    internal Endpoint endpoint;
    public string Connection { get; set; }
    public string Name { get; set; }
    public int Slot { get; set; }
    public bool Online { get; set; }
    public int? Battery { get; set; }
    public string State { get; set; }
    public int? Dpi { get; set; }
    public int[] DpiChoices { get; set; }
    public int? Rate { get; set; }
    public int[] RateChoices { get; set; }
    public bool? Fn { get; set; }
    public bool? Light { get; set; }
    public string Host { get; set; }
    public string Note { get; set; }

    static int Word(byte[] b, int i)
    {
        if (i + 1 >= b.Length) throw new IOException("无效的数据包");
        return b[i] * 256 + b[i + 1];
    }
    internal static int[] Range(byte[] data)
    {
        var items = new SortedSet<int>();
        int last = 0;
        for (int i = 0; i + 1 < data.Length; i += 2)
        {
            int v = Word(data, i);
            if (v == 0) break;
            if (v >= 0xe000)
            {
                int step = v & 0x1fff;
                i += 2;
                v = Word(data, i);
                if (step == 0 || last == 0 || v < last || v >= 0xe000) throw new IOException("无效 DPI 区间");
                for (int j = last + step; j < v; j += step) items.Add(j);
            }
            items.Add(v);
            last = v;
        }
        return items.ToArray();
    }
    int[] DpiRange(Hid h, int index, int axis)
    {
        var buf = new List<byte>();
        for (byte i = 0; i < 16; i++)
        {
            byte[] result = h.Call(Slot, index, 2, 0, (byte)axis, i);
            if (result.Length != 16 || result[0] != 0 || result[1] != axis || result[2] != i) throw new IOException();
            buf.AddRange(result.Skip(3));
            for (int j = 0; j + 1 < buf.Count; j += 2)
                if (buf[j] == 0 && buf[j+1] == 0) return Range(buf.ToArray());
        }
        throw new IOException("DPI 范围无法识别");
    }
    static void Optional(Action f)
    {
        try { f(); } catch (IOException) { }
    }
    void Inspect(Hid h)
    {
        Name = h.Name(Slot);
        Online = true;
        Optional(() => {
            int b = h.Feature(Slot, 0x1004);
            var unified = b != 0;
            if (!unified) b = h.Feature(Slot, 0x1000);
            if (b == 0) return;
            var result = h.Call(Slot, b, unified ? 1 : 0);
            if (result[0] <= 100 && (!unified || (h.Call(Slot, b, 0)[1] & 2) != 0)) Battery = result[0];
            State = result[2] == 0 ? "使用中" : result[2] == 3 ? "已充满" : result[2] <= 4 ? "充电中" : "未知";
        });
        Optional(() => {
            int d = h.Feature(Slot, 0x2201);
            bool ext = d == 0;
            if (ext) d = h.Feature(Slot, 0x2202);
            if (d == 0) return;
            byte[] current = h.Call(Slot, d, ext ? 5 : 2, 0);
            if (current[0] != 0) return;
            Dpi = Word(current, 1) == 0 ? Word(current, 3) : Word(current, 1);
            DpiChoices = ext ? DpiRange(h, d, 0) : Range(h.Call(Slot, d, 1, 0).Skip(1).ToArray());
        });
        Optional(() => {
            int r = h.Feature(Slot, 0x8061);
            bool ext = r != 0;
            if (!ext) r = h.Feature(Slot, 0x8060);
            if (r == 0) return;
            int id = h.Call(Slot, r, ext ? 2 : 1, 0)[0] - (ext ? 0 : 1);
            int[] rates = Rates(ext);
            if (id >= 0 && id < rates.Length) Rate = rates[id];
            int onboard = h.Feature(Slot, 0x8100);
            if (onboard != 0 && h.Call(Slot, onboard, 2)[0] == 1) { Note = "板载配置启用，回报率只读"; return; }
            int mask = h.Call(Slot, r, ext ? 1 : 0)[ext ? 1 : 0];
            RateChoices = rates.Where((v,i) => (mask & (1 << i)) != 0).ToArray();
        });
        Optional(() => {
            int host = h.Feature(Slot, 0x1814);
            if (host == 0) return;
            var data = h.Call(Slot, host, 0);
            Host = (data[1]+1) + " / " + data[0];
        });
        Optional(() => {
            int f = FnIndex(h, out fnMulti);
            if (f == 0) return;
            var data = h.Call(Slot, f, 0, (byte)(fnMulti ? 255 : 0));
            int state = data[fnMulti ? 1 : 0];
            if (state < 2) Fn = state == 0;
        });
        Optional(() => {
            int l = h.Feature(Slot, 0x1982);
            if (l > 0) Light = (h.Call(Slot, l, 0)[0] & 1) != 0;
        });
    }
    bool fnMulti;
    int FnIndex(Hid h, out bool multi)
    {
        int f = h.Feature(Slot, 0x40a3);
        multi = f != 0;
        if (!multi) f = h.Feature(Slot, 0x40a2);
        return f == 0 ? h.Feature(Slot, 0x40a0) : f;
    }
    static int[] Rates(bool extended)
    {
        return extended ? new[] {125,250,500,1000,2000,4000,8000} : Enumerable.Range(1,8).Select(i => 1000 / i).ToArray();
    }
    public void Change(string key, int value)
    {
        using (var h = new Hid(endpoint))
        {
            var live = new Device { Slot = Slot };
            live.Inspect(h);
            if (live.Name != Name) throw new IOException("设备已变化，请刷新");
            int index;
            if (key == "dpi" && live.DpiChoices != null && live.DpiChoices.Contains(value))
            {
                index = h.Feature(Slot, 0x2201);
                var payload = new List<byte> { 0, (byte)(value >> 8), (byte)value };
                bool ext = index == 0;
                if (ext)
                {
                    index = h.Feature(Slot, 0x2202);
                    if (index == 0) throw new IOException();
                    var caps = h.Call(Slot, index, 1, 0);
                    var current = h.Call(Slot, index, 5, 0);
                    if (current.Length < 10 || caps[0] != 0 || current[0] != 0) throw new IOException();
                    int y = 0;
                    if ((caps[2] & 1) != 0)
                    {
                        y = Word(current,5); if (y == 0) y = Word(current,7);
                        if (y == live.Dpi && DpiRange(h,index,1).Contains(value)) y = value;
                    }
                    payload.AddRange(new[] { (byte)(y >> 8), (byte)y, (byte)((caps[2] & 2) != 0 ? current[9] : 0) });
                }
                h.Call(Slot, index, ext ? 6 : 3, payload.ToArray());
            }
            else if (key == "rate" && live.RateChoices != null && live.RateChoices.Contains(value))
            {
                index = h.Feature(Slot, 0x8061);
                bool ext = index != 0;
                if (!ext) index = h.Feature(Slot, 0x8060);
                int ix = Array.IndexOf(Rates(ext), value);
                if (index == 0 || ix < 0) throw new IOException();
                h.Call(Slot, index, ext ? 3 : 2, (byte)(ix + (ext ? 0 : 1)));
            }
            else if (key == "fn" && live.Fn.HasValue)
            {
                bool multi;
                index = FnIndex(h, out multi);
                if (index == 0) throw new IOException();
                byte state = (byte)(1 - value);
                h.Call(Slot, index, 1, multi ? new byte[] { 255, state } : new[] { state });
            }
            else if (key == "light" && live.Light.HasValue)
            {
                index = h.Feature(Slot, 0x1982);
                if (index == 0) throw new IOException();
                var cfg = h.Call(Slot, index, 0);
                if (cfg.Length < 14) throw new IOException();
                h.Call(Slot, index, 1, new byte[] { (byte)value, cfg[1], 255, cfg[5] }.Concat(cfg.Skip(6).Take(8)).ToArray());
            }
            else throw new IOException("设备当前不支持此设置");
            var check = new Device { Slot = Slot };
            check.Inspect(h);
            if (key == "dpi" ? check.Dpi != value : key == "rate" ? check.Rate != value :
                key == "fn" ? check.Fn != (value == 1) : check.Light != (value == 1))
                throw new IOException("无法确认设备是否接受了设置，请刷新");
        }
    }

    public static List<Device> Scan()
    {
        var found = new List<Device>();
        foreach (var e in Endpoint.Enumerate())
        {
            int before = found.Count;
            string connection = e.Transport + " · " + e.Product;
            string message = "接收器在线，未发现活动设备";
            try
            {
                using (var h = new Hid(e))
                {
                    for (int i = 1; i <= Math.Max(1, e.Slots); i++)
                    {
                        var item = new Device { endpoint = e, Connection = connection, Slot = e.Slots == 0 ? 255 : i };
                        if (e.Slots > 0) Optional(() => {
                            bool bolt = e.Product == "C548";
                            var reg = h.Call(255, 0x83, 0xb5, (byte)(bolt ? 0x50+i : 0x1f+i));
                            if (reg.Length < 8) return;
                            int product = bolt ? reg[2] + reg[3] * 256 : Word(reg,3);
                            if (product != 0 && product != 65535)
                                item.Name = product == 0xb378 ? "MX Keys S" : product == 0x40a9 ? "PRO X 2" :
                                    product == 0x409f ? "G502 X LIGHTSPEED" : "Logitech " + product.ToString("X4");
                        });
                        Optional(() => item.Inspect(h));
                        if (!item.Online && item.Name != null) Optional(() => item.Inspect(h));
                        if (!item.Online) item.Note = "已配对，休眠或离线";
                        if (item.Name != null) found.Add(item);
                    }
                }
            }
            catch (Exception ex) { message = ex.Message; }
            if (found.Count == before)
                found.Add(new Device { Connection = connection, Name = e.Transport, Note = message });
        }
        return found;
    }
}

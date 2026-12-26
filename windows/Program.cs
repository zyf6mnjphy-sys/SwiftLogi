using System;
using System.Collections.Generic;
using System.Drawing;
using System.Linq;
using System.IO;
using System.Threading.Tasks;
using System.Windows.Forms;
using System.Web.Script.Serialization;

partial class LogiPanel : Form
{
    readonly Timer timer = new Timer { Interval = 60000 };
    bool busy, updating;
    string summary = "正在查找设备…";

    LogiPanel()
    {
        Setup();
        ToolBridge.Status = () => summary;
        ToolBridge.Action = cmd => { if (cmd == "refresh") Scan(); };
        ToolBridge.PaintTray = PaintTray;
        list.SelectedIndexChanged += (s,e) => { if (!updating) { draft = null; Render(); } };
        timer.Tick += (s,e) => Scan();
        FormClosed += (s,e) => timer.Dispose();
        if (!ToolBridge.Smoke) { timer.Start(); Scan(); }
    }

    async void Scan()
    {
        if (busy || ToolBridge.Smoke) return;
        busy = true;
        SetBusy();
        var old = list.SelectedItem as Device;
        draft = null;
        scanError = null;
        try
        {
            var devices = await Task.Run(() => Device.Scan());
            if (IsDisposed) return;
            int previous = old == null ? -1 : devices.FindIndex(d => d.Slot == old.Slot &&
                d.endpoint != null && old.endpoint != null && d.endpoint.Path == old.endpoint.Path && d.Name == old.Name);
            updating = true;
            list.Items.Clear();
            list.Items.AddRange(devices.ToArray());
            int live = devices.FindIndex(d => d.Online);
            list.SelectedIndex = previous >= 0 ? previous : live >= 0 ? live : Math.Min(0, devices.Count - 1);
            updating = false;
            scanned = DateTime.Now;
            Render();
            int? min = devices.Where(x => x.Online).Select(x => x.Battery).Min();
            summary = devices.Count == 0 ? "未发现支持的罗技 HID++ 接口" :
                devices.Count(x => x.Online) + " 台在线 · " + devices.Count(x => !x.Online && x.Slot != 0) + " 台休眠或离线" +
                (min.HasValue ? "   最低电量 " + min + "%" + (min <= 15 ? "   请充电" : "") : "") +
                "    ·    " + DateTime.Now.ToString("HH:mm");
        }
        catch (Exception ex) { if (!IsDisposed) summary = scanError = ex.Message; }
        finally { busy = updating = false; if (!IsDisposed) SetBusy(); }
    }

    async void ApplySetting(Device d, string key, int value)
    {
        if (busy || !d.Online || !Object.ReferenceEquals(list.SelectedItem, d) || ToolBridge.Smoke) return;
        draft = null;
        busy = true; SetBusy();
        try { await Task.Run(() => d.Change(key,value)); }
        catch (Exception err) { if (!IsDisposed) MessageBox.Show(this, err.Message, "SwiftLogi"); }
        finally
        {
            busy = false;
            if (!IsDisposed) Scan();
        }
    }
    static int Test()
    {
        var packet = new byte[20]; packet[0] = 17; packet[1] = 2; packet[2] = 4; packet[3] = 0x18;
        if (Hid.Decode(packet, packet).Length != 16) return 1;
        var response = (byte[])packet.Clone();
        response[1] = 1;
        if (Hid.Decode(packet, response) != null) return 2;
        try { Hid.Decode(packet, new byte[] {16,2,143,4,24,1,0}); return 3; } catch (IOException) {}
        int[] values = Device.Range(new byte[] {1,144,224,100,3,32,0,0});
        if (!values.SequenceEqual(new[] {400,500,600,700,800})) return 4;
        try { Device.Range(new byte[] {1,0,224,0,2,0}); return 5; } catch (IOException) {}
        return 0;
    }
    [STAThread] static int Main(string[] args)
    {
        if (args.Contains("--self-test")) return Test();
        if (args.Contains("--json") || args.Contains("--list"))
        {
            try
            {
                var rows = Device.Scan();
                if (args.Contains("--json")) Console.WriteLine(new JavaScriptSerializer().Serialize(rows));
                else foreach (var d in rows) Console.WriteLine("{0}   {1}   {2}   {3}", d.Connection, d.Name, d.Battery, d.Note);
                return 0;
            }
            catch (Exception ex) { Console.Error.WriteLine(ex.Message); return 1; }
        }
        return ToolBridge.Run(args, () => new LogiPanel());
    }
}

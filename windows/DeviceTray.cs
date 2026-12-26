using System;
using System.Collections.Generic;
using System.Drawing;
using System.Linq;

partial class LogiPanel
{
    static readonly Color Lilac = Color.FromArgb(188, 165, 255);
    static readonly Color Amber = Color.FromArgb(255, 186, 98);
    static readonly Color Red = Color.FromArgb(255, 125, 129);
    DateTime scanned;
    string scanError;
    Draft draft;

    sealed class Draft
    {
        public Device Device;
        public string Key;
        public int Value;
    }

    static Color BatteryColor(Device d)
    {
        if (!d.Online || !d.Battery.HasValue) return TrayPanel.Muted;
        return d.Battery <= 15 ? Red : d.Battery <= 30 ? Amber : TrayPanel.Green;
    }

    static string Transport(Device d)
    {
        return d.endpoint != null ? d.endpoint.Transport : d.Connection ?? "HID++";
    }

    static string Reading(Device d)
    {
        if (d.Slot == 0) return "接收器";
        if (!d.Online) return "休眠或离线";
        return d.Battery.HasValue ? d.Battery + "%" : "在线";
    }

    static void DeviceIcon(TrayPanel p, Device d, int x, int y)
    {
        bool keyboard = d.Fn.HasValue || d.Light.HasValue ||
            (d.Name ?? "").IndexOf("keys", StringComparison.OrdinalIgnoreCase) >= 0;
        Color ink = d.Online ? Lilac : TrayPanel.Muted;
        p.Box(x, y, 34, 34, 10, Color.FromArgb(33, ink));
        if (d.Slot == 0) p.Symbol("\uE88E", x, y, 34, ink);
        else if (keyboard)
        {
            p.Box(x + 5, y + 10, 24, 15, 3, ink);
            for (int i = 0; i < 5; i++)
            for (int r = 0; r < 2; r++)
                p.Box(x + 8 + 4*i, y + 13 + 3*r, 2, 2, 0, TrayPanel.Surface);
            p.Box(x + 11, y + 20, 12, 2, 1, TrayPanel.Surface);
        }
        else if (d.Dpi.HasValue || d.Rate.HasValue || (d.Name ?? "").Contains("MX Master"))
        {
            p.Box(x + 10, y + 6, 14, 22, 7, ink);
            p.Box(x + 16, y + 9, 2, 6, 1, TrayPanel.Surface);
        }
        else p.Symbol("\uE772", x, y, 34, ink);
    }

    static string Features(Device d)
    {
        if (!d.Online) return Transport(d);
        var parts = new List<string>();
        if (d.Dpi.HasValue) parts.Add(d.Dpi + " DPI");
        if (d.Rate.HasValue) parts.Add(d.Rate + " Hz");
        if (d.Fn.HasValue) parts.Add(d.Fn.Value ? "Fn 锁定" : "Fn 常规");
        if (d.Light.HasValue) parts.Add(d.Light.Value ? "背光开" : "背光关");
        if (d.State == "充电中") parts.Add(d.State);
        return parts.Count == 0 ? Transport(d) : String.Join("  ·  ", parts);
    }

    void PaintTray(TrayPanel p)
    {
        var devices = list.Items.Cast<Device>().ToArray();
        int online = devices.Count(d => d.Online);
        string badge = busy ? "读取设备中" : scanError != null ? "扫描失败" : online + " 台在线";
        int y = ToolPanel.Header(p, badge, scanError != null ? Amber : online > 0 ? TrayPanel.Green : TrayPanel.Muted);
        int width = p.Width - 32;
        var selected = list.SelectedItem as Device;
        if (devices.Length == 0)
        {
            // No synthetic device rows, and no HID reads from paint callbacks.
            p.Box(16, y, width, 99, 12, TrayPanel.Surface);
            p.Box((p.Width - 44) / 2, y + 10, 44, 34, 10, Color.FromArgb(34, Lilac));
            p.Symbol("\uE772", (p.Width - 34) / 2, y + 10, 34, Lilac);
            p.Text(busy ? "正在查找罗技设备…" : "未发现可用设备", 20, y + 47, width - 8, 22, 14, TrayPanel.Ink, true, 1);
            p.Text(busy ? "读取 HID++ 设备信息" : "唤醒鼠标或键盘后重新检测", 20, y + 69, width - 8, 20, 12, TrayPanel.Muted, false, 1);
            y += 109;
        }
        else
        {
            int shown = p.Preview ? Math.Min(4, devices.Length) : devices.Length;
            var rows = p.Preview ? devices.OrderByDescending(d => d.Online).Take(shown) : devices;
            foreach (var d in rows)
            {
                bool active = d == selected && !p.Preview;
                bool hot = p.Hit("选择 " + d.Name, 16, y, width, 76, busy ? null : (Action)(() => {
                    if (busy || !list.Items.Contains(d)) return;
                    list.SelectedItem = d;
                }), false);
                p.Box(16, y, width, 76, 11, hot ? TrayPanel.Hover : active ? Color.FromArgb(55, 52, 72) : TrayPanel.Surface);
                DeviceIcon(p, d, 27, y + 12);
                int tail = d.Online && d.Battery.HasValue ? 61 : 84;
                p.Text(d.Name, 71, y + 7, p.Width - tail - 97, 23, 14, TrayPanel.Ink, true);
                p.Text(Reading(d), p.Width - 26 - tail, y + 7, tail, 23, 13,
                    d.Online && !d.Battery.HasValue ? TrayPanel.Green : BatteryColor(d), true, 2);
                p.Text(Features(d), 71, y + 30, width - 66, 20, 11, TrayPanel.Muted);
                if (d.Online && d.Battery.HasValue)
                    ToolPanel.Meter(p, 28, y + 57, width - 24, d.Battery.Value / 100.0, BatteryColor(d));
                else
                    p.Text(d.Online ? "未提供电量百分比" : d.Note ?? "未连接", 28, y + 50, width - 24, 18, 11, TrayPanel.Muted);
                y += 84;
            }
            if (shown != devices.Length)
            {
                p.Text("另有 " + (devices.Length - shown) + " 个设备或接收器", 16, y, width, 23, 11, TrayPanel.Muted, false, 2);
                y += 27;
            }
        }
        if (scanError != null)
        {
            p.Text(scanError, 16, y, width, 26, 12, Amber);
            y += 32;
        }
        if (p.Preview)
        {
            if (scanned != default(DateTime) && devices.Length != 0)
            {
                p.Text("上次检测", 16, y, 112, 22, 11, TrayPanel.Muted);
                p.Text(scanned.ToString("HH:mm:ss"), 136, y, width - 120, 22, 12, TrayPanel.Muted, false, 2);
                y += 22;
            }
            ToolPanel.Footer(p, y);
            return;
        }

        if (selected != null && selected.Online && scanError == null)
        {
            string connection = Transport(selected) + (String.IsNullOrEmpty(selected.Host) ? "" : "   ·   主机 " + selected.Host);
            p.Text(connection, 16, y, width - 78, 26, 12, TrayPanel.Muted);
            p.Text(selected.State, p.Width - 100, y, 84, 26, 12, TrayPanel.Muted, false, 2);
            y += 30;
            if (!String.IsNullOrWhiteSpace(selected.Note))
            {
                p.Text(selected.Note, 16, y, width, 21, 12, Amber);
                y += 27;
            }
            y = Setting(p, selected, "DPI", "dpi", selected.Dpi, selected.DpiChoices, y);
            y = Setting(p, selected, "回报率", "rate", selected.Rate, selected.RateChoices, y);
            if (selected.Fn.HasValue)
                y = Setting(p, selected, "Fn 锁定", "fn", selected.Fn.Value ? 1 : 0, new[] {0, 1}, y);
            if (selected.Light.HasValue)
                y = Setting(p, selected, "背光", "light", selected.Light.Value ? 1 : 0, new[] {0, 1}, y);
        }
        Action scan = Scan;
        p.Button(busy ? "正在读取…" : "刷新设备", 16, y + 4, width, 34, busy ? null : scan, false);
        ToolPanel.Footer(p, y + 49, "设备与详细设置");
    }

    // Stage one change at a time. The same explicit Apply action and live
    // feature verification are used by both the tray and the full window.
    int Setting(TrayPanel p, Device d, string title, string key, int? current, int[] choices, int y)
    {
        if (!current.HasValue || choices == null || choices.Length < 2) return y;
        var values = choices.OrderBy(n => n).ToArray();
        bool staged = draft != null && draft.Key == key && draft.Device == d;
        int nNow = staged ? draft.Value : current.Value;
        bool toggle = key == "fn" || key == "light";
        p.Text(title, 16, y, 83, 33, 13, TrayPanel.Ink);
        if (!toggle) p.Text(nNow + (key == "rate" ? " Hz" : ""), 124, y, 95, 33, 14, staged ? Lilac : TrayPanel.Ink, true, 1);
        else p.Box(90, y + 1, 163, 31, 8, TrayPanel.Surface);
        for (int direction = -1; direction <= 1; direction += 2)
        {
            int left = direction == -1 ? 90 : 220;
            int? next = direction == -1 ? values.Where(v => v < nNow).Select(v => (int?)v).LastOrDefault()
                : values.Where(v => v > nNow).Select(v => (int?)v).FirstOrDefault();
            Action change = () => {
                if (busy || list.SelectedItem != d || !next.HasValue) return;
                draft = next.Value == current.Value ? null : new Draft { Device = d, Key = key, Value = next.Value };
            };
            bool available = next.HasValue && !busy;
            if (toggle)
            {
                int x = direction < 0 ? 93 : 172;
                bool selected = (direction > 0) == (nNow == 1);
                string option = direction < 0 ? "关闭" : "开启";
                bool over = p.Hit(option + title, x, y, 78, 33, available ? change : null, false);
                if (selected || over) p.Box(x, y + 4, 78, 25, 6, selected ? Color.FromArgb(48, Lilac) : TrayPanel.Hover);
                p.Text(option, x, y, 78, 33, 12, selected ? Lilac : TrayPanel.Muted, selected, 1);
                continue;
            }
            bool hot = p.Hit((direction < 0 ? "减小" : "增大") + title, left, y, 33, 33, available ? change : null, false);
            p.Box(left, y + 1, 33, 31, 8, hot ? TrayPanel.Hover : TrayPanel.Surface);
            p.Text(direction == -1 ? "−" : "+", left, y, 33, 33, 17, available ? TrayPanel.Ink : TrayPanel.Muted, false, 1);
        }
        Action commit = () => {
            if (draft != null && draft.Device == d && draft.Key == key && draft.Value == nNow)
                ApplySetting(d, key, nNow);
        };
        bool canApply = !busy && staged;
        bool highlighted = p.Hit("应用 " + title, 268, y, 80, 33, canApply ? commit : null, false);
        p.Box(268, y + 1, 80, 31, 8, canApply ? Color.FromArgb(highlighted ? 80 : 48, Lilac) : TrayPanel.Surface);
        p.Text("应用", 268, y, 80, 33, 12, canApply ? Lilac : TrayPanel.Muted, canApply, 1);
        return y + 41;
    }
}

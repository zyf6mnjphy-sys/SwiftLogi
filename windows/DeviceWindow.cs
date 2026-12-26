using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Linq;
using System.Windows.Forms;

partial class LogiPanel
{
    readonly ListBox list = new ListBox {
        IntegralHeight=false, DrawMode=DrawMode.OwnerDrawFixed, DisplayMember="Name",
        BorderStyle=BorderStyle.None, BackColor=Desk.Card, AccessibleName="设备列表"
    };
    DeskPage page;
    DeskCard rail, profile, detail, noDevices;
    DeskButton reload, retry;
    Device Selected { get { return list.SelectedItem as Device; } }

    void Setup()
    {
        page = new DeskPage(this,"SwiftLogi · 设备管理",790,540,718,510);
        DeskPage.Art(page, (g,w,h) => {
            int online = list.Items.Cast<Device>().Count(d=>d.Online);
            string state = busy ? "正在读取设备…" : scanned == default(DateTime) ? "罗技设备管理" :
                online + " 台在线    ·    上次检测 " + scanned.ToString("HH:mm:ss");
            DeskPage.Title(g,"SwiftLogi",state,w-253);
            Desk.Text(g,scanError ?? "设备信息每分钟更新一次",23,h-42,w-172,25,12,
                scanError == null ? Desk.Muted : Amber);
            Desk.Text(g,"Logitech HID++",w-156,h-42,133,25,12,Desk.Muted,false,2);
        });
        reload=DeskPage.Button(page,"刷新设备",Scan,true);
        rail=DeskPage.Section(page,(g,w,h) => {
            Desk.Text(g,"已检测到",16,11,106,32,15,Desk.Ink,true);
            Desk.Text(g,list.Items.Count+" 项",124,11,w-143,32,13,Lilac,true,2);
        });
        rail.Controls.Add(list);
        list.DrawItem += DrawDevice;
        list.ItemHeight=DeskPage.Px(77);
        profile=DeskPage.Section(page,PaintProfile);
        detail=DeskPage.Section(page,PaintDetail);
        noDevices=DeskPage.Section(page,PaintEmpty);
        retry=DeskPage.Button(noDevices,"重新检测",Scan,true);
        page.Ready(Arrange);
        Render();
        SetBusy();
    }

    void SetBusy()
    {
        reload.Enabled = retry.Enabled = list.Enabled = !busy;
        detail.Enabled = !busy && scanError == null;
        reload.Text = retry.Text = busy ? "正在读取…" : "刷新设备";
        page.Invalidate(true);
    }

    void Arrange(int w,int h)
    {
        int left = (w-58)*35/100, right=w-left-58, body=h-132;
        DeskPage.At(reload,w-146,22,124,36);
        DeskPage.At(rail,22,80,left,body);
        DeskPage.At(list,10,52,left-20,body-60);
        DeskPage.At(profile,36+left,80,right,125);
        DeskPage.At(detail,36+left,219,right,body-139);
        DeskPage.At(noDevices,22,80,w-44,body);
        DeskPage.At(retry,(w-188)/2,body/2+74,144,38);
        ArrangeChoices();
    }

    void DrawDevice(object sender, DrawItemEventArgs e)
    {
        if (e.Index < 0 || e.Index >= list.Items.Count) return;
        var d=(Device)list.Items[e.Index];
        var g=e.Graphics;
        var state=g.Save();
        g.TranslateTransform(e.Bounds.Left,e.Bounds.Top);
        g.ScaleTransform(DeskPage.Unit,DeskPage.Unit);
        int width=(int)Math.Round(e.Bounds.Width/DeskPage.Unit);
        bool active=(e.State & DrawItemState.Selected)!=0;
        var p=new TrayPanel(g,false,null,Point.Empty,-1);
        p.Box(0,0,width,77,0,Desk.Card);
        p.Box(1,2,width-2,70,10,active ? Color.FromArgb(65,59,86) : Desk.Bg);
        DeviceIcon(p,d,11,20);
        p.Text(d.Name,55,9,width-62,26,13,Desk.Ink,true);
        string label=d.Online ? "在线" : Reading(d);
        p.Text(label,55,35,width-62,22,12,d.Online ? Desk.Green : Desk.Muted);
        if (d.Battery.HasValue && d.Online)
        {
            p.Text(d.Battery+"%",width-64,35,52,22,12,BatteryColor(d),true,2);
            p.Box(55,59,width-68,3,2,Desk.Rim);
            p.Box(55,59,(width-68)*d.Battery.Value/100,3,2,BatteryColor(d));
        }
        if ((e.State & DrawItemState.Focus)!=0)
            using(var border=TrayPanel.Round(1,2,width-3,69,10))
            using(var pen=new Pen(Lilac)) g.DrawPath(pen,border);
        g.Restore(state);
    }

    void PaintProfile(Graphics g,int w,int h)
    {
        var d = Selected;
        if (d==null) return;
        Desk.Text(g,d.Name,20,14,w-131,32,19,Desk.Ink,true);
        Desk.Text(g,d.Connection ?? Transport(d),20,47,w-131,23,12,Desk.Muted);
        var info = new List<string>();
        if (d.Slot > 0 && d.Slot < 255) info.Add("配对槽位 "+d.Slot);
        if (!String.IsNullOrEmpty(d.Host)) info.Add("主机 "+d.Host);
        if (d.Online && !String.IsNullOrEmpty(d.State)) info.Add(d.State);
        if (info.Count == 0) info.Add(Reading(d));
        Desk.Text(g,String.Join("   ·   ",info),20,76,w-131,28,13,Desk.Ink);
        int x=w-65;
        if (d.Online && d.Battery.HasValue)
        {
            Color tint=BatteryColor(d);
            using (var track=new Pen(Desk.Rim,6))
            using (var level=new Pen(tint,6) { StartCap=LineCap.Round, EndCap=LineCap.Round })
            {
                g.DrawEllipse(track,x-35,23,70,70);
                if (d.Battery>0) g.DrawArc(level,x-35,23,70,70,-90,d.Battery.Value*3.6f);
            }
            Desk.Text(g,d.Battery+"%",x-33,42,66,33,17,tint,true,1);
            Desk.Text(g,"电量",x-40,98,80,19,11,Desk.Muted,false,1);
        }
        else
        {
            DeviceIcon(new TrayPanel(g,false,null,Point.Empty,-1),d,x-17,28);
            Desk.Text(g,d.Online ? "未报告电量" : Reading(d),x-52,70,104,24,12,Desk.Muted,false,1);
        }
    }

    readonly List<ChoiceRow> choices = new List<ChoiceRow>();
    sealed class ChoiceRow
    {
        public string Title, Current;
        public Control Value;
        public DeskButton Apply;
    }

    void PaintDetail(Graphics g,int w,int h)
    {
        var d=Selected;
        if (d==null) return;
        Desk.Text(g,"设备设置",20,10,93,30,15,Desk.Ink,true);
        Desk.Text(g,choices.Count>0 ? "按行应用更改" : "",116,11,w-138,29,12,Desk.Muted,false,2);
        Desk.Box(g,19,45,w-38,1,0,Desk.Rim);
        if (choices.Count==0)
        {
            int center=(h+39)/2;
            Desk.Text(g,d.Online ? "当前设备没有可调项目" : d.Slot==0 ? "接收器未连接活动设备" : "设备处于休眠或离线状态",
                15,center-40,w-30,30,15,Desk.Ink,true,1);
            Desk.Text(g,d.Note ?? (d.Online ? "可在上方查看设备信息" : "当前无法读取电量与设置"),
                16,center-5,w-32,26,12,Desk.Muted,false,1);
            if (!d.Online) Desk.Text(g,"唤醒设备后点击「刷新设备」",16,center+22,w-32,23,12,Lilac,false,1);
            return;
        }
        int spacing=Spacing(h);
        for (int i=0;i<choices.Count;i++)
        {
            var row=choices[i];
            int y=50+spacing*i;
            Desk.Text(g,row.Title,20,y,w-253,spacing,13,Desk.Ink,true);
            if (row.Value==null)
                Desk.Text(g,row.Current,w-196,y,174,spacing,14,Lilac,true,2);
        }
        if (!String.IsNullOrEmpty(d.Note)) Desk.Text(g,d.Note,20,h-31,w-40,24,12,Amber);
    }

    int Spacing(int height)
    {
        int bottom = Selected != null && !String.IsNullOrEmpty(Selected.Note) ? 33 : 10;
        return Math.Min(60,(height-51-bottom)/Math.Max(1,choices.Count));
    }

    void ArrangeChoices()
    {
        int w=(int)Math.Round(detail.Width/DeskPage.Unit);
        int spacing=Spacing((int)Math.Round(detail.Height/DeskPage.Unit));
        for (int i=0;i<choices.Count;i++)
        {
            var row=choices[i];
            if (row.Value==null) continue;
            int y=50+i*spacing+(spacing-32)/2;
            DeskPage.At(row.Value,w-234,y+(row.Value is DeskSwitch ? 0 : 4),124,32);
            DeskPage.At(row.Apply,w-99,y,79,32);
        }
    }

    void Choice(Device d,string title,string key,int? current,int[] options,bool toggle)
    {
        if (!current.HasValue) return;
        string unit = key=="rate" ? " Hz" : "";
        var row = new ChoiceRow { Title=title, Current=current+unit };
        choices.Add(row);
        if (options==null || options.Length==0) return;
        int value=current.Value;
        Action<int> set = n => { value=n; row.Apply.Enabled = value!=current.Value; };
        if (toggle)
        {
            var sw = new DeskSwitch { CheckAlign=ContentAlignment.MiddleRight, Checked=value==1, Text=value==1 ? "开启" : "关闭" };
            sw.CheckedChanged += delegate { sw.Text=sw.Checked ? "开启" : "关闭"; set(sw.Checked ? 1 : 0); };
            row.Value=sw;
        }
        else
        {
            var box = new DeskCombo { DropDownStyle=ComboBoxStyle.DropDownList, BackColor=Desk.Field };
            foreach (var n in options) box.Items.Add(n+unit);
            box.SelectedIndex=Array.IndexOf(options,value);
            if (box.SelectedIndex<0) row.Title += "  ·  "+row.Current;
            box.SelectedIndexChanged += delegate { if (box.SelectedIndex>=0) set(options[box.SelectedIndex]); };
            row.Value=box;
        }
        row.Value.AccessibleName=title;
        detail.Controls.Add(row.Value);
        Desk.Apply(row.Value);
        row.Apply=DeskPage.Button(detail,"应用",() => {
            if (value!=current.Value && scanError==null) ApplySetting(d,key,value);
        },true);
        row.Apply.AccessibleName="应用"+title;
        row.Apply.Enabled=false;
    }

    void Render()
    {
        var d=Selected;
        bool empty=list.Items.Count==0;
        noDevices.Visible=empty;
        reload.Visible=rail.Visible=!empty;
        profile.Visible=detail.Visible=d!=null;
        detail.SuspendLayout();
        choices.Clear();
        while (detail.Controls.Count>0) detail.Controls[0].Dispose();
        if (d!=null && d.Online)
        {
            Choice(d,"指针速度  ·  DPI","dpi",d.Dpi,d.DpiChoices,false);
            Choice(d,"回报率","rate",d.Rate,d.RateChoices,false);
            if (d.Fn.HasValue) Choice(d,"Fn 锁定","fn",d.Fn.Value?1:0,new[]{0,1},true);
            if (d.Light.HasValue) Choice(d,"键盘背光","light",d.Light.Value?1:0,new[]{0,1},true);
        }
        ArrangeChoices();
        detail.ResumeLayout();
        page.Invalidate(true);
    }

    void PaintEmpty(Graphics g,int w,int h)
    {
        int x=w/2,y=h/2-70;
        using (var outline=new Pen(Color.FromArgb(93,Lilac),1.5f))
        {
            for (int i=0;i<3;i++)
                g.DrawArc(outline,x+68-9*i,y-61-9*i,29+i*18,29+i*18,230,80);
        }
        Desk.Box(g,x-114,y-31,154,73,11,Color.FromArgb(77,Lilac));
        Desk.Box(g,x-112,y-29,150,69,10,Desk.Bg);
        for (int i=0;i<10;i++)
        for (int r=0;r<4;r++)
        {
            if (r==3 && i>=3 && i<7) continue;
            Desk.Box(g,x-105+i*14,y-21+r*14,11,10,3,r==0 ? Color.FromArgb(139,Lilac) : Desk.Rim);
        }
        Desk.Box(g,x-63,y+21,53,10,3,Lilac);
        Desk.Box(g,x+55,y-31,48,74,24,Color.FromArgb(107,Lilac));
        Desk.Box(g,x+57,y-29,44,70,22,Desk.Bg);
        Desk.Box(g,x+75,y-19,8,19,4,Lilac);
        Desk.Text(g,busy?"正在查找罗技设备…":"未发现可用设备",18,y+59,w-36,32,18,Desk.Ink,true,1);
        Desk.Text(g,busy?"正在读取 HID++ 设备信息":"请连接接收器或通过蓝牙配对，唤醒鼠标或键盘后再试。",
            18,y+96,w-36,24,13,Desk.Muted,false,1);
    }
}

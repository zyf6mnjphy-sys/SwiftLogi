using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Windows.Forms;

// A logical 96-dpi canvas that can contract down to a usable minimum.
// Smaller work areas get scroll bars instead of clipped actions.
internal sealed class DeskPage : Panel
{
    internal static readonly float Unit = GetUnit();
    internal static int Px(int n) { return (int)Math.Round(n * Unit); }
    static float GetUnit()
    {
        using (Graphics g = Graphics.FromHwnd(IntPtr.Zero)) return g.DpiX / 96f;
    }

    readonly Form host;
    readonly int minWidth, minHeight;
    Action<int,int> arrange;
    bool fitting;
    internal int W { get { return (int)Math.Round(Width / Unit); } }
    internal int H { get { return (int)Math.Round(Height / Unit); } }
    internal DeskPage(Form owner, string title, int width, int height, int minWidth, int minHeight)
    {
        DoubleBuffered = true;
        host = owner;
        this.minWidth = minWidth;
        this.minHeight = minHeight;
        host.Text = title;
        host.AutoScaleMode = AutoScaleMode.None;
        host.BackColor = BackColor = Desk.Bg;
        host.ForeColor = ForeColor = Desk.Ink;
        host.Font = Desk.Font(Px(13));
        host.StartPosition = FormStartPosition.CenterScreen;
        host.AutoScroll = true;
        var area = Screen.PrimaryScreen.WorkingArea;
        int availableWidth = Math.Max(280, area.Width - Px(28));
        int availableHeight = Math.Max(170, area.Height - Px(58));
        host.MinimumSize = new Size(Math.Min(Px(minWidth + 18), availableWidth),
            Math.Min(Px(minHeight + 40), availableHeight));
        host.ClientSize = new Size(Math.Min(Px(width), availableWidth), Math.Min(Px(height), availableHeight));
        host.Controls.Add(this);
    }

    internal void Ready(Action<int,int> layout)
    {
        arrange = layout;
        host.ClientSizeChanged += (s,e) => Fit();
        Fit();
        Desk.Apply(host);
    }
    void Fit()
    {
        if (fitting || host.WindowState == FormWindowState.Minimized) return;
        fitting = true;
        try
        {
            Size = new Size(Math.Max(Px(minWidth), host.ClientSize.Width), Math.Max(Px(minHeight), host.ClientSize.Height));
            arrange(W,H);
            Invalidate(true);
        }
        finally { fitting = false; }
    }

    internal static void At(Control c, int x, int y, int width, int height)
    {
        c.SetBounds(Px(x), Px(y), Px(width), Px(height));
    }
    internal static void Art(Control c, Action<Graphics,int,int> paint)
    {
        c.Paint += (s,e) => {
            var g = e.Graphics;
            var state = g.Save();
            g.SmoothingMode = SmoothingMode.AntiAlias;
            g.TextRenderingHint = System.Drawing.Text.TextRenderingHint.AntiAliasGridFit;
            g.ScaleTransform(Unit, Unit);
            paint(g, (int)Math.Round(c.Width / Unit), (int)Math.Round(c.Height / Unit));
            g.Restore(state);
        };
        c.Resize += (s,e) => c.Invalidate();
    }
    internal static void Title(Graphics g, string name, string detail, int width)
    {
        Desk.Logo(g, 23, 18, 44);
        Desk.Text(g, name, 80, 14, width, 29, 21, Desk.Ink, true);
        Desk.Text(g, detail, 80, 43, width, 21, 12, Desk.Muted);
    }
    internal static DeskButton Button(Control parent, string title, Action run, bool primary = false)
    {
        var b = new DeskButton { Text=title, Primary=primary, AccessibleName=title };
        b.Click += (s,e) => run();
        parent.Controls.Add(b);
        return b;
    }
    internal static DeskCard Section(Control parent, Action<Graphics,int,int> paint)
    {
        var c = new DeskCard();
        parent.Controls.Add(c);
        Art(c, paint);
        return c;
    }
}

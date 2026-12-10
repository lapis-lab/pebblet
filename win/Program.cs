// Pebblet for Windows — a small tray app around https://lapis-lab.github.io/pebblet/
// Click the pebble in the tray (or press Alt+Shift+P) and the planner card slides in (bottom right by default; drag its top bar to move it).
// Optionally it also slides out when the mouse rests on the left or right screen edge.
// © 2026 Lapis · PolyForm Noncommercial 1.0.0

using System;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Runtime.InteropServices;
using System.Threading;
using System.Windows.Forms;
using Microsoft.Web.WebView2.Core;
using Microsoft.Web.WebView2.WinForms;
using Microsoft.Win32;

namespace Pebblet
{
    static class Program
    {
        [DllImport("user32.dll")] static extern bool SetProcessDpiAwarenessContext(IntPtr value);
        [DllImport("user32.dll")] static extern bool SetProcessDPIAware();

        [STAThread]
        static void Main()
        {
            bool first;
            using (var mutex = new Mutex(true, "LapisLab.Pebblet.SingleInstance", out first))
            {
                if (!first) return;
                try
                {
                    // Per-monitor DPI awareness v2, so text stays sharp on high-DPI screens.
                    if (!SetProcessDpiAwarenessContext(new IntPtr(-4))) SetProcessDPIAware();
                }
                catch
                {
                    try { SetProcessDPIAware(); } catch { }
                }
                Application.EnableVisualStyles();
                Application.SetCompatibleTextRenderingDefault(false);
                Application.Run(new TrayApp());
            }
        }

        public static void OpenExternal(string url)
        {
            try { Process.Start(new ProcessStartInfo(url) { UseShellExecute = true }); } catch { }
        }
    }

    /// Settings live in the registry under HKCU\Software\LapisLab\Pebblet.
    static class Settings
    {
        const string KeyPath = @"Software\LapisLab\Pebblet";
        const string RunPath = @"Software\Microsoft\Windows\CurrentVersion\Run";

        static int GetInt(string name, int fallback)
        {
            using (var key = Registry.CurrentUser.OpenSubKey(KeyPath))
            {
                var v = key == null ? null : key.GetValue(name);
                return v is int ? (int)v : fallback;
            }
        }

        static void SetInt(string name, int value)
        {
            using (var key = Registry.CurrentUser.CreateSubKey(KeyPath))
            {
                key.SetValue(name, value, RegistryValueKind.DWord);
            }
        }

        public static bool AutoHide
        {
            get { return GetInt("AutoHide", 1) != 0; }
            set { SetInt("AutoHide", value ? 1 : 0); }
        }

        /// Card size the person dragged to, in 96-dpi pixels; 0 means the default.
        public static int CardWidth
        {
            get { return GetInt("CardWidth", 0); }
            set { SetInt("CardWidth", value); }
        }

        public static int CardHeight
        {
            get { return GetInt("CardHeight", 0); }
            set { SetInt("CardHeight", value); }
        }

        /// Where the person dragged the card to (screen pixels); Moved = 0 means the default corner.
        public static int Moved { get { return GetInt("Moved", 0); } set { SetInt("Moved", value); } }
        public static int CardX { get { return GetInt("CardX", 0); } set { SetInt("CardX", value); } }
        public static int CardY { get { return GetInt("CardY", 0); } set { SetInt("CardY", value); } }

        /// Slide the card out when the mouse rests on a screen edge: 0 = off, 1 = left, 2 = right.
        static int edgeSide = -1; // cached: it is read 20 times a second
        public static int EdgeSide
        {
            get { if (edgeSide < 0) edgeSide = GetInt("EdgeSide", 0); return edgeSide; }
            set { edgeSide = value; SetInt("EdgeSide", value); }
        }

        public static bool RunAtLogin
        {
            get
            {
                using (var key = Registry.CurrentUser.OpenSubKey(RunPath))
                {
                    return key != null && key.GetValue("Pebblet") != null;
                }
            }
            set
            {
                using (var key = Registry.CurrentUser.CreateSubKey(RunPath))
                {
                    if (value) key.SetValue("Pebblet", "\"" + Application.ExecutablePath + "\"");
                    else key.DeleteValue("Pebblet", false);
                }
            }
        }
    }

    /// The tray icon and its menu.
    sealed class TrayApp : ApplicationContext
    {
        readonly NotifyIcon tray;
        readonly SidePanel panel;

        public TrayApp()
        {
            panel = new SidePanel();
            tray = new NotifyIcon
            {
                Icon = Icon.ExtractAssociatedIcon(Application.ExecutablePath),
                Text = "Pebblet · 小粒（Alt+Shift+P）",
                Visible = true,
            };
            tray.MouseUp += (s, e) => { if (e.Button == MouseButtons.Left) panel.Toggle(); };
            tray.ContextMenuStrip = BuildMenu();
            panel.ShowPanel();
        }

        ContextMenuStrip BuildMenu()
        {
            var menu = new ContextMenuStrip();
            var open = new ToolStripMenuItem("打开", null, (s, e) => panel.Toggle());
            var reload = new ToolStripMenuItem("刷新页面", null, (s, e) => panel.Reload());
            var auto = new ToolStripMenuItem("钉住卡片（点别处不收起）", null, (s, e) => panel.TogglePin());

            var edge = new ToolStripMenuItem("鼠标停在屏幕边时划出");
            var edgeItems = new ToolStripMenuItem[3];
            string[] edgeNames = { "关闭", "左边", "右边" };
            for (int i = 0; i < 3; i++)
            {
                int side = i;
                edgeItems[i] = new ToolStripMenuItem(edgeNames[i], null, (s, e) => Settings.EdgeSide = side);
                edge.DropDownItems.Add(edgeItems[i]);
            }

            var reset = new ToolStripMenuItem("恢复默认大小和位置", null, (s, e) => { Settings.CardWidth = 0; Settings.CardHeight = 0; Settings.Moved = 0; panel.ApplySize(); });

            var login = new ToolStripMenuItem("开机时自动打开", null, (s, e) => Settings.RunAtLogin = !Settings.RunAtLogin);
            var hint = new ToolStripMenuItem("快捷键：Alt+Shift+P") { Enabled = false };
            var quit = new ToolStripMenuItem("退出 Pebblet", null, (s, e) => Quit());

            menu.Opening += (s, e) =>
            {
                open.Text = panel.IsShown ? "收起" : "打开";
                auto.Checked = !Settings.AutoHide;
                login.Checked = Settings.RunAtLogin;
                for (int i = 0; i < 3; i++) edgeItems[i].Checked = Settings.EdgeSide == i;
            };

            menu.Items.AddRange(new ToolStripItem[]
            {
                open, reload, new ToolStripSeparator(),
                auto, edge, reset, login, new ToolStripSeparator(),
                hint, quit,
            });
            return menu;
        }

        void Quit()
        {
            tray.Visible = false;
            panel.AllowClose();
            Application.Exit();
        }
    }

    /// The panel that slides in from the right edge of the screen.
    sealed class SidePanel : Form
    {
        const string AppUrl = "https://lapis-lab.github.io/pebblet/";
        const string AppHost = "lapis-lab.github.io";
        const int HotKeyId = 1;

        [DllImport("user32.dll")] static extern bool RegisterHotKey(IntPtr hWnd, int id, uint modifiers, uint vk);
        [DllImport("user32.dll")] static extern bool UnregisterHotKey(IntPtr hWnd, int id);
        [DllImport("dwmapi.dll")] static extern int DwmSetWindowAttribute(IntPtr hwnd, int attribute, ref int value, int size);

        readonly WebView2 web;
        readonly Panel bar;

        Rectangle PinRect() { return new Rectangle(bar.Width - Px(34), 0, Px(26), bar.Height); }

        public void TogglePin()
        {
            Settings.AutoHide = !Settings.AutoHide;
            bar.Invalidate();
        }
        readonly System.Windows.Forms.Timer anim = new System.Windows.Forms.Timer { Interval = 12 };
        readonly System.Windows.Forms.Timer edgeTimer = new System.Windows.Forms.Timer { Interval = 50 };
        int animTarget, animStep;
        int edgeShown;          // 0 = opened normally; 1 / 2 = slid out from the left / right edge
        Screen edgeScreen;
        DateTime? dwellStart;
        bool needLeave;
        DateTime lastHidden = DateTime.MinValue;
        bool allowClose;

        public bool IsShown { get; private set; }

        public SidePanel()
        {
            FormBorderStyle = FormBorderStyle.None;
            ShowInTaskbar = false;
            TopMost = true;
            StartPosition = FormStartPosition.Manual;
            BackColor = Color.FromArgb(248, 247, 243);
            Text = "Pebblet";
            Icon = Icon.ExtractAssociatedIcon(Application.ExecutablePath);

            // A slim bar at the top: hold it to move the card around.
            // The pin at its right end keeps the card open when you click somewhere else.
            bar = new Panel { Dock = DockStyle.Top, Height = Px(22), BackColor = BackColor, Cursor = Cursors.SizeAll };
            bar.Paint += (s, e) =>
            {
                int w = Px(36), h = Px(4), x = (bar.Width - w) / 2, y = (bar.Height - h) / 2;
                using (var brush = new SolidBrush(Color.FromArgb(214, 210, 200)))
                    e.Graphics.FillRectangle(brush, x, y, w, h);
                bool pinned = !Settings.AutoHide;
                var color = pinned ? Color.FromArgb(76, 98, 116) : Color.FromArgb(178, 173, 163);
                // Segoe MDL2 / Fluent icons: E718 = pin, E840 = pinned
                using (var icons = new Font("Segoe MDL2 Assets", 10f))
                    TextRenderer.DrawText(e.Graphics, pinned ? "\uE840" : "\uE718", icons, PinRect(), color,
                        TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter | TextFormatFlags.NoPadding);
            };
            bar.MouseDown += (s, e) =>
            {
                if (e.Button != MouseButtons.Left) return;
                if (PinRect().Contains(e.Location)) { TogglePin(); return; }
                dragKind = 9; dragStart = Cursor.Position; dragBounds = Bounds; bar.Capture = true;
            };
            bar.MouseMove += (s, e) =>
            {
                if (dragKind != 9) { bar.Cursor = PinRect().Contains(e.Location) ? Cursors.Hand : Cursors.SizeAll; return; }
                var p = Cursor.Position;
                Location = new Point(dragBounds.X + p.X - dragStart.X, dragBounds.Y + p.Y - dragStart.Y);
            };
            bar.MouseUp += (s, e) =>
            {
                if (dragKind != 9) return;
                dragKind = 0; bar.Capture = false;
                SavePlace(true);
            };
            Controls.Add(bar);

            web = new WebView2 { Dock = DockStyle.Fill, DefaultBackgroundColor = BackColor };
            Controls.Add(web);
            web.BringToFront();

            Deactivate += (s, e) => { if (IsShown && Settings.AutoHide) HidePanel(); };
            // Resize handles on the left edge, the bottom edge and the bottom-left corner (top-right stays put).
            AddGrip(1, Cursors.SizeWE);
            AddGrip(2, Cursors.SizeNS);
            AddGrip(3, Cursors.SizeNESW);
            anim.Tick += AnimTick;
            edgeTimer.Tick += EdgeTick;
            edgeTimer.Start();

            var unused = Handle; // create the window now so the hotkey can be registered
            InitWeb();
        }

        protected override CreateParams CreateParams
        {
            get
            {
                var cp = base.CreateParams;
                cp.ClassStyle |= 0x00020000;  // CS_DROPSHADOW
                cp.ExStyle |= 0x00000080;     // WS_EX_TOOLWINDOW: keep it out of Alt+Tab
                return cp;
            }
        }

        protected override void OnHandleCreated(EventArgs e)
        {
            base.OnHandleCreated(e);
            try
            {
                int round = 2; // Windows 11: rounded corners
                DwmSetWindowAttribute(Handle, 33, ref round, sizeof(int));
            }
            catch { }
            // Alt + Shift + P, no auto-repeat
            RegisterHotKey(Handle, HotKeyId, 0x0001 | 0x0004 | 0x4000, (uint)Keys.P);
        }

        protected override void WndProc(ref Message m)
        {
            if (m.Msg == 0x0312 && m.WParam.ToInt32() == HotKeyId) Toggle();
            base.WndProc(ref m);
        }

        // ---- resizing by dragging the handles ----
        readonly System.Collections.Generic.List<Panel> grips = new System.Collections.Generic.List<Panel>();
        int dragKind;
        Point dragStart;
        Rectangle dragBounds;

        void AddGrip(int kind, Cursor cursor)
        {
            var g = new Panel { BackColor = BackColor, Cursor = cursor, Tag = kind };
            g.MouseDown += (s, e) =>
            {
                if (e.Button != MouseButtons.Left) return;
                dragKind = kind;
                dragStart = Cursor.Position;
                dragBounds = Bounds;
                g.Capture = true;
            };
            g.MouseMove += (s, e) =>
            {
                if (dragKind != kind) return;
                var p = Cursor.Position;
                var b = dragBounds;
                int right = b.Right;
                if (kind != 2)
                {
                    int w = Math.Max(Px(360), b.Width - (p.X - dragStart.X));
                    b.Width = w;
                    b.X = right - w;
                }
                if (kind != 1)
                {
                    b.Height = Math.Max(Px(420), b.Height + (p.Y - dragStart.Y));
                }
                Bounds = b;
            };
            g.MouseUp += (s, e) =>
            {
                if (dragKind != kind) return;
                dragKind = 0;
                g.Capture = false;
                Settings.CardWidth = (int)Math.Round(Width * 96.0 / DeviceDpi);
                Settings.CardHeight = (int)Math.Round(Height * 96.0 / DeviceDpi);
                SavePlace(Settings.Moved == 1);
            };
            Controls.Add(g);
            grips.Add(g);
        }

        void LayoutGrips()
        {
            int t = Px(8);
            foreach (var g in grips)
            {
                int kind = (int)g.Tag;
                int W = ClientSize.Width, H = ClientSize.Height;
                if (kind == 1) g.SetBounds(0, 0, t, H);
                else if (kind == 2) g.SetBounds(0, H - t, W, t);
                else g.SetBounds(0, H - t * 2, t * 2, t * 2);
                g.BringToFront();
            }
        }

        protected override void OnSizeChanged(EventArgs e)
        {
            base.OnSizeChanged(e);
            LayoutGrips();
        }

        protected override void OnFormClosing(FormClosingEventArgs e)
        {
            if (!allowClose && e.CloseReason == CloseReason.UserClosing)
            {
                e.Cancel = true;
                HidePanel();
                return;
            }
            UnregisterHotKey(Handle, HotKeyId);
            base.OnFormClosing(e);
        }

        public void AllowClose() { allowClose = true; }

        async void InitWeb()
        {
            try
            {
                var dataDir = Path.Combine(
                    Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Pebblet", "WebView2");
                var env = await CoreWebView2Environment.CreateAsync(null, dataDir);
                await web.EnsureCoreWebView2Async(env);
                var core = web.CoreWebView2;
                core.Settings.IsStatusBarEnabled = false;

                // Links to other sites open in the normal browser.
                core.NewWindowRequested += (s, e) => { e.Handled = true; Program.OpenExternal(e.Uri); };
                core.NavigationStarting += (s, e) =>
                {
                    Uri u;
                    if (e.IsUserInitiated && Uri.TryCreate(e.Uri, UriKind.Absolute, out u)
                        && (u.Scheme == "http" || u.Scheme == "https") && u.Host != AppHost)
                    {
                        e.Cancel = true;
                        Program.OpenExternal(e.Uri);
                    }
                };
                core.NavigationCompleted += (s, e) =>
                {
                    var st = e.WebErrorStatus;
                    if (!e.IsSuccess && (st == CoreWebView2WebErrorStatus.CannotConnect
                        || st == CoreWebView2WebErrorStatus.HostNameNotResolved
                        || st == CoreWebView2WebErrorStatus.Disconnected
                        || st == CoreWebView2WebErrorStatus.Timeout))
                    {
                        web.NavigateToString(
                            "<body style=\"font-family:'Microsoft YaHei UI',sans-serif;background:#f8f7f3;color:#666;" +
                            "display:grid;place-items:center;height:90vh;margin:0\"><div style=\"text-align:center;line-height:1.8\">" +
                            "连不上网络<br><small>联网后，右键点托盘里的小石子 → 刷新页面</small></div></body>");
                    }
                };
                web.Source = new Uri(AppUrl);
            }
            catch (WebView2RuntimeNotFoundException)
            {
                var r = MessageBox.Show(
                    "Pebblet 需要 Microsoft Edge WebView2 运行库（Windows 10/11 一般已经自带）。\n要现在打开下载页面吗？",
                    "Pebblet", MessageBoxButtons.YesNo, MessageBoxIcon.Information);
                if (r == DialogResult.Yes) Program.OpenExternal("https://developer.microsoft.com/microsoft-edge/webview2/");
            }
            catch (Exception ex)
            {
                MessageBox.Show("Pebblet 打不开页面：" + ex.Message, "Pebblet", MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
        }

        public void Reload()
        {
            if (web.CoreWebView2 != null) web.CoreWebView2.Navigate(AppUrl);
        }

        int Px(int v) { return (int)Math.Round(v * DeviceDpi / 96.0); }

        void SavePlace(bool moved)
        {
            if (!moved) return;
            Settings.Moved = 1;
            Settings.CardX = Left;
            Settings.CardY = Top;
        }

        Rectangle TargetBounds(bool shown)
        {
            if (edgeShown != 0 && edgeScreen != null)
            {
                // Slid out from a screen edge: hug that edge, keep the size the person chose.
                var wa = edgeScreen.WorkingArea;
                int m = Px(8);
                int ew = Settings.CardWidth > 0 ? Px(Settings.CardWidth) : Px(560);
                int eh = Settings.CardHeight > 0 ? Px(Settings.CardHeight) : wa.Height / 2;
                ew = Math.Min(Math.Max(ew, Px(360)), wa.Width - m * 2);
                eh = Math.Min(Math.Max(eh, Px(420)), wa.Height - m * 2);
                int ey = wa.Bottom - eh - m;
                if (Settings.Moved == 1) ey = Math.Min(Math.Max(Settings.CardY, wa.Top), wa.Bottom - eh);
                int ex = edgeShown == 1 ? (shown ? wa.Left : wa.Left - ew) : (shown ? wa.Right - ew : wa.Right);
                return new Rectangle(ex, ey, ew, eh);
            }
            if (Settings.Moved == 1)
            {
                // Put the card back where the person left it, if that spot is still on a screen.
                var spot = new Point(Settings.CardX + Px(40), Settings.CardY + Px(20));
                foreach (var sc in Screen.AllScreens)
                {
                    var wa = sc.WorkingArea;
                    if (!wa.Contains(spot)) continue;
                    int mw = Settings.CardWidth > 0 ? Px(Settings.CardWidth) : Px(560);
                    int mh = Settings.CardHeight > 0 ? Px(Settings.CardHeight) : wa.Height / 2;
                    mw = Math.Min(Math.Max(mw, Px(360)), wa.Width);
                    mh = Math.Min(Math.Max(mh, Px(420)), wa.Height);
                    return new Rectangle(Settings.CardX + (shown ? 0 : Px(24)), Settings.CardY, mw, mh);
                }
            }
            var area = Screen.FromPoint(Cursor.Position).WorkingArea;
            int margin = Px(8);
            int w = Settings.CardWidth > 0 ? Px(Settings.CardWidth) : Px(560);
            int h = Settings.CardHeight > 0 ? Px(Settings.CardHeight) : area.Height / 2;
            w = Math.Min(Math.Max(w, Px(360)), area.Width - margin * 2);
            h = Math.Min(Math.Max(h, Px(420)), area.Height - margin * 2);
            int x = shown ? area.Right - w - margin : area.Right + 2;
            return new Rectangle(x, area.Bottom - h - margin, w, h);
        }

        public void ShowPanel()
        {
            edgeShown = 0;
            Reveal();
        }

        void Reveal()
        {
            IsShown = true;
            var end = TargetBounds(true);
            var start = TargetBounds(false);
            Bounds = start;
            Show();
            Activate();
            animTarget = end.X;
            animStep = Math.Max(1, Math.Abs(start.X - end.X) / 6);
            anim.Start();
        }

        public void HidePanel()
        {
            if (edgeShown != 0) needLeave = true;
            edgeShown = 0;
            IsShown = false;
            lastHidden = DateTime.Now;
            anim.Stop();
            Hide();
        }

        public void Toggle()
        {
            if (IsShown) HidePanel();
            else if ((DateTime.Now - lastHidden).TotalMilliseconds > 300) ShowPanel(); // a tray click right after auto-hide just closes it
        }

        public void ApplySize()
        {
            if (IsShown) Bounds = TargetBounds(true);
        }

        void AnimTick(object sender, EventArgs e)
        {
            int gap = animTarget - Left;
            if (Math.Abs(gap) <= animStep) { Left = animTarget; anim.Stop(); }
            else Left += Math.Sign(gap) * animStep;
        }

        // ---- slide out when the mouse rests on a screen edge ----
        [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
        [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint pid);

        /// The screen whose left (1) or right (2) edge the mouse is pressed against, or null.
        static Screen EdgeUnderMouse(int side)
        {
            var p = Cursor.Position;
            var sc = Screen.FromPoint(p);
            var b = sc.Bounds;
            bool atEdge = side == 1 ? p.X <= b.Left : p.X >= b.Right - 1;
            if (!atEdge || p.Y < sc.WorkingArea.Top || p.Y >= sc.WorkingArea.Bottom) return null;
            // The border between two screens is not an edge: the mouse just passes through it.
            var beyond = new Point(side == 1 ? b.Left - 3 : b.Right + 2, p.Y);
            foreach (var other in Screen.AllScreens)
                if (other.Bounds.Contains(beyond)) return null;
            return sc;
        }

        void EdgeTick(object sender, EventArgs e)
        {
            // Windows may not hand focus to a window that pops up on its own, so also watch for a
            // click outside the card and put it away then.
            if (IsShown && edgeShown != 0 && Settings.AutoHide && Control.MouseButtons != MouseButtons.None
                && !Bounds.Contains(Cursor.Position) && dragKind == 0)
            {
                uint pid;
                GetWindowThreadProcessId(GetForegroundWindow(), out pid);
                if (pid != (uint)Process.GetCurrentProcess().Id) { HidePanel(); return; }
            }
            int side = Settings.EdgeSide;
            if (side == 0 || IsShown || Control.MouseButtons != MouseButtons.None) { dwellStart = null; return; }
            var screen = EdgeUnderMouse(side);
            if (screen == null) { dwellStart = null; needLeave = false; return; }
            if (needLeave) return;
            if (dwellStart == null) { dwellStart = DateTime.Now; return; }
            if ((DateTime.Now - dwellStart.Value).TotalMilliseconds < 300) return;
            dwellStart = null;
            edgeShown = side;
            edgeScreen = screen;
            Reveal();
        }
    }
}
